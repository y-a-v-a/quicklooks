import AppKit

/// XML highlighting shared by the plist and XML previewers.
///
/// Highlights rather than parses, so a malformed or truncated document still
/// shows. The one piece of structure it tracks is the stack of open elements,
/// which a flavor can use to colour text by the element it sits in.
struct XMLHighlighter {

    /// Colour for character data inside `element` (nil at the top level).
    var textColor: (String?) -> NSColor = { _ in PreviewStyle.plain }
    /// Colour and font for an element name.
    var nameStyle: (String) -> (NSColor, NSFont) = { _ in (PreviewStyle.tag, PreviewStyle.mono) }
    var attributeColor = PreviewStyle.key

    /// Text ready to highlight. A minified document, one with a line over
    /// `TextSource.maxLineLength`, gets line breaks between its tags first.
    static func source(_ data: Data, totalBytes: Int?, maxLines: Int) throws -> TextSource {
        let truncated = (totalBytes ?? 0) > data.count
        let decoded = try TextSource.decode(data, truncated: truncated)
        return source(decoded.text, totalBytes: totalBytes, truncated: truncated,
                      notes: decoded.note.map { [$0] } ?? [], maxLines: maxLines)
    }

    static func source(_ text: String, totalBytes: Int?, truncated: Bool, notes: [String],
                       maxLines: Int) -> TextSource {
        var text = text
        var notes = notes
        if TextSource.longestLine(text) > TextSource.maxLineLength {
            text = reflow(text, maxLines: maxLines)
            notes.append("minified, line breaks added")
        }
        return TextSource(text: text, totalBytes: totalBytes, truncated: truncated, notes: notes, maxLines: maxLines)
    }

    /// Breaks a minified document between adjacent tags, indented by depth.
    /// Text between an opening and closing tag stays on one line, and
    /// comments, CDATA and quoted attribute values are copied untouched.
    /// Stops one line past `maxLines`, so the caller marks it truncated.
    static func reflow(_ text: String, maxLines: Int) -> String {
        let c = TextSource.scalars(of: text)
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(c.count + c.count / 8)
        var lines = 1
        var depth = 0
        var i = 0
        var lastSignificant: Unicode.Scalar = "\n"

        func copy(until terminator: [Unicode.Scalar]) {
            while i < c.count {
                if c[i] == terminator[0], i + terminator.count <= c.count,
                   c[i..<i + terminator.count].elementsEqual(terminator) {
                    out.append(contentsOf: terminator)
                    i += terminator.count
                    return
                }
                out.append(c[i])
                i += 1
            }
        }
        func newline() {
            lines += 1
            out.append("\n")
            out.append(contentsOf: String(repeating: "  ", count: min(depth, 40)).unicodeScalars)
        }

        let space: Set<Unicode.Scalar> = [" ", "\t", "\n", "\r"]
        while i < c.count, lines <= maxLines {
            let ch = c[i]
            guard ch == "<" else {
                if space.contains(ch), lastSignificant == ">" {
                    var j = i
                    while j < c.count, space.contains(c[j]) { j += 1 }
                    if j == c.count || c[j] == "<" {               // whitespace between tags
                        i = j
                        continue
                    }
                }
                out.append(ch)
                lastSignificant = ch
                i += 1
                continue
            }
            let next = i + 1 < c.count ? c[i + 1] : " "
            if next == "/" { depth = max(depth - 1, 0) }
            if lastSignificant == ">" { newline() }

            if c[i...].starts(with: "<!--".unicodeScalars) {
                copy(until: Array("-->".unicodeScalars))
            } else if c[i...].starts(with: "<![CDATA[".unicodeScalars) {
                copy(until: Array("]]>".unicodeScalars))
            } else {
                var quote: Unicode.Scalar?
                var selfClosing = false
                while i < c.count {
                    let t = c[i]
                    out.append(t)
                    i += 1
                    if let q = quote { if t == q { quote = nil }; continue }
                    if t == "\"" || t == "'" { quote = t; continue }
                    if t == ">" { selfClosing = c[max(i - 2, 0)] == "/"; break }
                }
                if next != "/", next != "?", next != "!", !selfClosing { depth += 1 }
            }
            lastSignificant = ">"
        }
        return TextSource.string(of: out)
    }

    /// Header, gutter and highlighted body.
    /// On the first screen only its lines are highlighted, and the text stops
    /// at the end of the last of them, where a tag or comment may still be
    /// open: the full text goes on from there.
    func document(_ url: URL, _ source: TextSource) -> NSAttributedString {
        var out = Emitter(lineCount: source.lines.count)
        let shown = FirstScreen.lines(of: source.lines.count)
        if source.lines.isEmpty {
            out.body.setAttributedString(NSAttributedString())
        } else {
            highlight(TextSource.scalars(of: source.lines.prefix(shown).joined(separator: "\n")), into: &out)
            out.endLine()
            if shown == source.lines.count { out.body.t("\n", PreviewStyle.punct) }
        }

        let cutLines = out.cutLines
            || source.lines[shown...].contains { $0.utf16.count > TextSource.maxLineLength }
        let header = source.header(url, cutLines: cutLines)
        header.append(out.body)
        if shown == source.lines.count { source.writeFooter(into: header) }
        return header
    }

    /// Appends text with a line-number gutter, so the tokenizer can run over
    /// the whole document without caring where lines break.
    private struct Emitter {
        let body = NSMutableAttributedString()
        private(set) var cutLines = false
        private let width: Int
        private var line = 1
        private var lineStart = 0

        init(lineCount: Int) {
            width = String(max(lineCount, 1)).count
            TextSource.writeGutter(line, width: width, into: body)
            lineStart = body.length
        }

