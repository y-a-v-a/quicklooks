//
// Times what a preview costs once its extension is running:
//
//   render    one full render of the file to an attributed string
//   ready     preparePreviewOfFile on the real TextPreviewController, from
//             the call until it returns: what Quick Look waits for before it
//             swaps its spinner for the preview
//   drawn     the same start, until the preview is laid out and drawn at the
//             panel's default size
//   complete  the same start, until the view holds all of the file and is
//             drawn again
//
//   qlbench [--runs <n>] <file>...
//   qlbench make <folder>      writes the large files Bench/run.sh times
//
// Prints one tab-separated line per file: name, kind, then render, ready,
// drawn and complete in milliseconds, each the median of the runs.
//
import AppKit

enum Kind: String {
    case yaml, ini, json, jsonl, dockerfile, dotfile, sqlite, plist, xml, archive, classfile, impex, log, font
    case markdown

    static func of(_ url: URL) -> Kind {
        switch url.pathExtension.lowercased() {
        case "yaml", "yml": return .yaml
        case "ini", "cfg", "config", "toml": return .ini
        case "json", "jsonc", "json5": return .json
        case "jsonl", "ndjson": return .jsonl
        case "dockerfile", "containerfile": return .dockerfile
        case "sqlite", "sqlite3", "db": return .sqlite
        case "plist": return .plist
        case "xml", "xsd", "pom": return .xml
        case "zip", "jar", "war", "ear", "tar", "tgz", "gz": return .archive
        case "class": return .classfile
        case "impex": return .impex
        case "log": return .log
        case "woff", "woff2": return .font
        case "md", "markdown": return .markdown
        default: return .dotfile
        }
    }

    func render(_ url: URL) throws -> NSAttributedString {
        switch self {
        case .yaml: return try YAMLRenderer.render(url: url)
        case .ini: return try ConfigRenderer.render(url: url)
        case .json: return try JSONRenderer.render(url: url)
        case .jsonl: return try JSONLRenderer.render(url: url)
        case .dockerfile: return try DockerfileRenderer.render(url: url)
        case .dotfile: return try DotfileRenderer.render(url: url)
        case .sqlite: return try SQLiteRenderer.render(url: url)
        case .plist: return try PlistRenderer.render(url: url)
        case .xml: return try XMLRenderer.render(url: url)
        case .archive: return try ArchiveRenderer.render(url: url)
        case .classfile: return try ClassFileRenderer.render(url: url)
        case .impex: return try ImpexRenderer.render(url: url)
        case .log: return try LogRenderer.render(url: url)
        case .font: return try FontRenderer.render(url: url)
        case .markdown: return try MarkdownRenderer.render(url: url)
        }
    }

    var wraps: Bool { ![.sqlite, .archive, .impex, .classfile].contains(self) }
}

nonisolated(unsafe) var benchKind = Kind.dotfile

/// The previewer as Quick Look runs it: the real controller, with the
/// renderer the file's extension routes to.
@MainActor
final class BenchController: TextPreviewController {
    nonisolated override class func render(url: URL) throws -> NSAttributedString {
        try benchKind.render(url)
    }

