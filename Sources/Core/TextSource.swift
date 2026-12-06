import AppKit

/// The text of a file, read once and the same way for every line-based
/// previewer: a bounded prefix, decoded by byte order mark, then UTF-8, then
/// Windows-1252, with CRLF folded to LF, split into at most `maxLines` lines.
///
/// Renderers only color a line. The header, the line-number gutter, the
/// "remainder not shown" footer and the cutting of over-long lines live here,
/// so no format can forget one of them. A line is cut after it was colored,
/// not before: the renderer sees all of it, so a quote, heredoc or
/// continuation that closes past the cut still closes.
struct TextSource {

    /// Not a text file, whatever its name says. Quick Look shows the icon view.
    struct NotText: Error {}

    static let maxLineLength = 5000

    var lines: [String]
    var totalBytes: Int?
    var truncated: Bool
    var notes: [String]

    static func read(_ url: URL, maxBytes: Int = 4 << 20, maxLines: Int = 5000) throws -> TextSource {
        let totalBytes = fileSize(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        return try TextSource(data: data, totalBytes: totalBytes, maxLines: maxLines)
    }

    init(data: Data, totalBytes: Int?, maxLines: Int) throws {
        let truncated = (totalBytes ?? 0) > data.count
        let decoded = try TextSource.decode(data, truncated: truncated)
        self.init(text: decoded.text, totalBytes: totalBytes, truncated: truncated,
                  notes: decoded.note.map { [$0] } ?? [], maxLines: maxLines)
    }

    init(text: String, totalBytes: Int?, truncated: Bool, notes: [String] = [], maxLines: Int) {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        self.truncated = truncated
        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            self.truncated = true
        }
        self.lines = lines
        self.totalBytes = totalBytes
        self.notes = notes
    }

    /// Throws `NotText` for a NUL in the first 8 KB, unless a byte order mark
    /// says the file is UTF-16. When `truncated`, the read stopped somewhere
    /// inside a line and maybe inside a character: up to three bytes of a
    /// split UTF-8 sequence are forgiven, and the last line is dropped.
    static func decode(_ data: Data, truncated: Bool) throws -> (text: String, note: String?) {
        var text: String
        var note: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let even = data.prefix(data.count & ~1)
            text = String(data: even, encoding: .utf16) ?? String(data: even.dropLast(2), encoding: .utf16) ?? ""
            note = "UTF-16"
        } else {
            if data.prefix(8192).contains(0) { throw NotText() }
            if let utf8 = (0...(truncated ? min(3, data.count) : 0)).lazy
                .compactMap({ String(data: data.dropLast($0), encoding: .utf8) }).first {
                text = utf8
            } else {
                text = String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
                note = "not UTF-8, read as Latin-1"
            }
        }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        if text.utf8.contains(0x0D) { text = text.replacingOccurrences(of: "\r\n", with: "\n") }
        if truncated, let cut = text.lastIndex(of: "\n") { text = String(text[..<cut]) }
        return (text, note)
    }

    // MARK: - output

    /// `name  •  12 lines  •  3 KB  •  …facts  •  …notes  •  truncated`
    func header(_ url: URL, facts: [String] = [], cutLines: Bool = false) -> NSMutableAttributedString {
        var all = ["\(lines.count) line\(lines.count == 1 ? "" : "s")"]
        if let totalBytes { all.append(formatBytes(totalBytes)) }
        all += facts + notes
        if cutLines { all.append("long lines cut") }
        if truncated { all.append("truncated") }
        return reportHeader(url, size: nil, all)
    }

    func writeFooter(into out: NSMutableAttributedString) {
        if truncated { out.t("\n\u{2026} remainder not shown\n", PreviewStyle.dim) }
    }

    var gutterWidth: Int { String(max(lines.count, 1)).count }

    static func writeGutter(_ number: Int, width: Int, into out: NSMutableAttributedString) {
        out.t(String(format: "%\(width)d  ", number), PreviewStyle.dim)
    }

    /// Cuts what was appended to `out` since `start` down to `maxLineLength`
    /// and says how much went. Returns whether it cut anything.
    @discardableResult
    static func cutLine(in out: NSMutableAttributedString, from start: Int) -> Bool {
        guard out.length - start > maxLineLength else { return false }
        let text = out.string as NSString
        let keep = text.rangeOfComposedCharacterSequence(at: start + maxLineLength).location
        let dropped = NSRange(location: keep, length: out.length - keep)
        let count = text.substring(with: dropped).count
        out.deleteCharacters(in: dropped)
        out.t("  \u{2026} \(count.formatted()) more characters", PreviewStyle.dim)
        return true
    }

    /// The whole preview for a format that is colored a line at a time.
    /// `color` appends one line, without gutter or line end.
    func document(_ url: URL, facts: [String] = [],
                  color: (_ index: Int, _ line: String, _ out: NSMutableAttributedString) -> Void) -> NSAttributedString {
        let body = NSMutableAttributedString()
        let width = gutterWidth
        var cutLines = false
        for (n, line) in lines.enumerated() {
            TextSource.writeGutter(n + 1, width: width, into: body)
            let start = body.length
            color(n, line, body)
            if TextSource.cutLine(in: body, from: start) { cutLines = true }
            body.t("\n", PreviewStyle.punct)
        }
        let out = header(url, facts: facts, cutLines: cutLines)
        out.append(body)
        writeFooter(into: out)
        return out
    }
}
