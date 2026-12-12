import AppKit

/// CSS and its relatives, colored by what each part is: selectors, properties,
/// values, at-rules, variables. See CSSScanner for how that is decided.
///
/// The scanner reads the whole text once and records a color per unit; the
/// lines are then written like any other text file, through TextSource.
/// Where it gives up (nesting over 40 levels) the rest of the file gets the
/// C-like colors of PlainTextRenderer, so no file looks worse than before.
enum CSSRenderer {

    enum Dialect {
        /// Plain CSS: `//` is not a comment.
        case css
        /// Braces and `//` comments: SCSS, Less, PostCSS.
        case scss
        /// Indentation instead of braces: Sass and Stylus.
        case sass
    }

    static func render(url: URL, dialect: Dialect, maxBytes: Int = 4 << 20,
                       maxLines: Int = 5000) throws -> NSAttributedString {
        let source = try read(url, dialect, maxBytes: maxBytes, maxLines: maxLines)
        let highlight = Highlight(lines: source.lines, dialect: dialect)
        return source.document(url) { n, line, body in highlight.append(n, line, to: body) }
    }

    /// For the Markdown previewer's fenced blocks: `code` colored as one file.
    static func color(_ code: String, dialect: Dialect) -> NSMutableAttributedString {
        let lines = code.components(separatedBy: "\n")
        let highlight = Highlight(lines: lines, dialect: dialect)
        let out = NSMutableAttributedString()
        for (n, line) in lines.enumerated() {
            if n > 0 { out.t("\n", PreviewStyle.plain) }
            highlight.append(n, line, to: out)
        }
        return out
    }

    /// A line over `TextSource.maxLineLength` gets line breaks first, like
    /// minified JavaScript does; the lines under it stay as they are.
    private static func read(_ url: URL, _ dialect: Dialect, maxBytes: Int, maxLines: Int) throws -> TextSource {
        guard dialect != .sass else { return try TextSource.read(url, maxBytes: maxBytes, maxLines: maxLines) }
        let totalBytes = fileSize(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        var truncated = (totalBytes ?? 0) > data.count
        let decoded = try TextSource.decode(data, truncated: truncated)
        var text = decoded.text
        var notes = decoded.note.map { [$0] } ?? []
        if CSSReflow.hasLongLine(text, limit: TextSource.maxLineLength) {
            let reflowed = CSSReflow.reflow(text, limit: TextSource.maxLineLength, maxLines: maxLines,
                                            lineComments: dialect != .css)
            if reflowed.changed {
                text = reflowed.text
                truncated = truncated || reflowed.stoppedEarly
                notes.append("minified, line breaks added")
            }
        }
        return TextSource(text: text, totalBytes: totalBytes, truncated: truncated, notes: notes, maxLines: maxLines)
    }

    /// The colors for a list of lines, ready to be written a line at a time.
    final class Highlight {
        private let colors: [UInt8]
        private let starts: [Int]
        private let fallbackLine: Int?
        private var fallbackInBlock = false

        init(lines: [String], dialect: Dialect) {
            var scanner = CSSScanner(Array(lines.joined(separator: "\n").utf16),
                                     lineComments: dialect != .css, indented: dialect == .sass)
            if dialect == .sass { scanner.runIndented() } else { scanner.runBraces() }
            colors = scanner.colors

            var offset = 0
            starts = lines.map { line in
                defer { offset += line.utf16.count + 1 }
                return offset
            }
            guard let stopped = scanner.overflowAt else {
                fallbackLine = nil
                return
            }
            // From the line where it gave up, and still inside a comment if
            // that comment began on an earlier line.
            let line = max((starts.lastIndex { $0 <= stopped }) ?? 0, 0)
            fallbackLine = line
            let comment = scanner.lastBlockComment
            fallbackInBlock = comment.lowerBound < starts[line] && starts[line] < comment.upperBound
        }

        /// Appends line `n`, colored.
        func append(_ n: Int, _ line: String, to out: NSMutableAttributedString) {
            if let fallbackLine, n >= fallbackLine {
                fallbackInBlock = PlainTextRenderer.scanLine(line, .cLike, inBlock: fallbackInBlock, into: out)
                return
            }
            let base = out.length
            out.t(line, PreviewStyle.plain)
            let start = starts[n]
            let end = min(start + line.utf16.count, colors.count)
            var k = start
            while k < end {
                let raw = colors[k]
                var run = k + 1
                while run < end, colors[run] == raw { run += 1 }
                if let color = Self.palette[Int(raw)] {
                    out.addAttribute(.foregroundColor, value: color,
                                     range: NSRange(location: base + k - start, length: run - k))
                }
                k = run
            }
        }

        /// In the order of `CSSScanner.Color`; nil is plain.
        private static let palette: [NSColor?] = [
            nil, PreviewStyle.key, PreviewStyle.string, PreviewStyle.number,
            PreviewStyle.literal, PreviewStyle.tag, PreviewStyle.comment, PreviewStyle.punct
        ]
    }
}