        mutating func endLine() {
            if TextSource.cutLine(in: body, from: lineStart) { cutLines = true }
        }

        mutating func emit(_ s: ArraySlice<Unicode.Scalar>, _ color: NSColor, _ font: NSFont = PreviewStyle.mono) {
            var first = true
            for piece in s.split(separator: "\n", omittingEmptySubsequences: false) {
                if !first {
                    endLine()
                    line += 1
                    body.t("\n", PreviewStyle.punct)
                    TextSource.writeGutter(line, width: width, into: body)
                    lineStart = body.length
                }
                first = false
                if !piece.isEmpty { body.t(TextSource.string(of: piece), color, font) }
            }
        }
    }

    /// Open elements are tracked `maxDepth` deep. Past that they are only
    /// counted: a closing tag is looked up in the stack, and a document of
    /// tags that never close would make every lookup longer than the last.
    private struct OpenElements {
        static let maxDepth = 128
        private(set) var names: [String] = []
        private var uncounted = 0

        var last: String? { uncounted > 0 ? nil : names.last }

        mutating func open(_ name: String) {
            if names.count < OpenElements.maxDepth { names.append(name) } else { uncounted += 1 }
        }

        mutating func close(_ name: String) {
            if uncounted > 0 {
                uncounted -= 1
            } else if let match = names.lastIndex(of: name) {
                names.removeSubrange(match...)
            }
        }
    }

    private func highlight(_ c: [Unicode.Scalar], into out: inout Emitter) {
        var open = OpenElements()
        var i = 0

        func starts(_ s: String, at k: Int) -> Bool {
            c[k...].starts(with: s.unicodeScalars)
        }
        /// Index just past `terminator`, or the end of input if it never comes.
        func past(_ terminator: String, from k: Int) -> Int {
            var j = k
            while j < c.count, !starts(terminator, at: j) { j += 1 }
            return min(j + terminator.unicodeScalars.count, c.count)
        }

        while i < c.count {
            if starts("<!--", at: i) {
                let end = past("-->", from: i + 4)
                out.emit(c[i..<end], PreviewStyle.comment)
                i = end
            } else if starts("<![CDATA[", at: i) {
                out.emit(c[i..<i + 9], PreviewStyle.punct)
                var j = i + 9
                while j < c.count, !starts("]]>", at: j) { j += 1 }
                out.emit(c[(i + 9)..<j], textColor(open.last))
                out.emit(c[j..<min(j + 3, c.count)], PreviewStyle.punct)
                i = min(j + 3, c.count)
            } else if starts("<!", at: i) {
                let end = past(">", from: i + 2)
                out.emit(c[i..<end], PreviewStyle.dim)
                i = end
            } else if c[i] == "<" {
                i = tag(c, from: i, open: &open, into: &out)
            } else if c[i] == "&" {
                var j = i + 1
                while j < c.count, j - i < 12, c[j] != ";", c[j] != "<", c[j] != "&",
                      !c[j].properties.isWhitespace { j += 1 }
                let end = j < c.count && c[j] == ";" ? j + 1 : i + 1
                out.emit(c[i..<end], end > i + 1 ? PreviewStyle.tag : textColor(open.last))
                i = end
            } else {
                var j = i
                while j < c.count, c[j] != "<", c[j] != "&" { j += 1 }
                out.emit(c[i..<j], textColor(open.last))
                i = j
            }
        }
    }

    /// Colours one `<name attr="v">`, `</name>`, `<name/>` or `<?xml … ?>`,
    /// updates the open-element stack, and returns the index just past it.
    private func tag(_ c: [Unicode.Scalar], from start: Int, open: inout OpenElements,
                     into out: inout Emitter) -> Int {
        var i = start + 1
        let closing = i < c.count && c[i] == "/"
        let instruction = i < c.count && c[i] == "?"
        if closing || instruction { i += 1 }
        out.emit(c[start..<i], PreviewStyle.punct)

        let isNameChar = { (s: Unicode.Scalar) in
            // Of ASCII, only the letters are alphabetic and only the digits numeric.
            s.isASCII ? (s.value | 0x20 >= 0x61 && s.value | 0x20 <= 0x7A) || (s.value >= 0x30 && s.value <= 0x39)
                    || s == "-" || s == "_" || s == "." || s == ":"
                : s.properties.isAlphabetic || s.properties.numericType != nil
        }
        let nameStart = i
        while i < c.count, isNameChar(c[i]) { i += 1 }
        let name = TextSource.string(of: c[nameStart..<i])
        let (color, font) = instruction ? (PreviewStyle.tag, PreviewStyle.mono) : nameStyle(name)
        out.emit(c[nameStart..<i], color, font)

        var selfClosing = false
        while i < c.count, c[i] != ">" {
            if c[i] == "\"" || c[i] == "'" {
                var j = i + 1
                while j < c.count, c[j] != c[i] { j += 1 }
                j = min(j + 1, c.count)
                out.emit(c[i..<j], PreviewStyle.string)
                i = j
            } else if c[i] == "<" {
                // An unclosed tag; let the caller start over on the next one.
                break
            } else if isNameChar(c[i]) {
                var j = i
                while j < c.count, isNameChar(c[j]) { j += 1 }
                out.emit(c[i..<j], attributeColor)
                i = j
            } else {
                selfClosing = c[i] == "/" || (instruction && c[i] == "?")
                out.emit(c[i..<i + 1], PreviewStyle.punct)
                i += 1
            }
        }
        if i < c.count, c[i] == ">" {
            out.emit(c[i..<i + 1], PreviewStyle.punct)
            i += 1
        }

        if name.isEmpty || instruction || selfClosing { return i }
        if closing { open.close(name) } else { open.open(name) }
        return i
    }
}