    nonisolated override class func wrapsLines(for url: URL) -> Bool { benchKind.wraps }
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

@MainActor
func spin(until done: () -> Bool) {
    while !done() { _ = CFRunLoopRunInMode(.defaultMode, 0, true) }
}

/// Draws what is not drawn yet. The run loop usually has already, as it
/// does for the panel, so this only makes sure.
@MainActor
func draw(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
}

/// Milliseconds from asking for a preview to the panel drawing it, and to
/// the view holding all of the file.
@MainActor
func preview(_ url: URL, fullLength: Int) -> (ready: Double, drawn: Double, complete: Double?)? {
    // Borderless: Quick Look draws the panel around a preview, not the extension.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    // Markdown has its own controller, with its own layout manager.
    let controller: TextPreviewController = benchKind == .markdown ? PreviewViewController() : BenchController()
    window.contentViewController = controller
    let view = controller.view
    view.layoutSubtreeIfNeeded()
    draw(view)
    // What making the window queued is not the preview's to pay for.
    while CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource {}
    guard let textView = (view.subviews.first as? NSScrollView)?.documentView as? NSTextView else { return nil }

    let start = now()
    var finished = false
    var failed = false
    var ready = 0.0
    Task { @MainActor in
        do { try await controller.preparePreviewOfFile(at: url) } catch { failed = true }
        ready = now() - start
        finished = true
    }
    spin { finished }
    guard !failed else { return nil }
    draw(view)
    let drawn = now() - start
    spin { textView.textStorage!.length >= fullLength || now() - start > 10_000 }
    draw(view)
    let complete = textView.string.utf16.count == fullLength ? now() - start : nil
    window.contentViewController = nil
    return (ready, drawn, complete)
}

/// Large files of every line-based kind, the same on every run: the samples
/// are a few kilobytes, where every preview is quick.
func makeInputs(in folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var seed: UInt64 = 1
    func word() -> String {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return String(seed >> 40, radix: 36)
    }
    func write(_ name: String, _ count: Int, _ line: (Int) -> String) throws {
        var text = ""
        for n in 0..<count { text += line(n) }
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write("large.yaml", 5000) {
        "\(String(repeating: "  ", count: $0 % 4))key_\($0)_\(word()): \"value \(word()) \(word())\" # note \(word()) \($0)\n"
    }
    try write("large.ini", 5000) {
        $0 % 20 == 0 ? "[section\($0)]\n" : "key\($0) = value \(word()) ; comment \(word())\n"
    }
    try write("large.json", 1) { _ in
        "[\n" + (0..<6000).map { n in
            "  {\"id\": \(n), \"name\": \"\(word())\", \"active\": \(n % 2 == 0), \"score\": \(Double(n % 997) / 7), "
                + "\"tags\": [\"\(word())\", \"\(word())\"], \"nested\": {\"a\": \"\(word())\", \"b\": \(n * 3), \"c\": null}}"
        }.joined(separator: ",\n") + "\n]\n"
    }
    try write("large.jsonl", 5000) {
        "{\"id\": \($0), \"name\": \"\(word())\", \"tags\": [\"\(word())\", \"\(word())\"], \"nested\": {\"b\": \($0 * 3)}}\n"
    }
    let levels = ["INFO", "WARN", "ERROR", "DEBUG"]
    try write("large.log", 20000) {
        "2026-12-18 10:\(String(format: "%02d", $0 % 60)):00,123 \(levels[$0 % 4]) [main] com.example.Service\($0 % 7) - "
            + "request \(word()) took \($0 % 1000) ms\n"
    }
    try write("large.js", 5000) { "  const v\($0) = compute(\"\(word())\", \($0)); // step \(word())\n" }
    try write("minified.js", 30000) { "var a\($0)=\"\(word())\";function f\($0)(x){return x+\($0)};" }
    try write("large.py", 5000) { "    result_\($0) = call(\"\(word())\", \($0))  # \(word())\n" }
    try write("large.xml", 5000) { n in
        (n == 0 ? "<?xml version=\"1.0\"?>\n<root>\n" : "")
            + "  <item id=\"\(n)\" name=\"\(word())\">text \(word())</item>\n" + (n == 4999 ? "</root>\n" : "")
    }
    try write("large.md", 800) {
        "## Heading \($0)\n\nSome **bold** and *italic* text with `code` and a [link](https://example.com/\(word())).\n\n"
            + "- item \(word())\n- item \(word())\n\n"
    }
}

@MainActor
func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.first == "make", args.count == 2 {
        do { try makeInputs(in: URL(fileURLWithPath: args[1])) } catch { print(error); exit(1) }
        return
    }
    var runs = 7
    if args.first == "--runs", args.count > 1 {
        runs = Int(args[1]) ?? runs
        args.removeFirst(2)
    }
    _ = NSApplication.shared
    for path in args {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            print("\(url.lastPathComponent)\t-\tnot found")
            continue
        }
        benchKind = Kind.of(url)
        var renders: [Double] = []
        var readies: [Double] = []
        var drawns: [Double] = []
        var completes: [Double] = []
        for _ in 0..<runs {
            autoreleasepool {
                let start = now()
                guard let text = try? benchKind.render(url) else { return }
                renders.append(now() - start)
                guard let shown = preview(url, fullLength: text.length) else { return }
                readies.append(shown.ready)
                drawns.append(shown.drawn)
                if let complete = shown.complete { completes.append(complete) }
            }
        }
        guard !readies.isEmpty else {
            print("\(url.lastPathComponent)\t\(benchKind.rawValue)\trefused")
            continue
        }
        let complete = completes.count == readies.count ? String(format: "%.1f", median(completes))
            : "incomplete in \(readies.count - completes.count) of \(readies.count)"
        print(String(format: "%@\t%@\t%.1f\t%.1f\t%.1f\t%@", url.lastPathComponent, benchKind.rawValue,
                     median(renders), median(readies), median(drawns), complete))
    }
}

MainActor.assumeIsolated { main() }
