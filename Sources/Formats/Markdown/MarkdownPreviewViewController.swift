import Cocoa

/// Rendered Markdown, with a Preview/Source switch in the top-right corner.
/// Every file opens in Preview.
@MainActor
final class PreviewViewController: TextPreviewController {

    private enum Mode: Int { case preview, source }

    private let toggle = NSSegmentedControl(labels: ["Preview", "Source"], trackingMode: .selectOne,
                                            target: nil, action: nil)
    private var url: URL?
    private var request = 0
    private var rendered: [Mode: NSAttributedString] = [:]

    nonisolated override class func render(url: URL) throws -> NSAttributedString {
        try MarkdownRenderer.render(url: url)
    }

    override class func makeLayoutManager() -> NSLayoutManager? { MarkdownLayoutManager() }

    override func loadView() {
        super.loadView()
        toggle.controlSize = .small
        toggle.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        toggle.selectedSegment = Mode.preview.rawValue
        toggle.target = self
        toggle.action = #selector(switchMode)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toggle)
        NSLayoutConstraint.activate([
            toggle.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            toggle.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])
    }

    override func preparePreviewOfFile(at url: URL) async throws {
        self.url = url
        request += 1
        let request = request
        rendered = [:]
        toggle.selectedSegment = Mode.preview.rawValue
        try await show(rendering: { try MarkdownRenderer.render(url: url) },
                       isCurrent: { [weak self] in
                           self?.request == request && self?.toggle.selectedSegment == Mode.preview.rawValue
                       },
                       whenComplete: { [weak self] text in
                           if self?.request == request { self?.rendered[.preview] = text }
                       })
    }

    @objc private func switchMode() {
        guard let chosen = Mode(rawValue: toggle.selectedSegment), let url else { return }
        let request = request
        Task {
            let shown: NSAttributedString
            do {
                shown = try await text(for: chosen, of: url)
            } catch {
                // Never a blank pane: say what went wrong where the text would be.
                let message = NSMutableAttributedString()
                message.t("Could not show \(chosen == .source ? "the source" : "the preview"): "
                          + error.localizedDescription + "\n", PreviewStyle.error)
                shown = message
            }
            // The switch or the file may have moved on while this one was rendering.
            if self.request == request, toggle.selectedSegment == chosen.rawValue { display(shown) }
        }
    }

    /// Each view is made once per file, on first use, off the main thread.
    /// `rendered` only ever holds views made for the latest call of
    /// `preparePreviewOfFile`: a render that finishes after the next call is
    /// not kept.
    private func text(for mode: Mode, of url: URL) async throws -> NSAttributedString {
        let request = request
        if let cached = rendered[mode] { return cached }
        let text = try await Self.rendering {
            try mode == .preview ? MarkdownRenderer.render(url: url) : MarkdownSourceRenderer.render(url: url)
        }
        if self.request == request { rendered[mode] = text }
        return text
    }
}
