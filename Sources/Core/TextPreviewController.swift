import Cocoa
import Quartz

/// Scrolling monospace text view, shared by the previewers. Subclasses only
/// have to say how a file turns into an attributed string.
///
/// The view is built in `loadView()`, so no nib and no NSExtensionMainStoryboard
/// key in the extension's Info.plist.
@MainActor
class TextPreviewController: NSViewController, QLPreviewingController {

    /// Lines coloured before the panel opens: a full-screen panel's worth.
    nonisolated static let firstScreenLines = 150

    private lazy var textView: NSTextView = {
        guard let layoutManager = type(of: self).makeLayoutManager() else { return NSTextView() }
        // A TextKit 1 stack built by hand. The text view does not retain
        // its storage, so the controller keeps it.
        let unbounded = CGFloat.greatestFiniteMagnitude
        let container = NSTextContainer(size: NSSize(width: 820, height: unbounded))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        customStorage.addLayoutManager(layoutManager)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 820, height: 620), textContainer: container)
        view.minSize = .zero
        view.maxSize = NSSize(width: unbounded, height: unbounded)
        return view
    }()
    private let customStorage = NSTextStorage()
    /// The whole file once it is rendered. A text storage owns the layout
    /// manager that shows it, not the other way round, so a storage put in
    /// after the fact is kept here.
    private var completeStorage: NSTextStorage?
    private let scrollView = NSScrollView()
    /// Counts the texts shown, so a full render that finishes after the
    /// panel moved on to another file, or to another view, is dropped.
    private var shown = 0

    /// Override to draw with your own layout manager, like the Markdown
    /// previewer's rounded code backgrounds. Nil keeps the default view.
    class func makeLayoutManager() -> NSLayoutManager? { nil }

    /// Override. Called on a background thread: rendering a large file takes
    /// a moment, and the main thread has a view to keep alive meanwhile.
    nonisolated class func render(url: URL) throws -> NSAttributedString {
        fatalError("subclass must override render(url:)")
    }

    /// Override to return false for output laid out in columns, like the
    /// SQLite row grids, which scroll sideways instead of wrapping. Called on
    /// the same background thread as `render`.
    nonisolated class func wrapsLines(for url: URL) -> Bool { true }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 620))

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])

        view = container
    }

    /// Quick Look opens the panel when this returns, so it renders only the
    /// first screen when the renderer supports that (see FirstScreen), and
    /// the rest after.
    func preparePreviewOfFile(at url: URL) async throws {
        let previewer = Self.self
        try await show(rendering: { try previewer.render(url: url) }, wraps: { previewer.wrapsLines(for: url) })
    }

    /// Shows what `render` makes, which Quick Look opens the panel for once
    /// this returns. So when the renderer supports it (see FirstScreen),
    /// only the first screen is rendered before, and the whole text after.
    ///
    /// The whole text is rendered after the first screen, not beside it: two
    /// renders at once slow each other down, and the first screen is what
    /// the panel waits for. `isCurrent` says whether the first screen is
    /// still wanted when it is ready, and `whenComplete` is handed the
    /// whole text once it is shown, which it never is when something else
    /// was shown in the meantime.
    func show(
        rendering render: @escaping @Sendable () throws -> NSAttributedString,
        wraps: @escaping @Sendable () -> Bool = { true },
        isCurrent: @escaping @MainActor () -> Bool = { true },
        whenComplete: @escaping @MainActor (NSAttributedString) -> Void = { _ in }
    ) async throws {
        let first = try await Task.detached(priority: .userInitiated) {
            let screen = FirstScreen(lines: TextPreviewController.firstScreenLines)
            let text = try FirstScreen.$current.withValue(screen) { try render() }
            return Rendered(text: text, wraps: wraps(), partial: screen.stopped)
        }.value
        guard isCurrent() else { return }
        display(first.text, wraps: first.wraps)
        guard first.partial else { return whenComplete(first.text) }

        let generation = shown
        Task { [weak self] in
            let full = await Task.detached(priority: .userInitiated) {
                Result {
                    let text = try render()
                    return Completed(text: text, storage: NSTextStorage(attributedString: text))
                }
            }.value
            guard let self, self.shown == generation else { return }
            switch full {
            case .success(let full):
                self.complete(with: full.storage)
                whenComplete(full.text)
            case .failure(let error):
                let message = NSMutableAttributedString()
                message.t("Could not show the rest of the file: " + error.localizedDescription + "\n", PreviewStyle.error)
                self.textView.textStorage?.append(message)
            }
        }
    }

    /// Runs `work` on a background thread and hands its text back, for a
    /// subclass that renders more than the one text of `render(url:)`.
    nonisolated static func rendering(
        _ work: @escaping @Sendable () throws -> NSAttributedString
    ) async throws -> NSAttributedString {
        try await Task.detached(priority: .userInitiated) {
            Rendered(text: try work(), wraps: true, partial: false)
        }.value.text
    }

    /// Shows `rendered` from the top. Subclasses can call it again to swap
    /// what is shown, like the Markdown previewer's Preview/Source switch.
    func display(_ rendered: NSAttributedString, wraps: Bool = true) {
        shown += 1
        if !wraps {
            let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.maxSize = unbounded
            textView.isHorizontallyResizable = true
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = unbounded
            scrollView.hasHorizontalScroller = true
        }
        textView.textStorage?.setAttributedString(rendered)
        textView.scroll(.zero)
    }

    /// Puts the whole file in place of the first screen, which is its start,
    /// without moving what is on screen. The storage was filled on the
    /// rendering thread, so the main thread only swaps it in.
    ///
    /// The default view is TextKit 2, and asking it for its `layoutManager`
    /// would turn it into TextKit 1 for good, so that one is only asked of a
    /// view built with its own, like the Markdown previewer's.
    private func complete(with storage: NSTextStorage) {
        let origin = scrollView.contentView.bounds.origin
        let selection = textView.selectedRanges
        if let content = textView.textContentStorage {
            content.textStorage = storage
        } else if let layoutManager = textView.layoutManager {
            layoutManager.replaceTextStorage(storage)
        } else {
            return
        }
        completeStorage = storage
        let end = storage.length
        textView.selectedRanges = selection.map {
            let location = min($0.rangeValue.location, end)
            return NSRange(location: location, length: min($0.rangeValue.length, end - location)) as NSValue
        }
        textView.scroll(origin)
    }
}

/// A finished preview on its way from the rendering thread to the main one.
/// The rendering thread builds it and lets go, so it is never shared.
private struct Rendered: @unchecked Sendable {
    let text: NSAttributedString
    let wraps: Bool
    let partial: Bool
}

/// The whole text, and a storage holding a copy that nothing lays out yet,
/// on their way to the main thread.
private struct Completed: @unchecked Sendable {
    let text: NSAttributedString
    let storage: NSTextStorage
}
