import AppKit

/// The Markdown source, coloured, with line numbers: the Source side of the
/// Markdown previewer's switch. Same palette and layout as the other
/// previewers in this project.
///
/// Line by line, like the YAML previewer: block syntax is recognised at the
/// start of a line, inline syntax only within the line, so an unclosed `*`
/// or backtick can never colour the rest of the file. Only front matter and
/// HTML comments span lines here. Which lines are code is not worked out
/// here at all: Foundation's parser, the one Preview renders with, says so,
/// so the two sides agree on every fence, indented block and container.
/// Code with a known language tag gets that language's colours.
enum MarkdownSourceRenderer {

    static func render(url: URL, maxBytes: Int = 2 << 20, maxLines: Int = 5000) throws -> NSAttributedString {
        let source = try TextSource.read(url, maxBytes: maxBytes, maxLines: maxLines)
        var front = 0
        if source.lines.first == "---",
           let end = source.lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
            front = end + 1
        }
        var writer = LineWriter(frontMatterLines: front,
                                code: codeLines(Array(source.lines.dropFirst(front)), offset: front))
        return source.document(url) { n, line, body in
            writer.write(Array(line), index: n, into: body)
        }
    }

    /// One line of a code block: its fence, when it has one, or code.
    struct CodeLine {
        enum Part { case open(column: Int), close, body }
        var part = Part.body
        var syntax: PlainTextRenderer.Syntax?
        var startsBlock = false
    }

    /// The lines the parser puts in a code block, by line number. A lone
    /// carriage return ends a line for the parser and not for TextSource,
    /// so it is blanked to keep the two counts the same.
    static func codeLines(_ lines: [String], offset: Int) -> [Int: CodeLine] {
        var options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        options.appliesSourcePositionAttributes = true
        let text = lines.joined(separator: "\n").replacingOccurrences(of: "\r", with: " ")
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return [:] }

        var result: [Int: CodeLine] = [:]
        for run in parsed.runs {
            guard let position = run.markdownSourcePosition, let components = run.presentationIntent?.components,
                  let block = components.first(where: { if case .codeBlock = $0.kind { return true }; return false }),
                  case .codeBlock(let language) = block.kind else { continue }
            let start = position.startLine - 1
            let end = min(position.endColumn == 0 ? position.endLine - 2 : position.endLine - 1, lines.count - 1)
            guard start >= 0, start <= end else { continue }
            let syntax = MarkdownCode.syntax(for: language?.split(separator: " ").first.map(String.init))
            for n in start...end {
                result[n + offset] = CodeLine(syntax: syntax, startsBlock: n == start)
            }

            // An indented block has a line of text for each of its lines; a
            // fenced one has none for its fences.
            let textLines = parsed[run.range].characters.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            guard textLines <= end - start else { continue }
            let opener = Array(lines[start])
            let column = min(max(position.startColumn - 1, 0), opener.count)
            guard column < opener.count, opener[column] == "`" || opener[column] == "~" else { continue }
            let length = opener[column...].prefix { $0 == opener[column] }.count
            guard length >= 3 else { continue }
            result[start + offset]?.part = .open(column: column)
            let last = lines[end].trimmingCharacters(in: .whitespaces).drop { $0 == ">" || $0 == " " || $0 == "\t" }
            if end > start, last.count >= length, last.allSatisfy({ $0 == opener[column] }) {
                result[end + offset]?.part = .close
            }
        }
        return result
    }
}

/// Colours one line at a time and carries the few states that span lines.
private struct LineWriter {

    let frontMatterLines: Int
    let code: [Int: MarkdownSourceRenderer.CodeLine]
    private var inBlockComment = false            // a /* */ inside a code block
    private var inHTMLComment = false

    init(frontMatterLines: Int, code: [Int: MarkdownSourceRenderer.CodeLine]) {
        self.frontMatterLines = frontMatterLines
        self.code = code
    }

    private static let mono = PreviewStyle.mono
    private static let bold = PreviewStyle.monoBold
    private static let italic = withTraits(PreviewStyle.mono, .italic)
    private static let boldItalic = withTraits(PreviewStyle.monoBold, .italic)

    private static func withTraits(_ font: NSFont, _ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
        return NSFont(descriptor: d, size: font.pointSize) ?? font
    }

    mutating func write(_ c: [Character], index: Int, into out: NSMutableAttributedString) {
        let line = String(c)
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if index < frontMatterLines {
            if index == 0 || index == frontMatterLines - 1 { out.t(line, PreviewStyle.punct) }
            else { yaml(c, into: out) }
            return
        }

        if let code = code[index] {
            if code.startsBlock { inBlockComment = false; inHTMLComment = false }
            switch code.part {
            case .open(let column) where column < c.count:
                let run = c[column...].prefix { $0 == c[column] }.count
                let tag = String(c[(column + run)...]).trimmingCharacters(in: .whitespaces)
                var end = c.count
                while end > 0, c[end - 1].unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains) { end -= 1 }
                out.t(String(c[..<(end - tag.count)]), PreviewStyle.punct)
                out.t(tag, PreviewStyle.tag)
                out.t(String(c[end...]), PreviewStyle.punct)
            case .open, .close:
                out.t(line, PreviewStyle.punct)
            case .body:
                if let syntax = code.syntax {
                    inBlockComment = PlainTextRenderer.scanLine(line, syntax, inBlock: inBlockComment, into: out)
                } else {
                    out.t(line, PreviewStyle.string)
                }
            }
            return
        }
        if inHTMLComment { inline(c, from: 0, table: false, into: out); return }
        // --- block syntax at the start of the line ---
        var i = c.prefix { $0 == " " || $0 == "\t" }.count
        out.t(String(c[0..<i]), PreviewStyle.punct)

        if i < c.count, c[i] == "#" {             // # Heading
            let hashes = c[i...].prefix { $0 == "#" }.count
            if hashes <= 6, i + hashes == c.count || c[i + hashes] == " " {
                out.t(String(c[i..<i + hashes]), PreviewStyle.punct)
                out.t(String(c[(i + hashes)...]), PreviewStyle.key, Self.bold)
                return
            }
        }
        if Self.isRule(trimmed) { out.t(String(c[i...]), PreviewStyle.punct); return }

        while i < c.count, c[i] == ">" {                         // > quote, > > nested
            var j = i + 1
            if j < c.count, c[j] == " " { j += 1 }
            out.t(String(c[i..<j]), PreviewStyle.literal)
            i = j
        }
        let spaces = c[i...].prefix { $0 == " " }.count
        if spaces > 0, Self.listMarker(c, at: i + spaces) != nil {
            out.t(String(c[i..<i + spaces]), PreviewStyle.punct)
            i += spaces
        }
        if let end = Self.listMarker(c, at: i) {                 // - item, 1. item, - [ ] task
            out.t(String(c[i..<end]), PreviewStyle.literal)
            i = end
        }
        inline(c, from: i, table: trimmed.hasPrefix("|"), into: out)
    }

    // MARK: inline

    private mutating func inline(_ c: [Character], from start: Int, table: Bool,
                                 into out: NSMutableAttributedString) {
        var i = start
        var plain = ""
        func flush() { if !plain.isEmpty { out.t(plain, PreviewStyle.plain); plain = "" } }
        // What was looked for and not found in the rest of the line. It is
        // not further on either, so no later position searches for it again:
        // a line of unmatched `[` would otherwise take quadratic time.
        var missing: Set<String> = []
        var backticks: [Int: [Int]]?

        while i < c.count {
            if inHTMLComment {
                let close = Self.find("-->", in: c, from: i)
                let end = close.map { $0 + 3 } ?? c.count
                out.t(String(c[i..<end]), PreviewStyle.comment)
                if close != nil { inHTMLComment = false }
                i = end
                continue
            }
            let ch = c[i]
            if ch == "\\", i + 1 < c.count {                       // \* stays a star
                plain += String(c[i...i + 1]); i += 2; continue
            }
            if Self.matches("<!--", c, at: i) { flush(); inHTMLComment = true; continue }
            if ch == "`" {                                          // `code`, ``co`de``
                let run = c[i...].prefix { $0 == "`" }.count
                if backticks == nil { backticks = Self.backtickRuns(c, from: i) }
                if let close = Self.closingBackticks(run, from: i + run, &backticks!) {
                    flush()
                    out.t(String(c[i..<close + run]), PreviewStyle.string)
                    i = close + run
                    continue
                }
                plain += String(c[i..<i + run])
                i += run
                continue
            }
            if ch == "[" || (ch == "!" && i + 1 < c.count && c[i + 1] == "["),
               let link = Self.link(c, at: i, &missing) {           // [text](url), ![alt](src)
                flush()
                out.t(String(c[i..<link.textStart]), PreviewStyle.punct)
                out.t(String(c[link.textStart..<link.textEnd]), PreviewStyle.tag)
                out.t("](", PreviewStyle.punct)
                out.t(String(c[(link.textEnd + 2)..<link.end - 1]), PreviewStyle.dim)
                out.t(")", PreviewStyle.punct)
                i = link.end
                continue
            }
            if ch == "<", i + 1 < c.count, c[i + 1].isLetter || c[i + 1] == "/",
               let close = Self.find(">", in: c, from: i + 1, &missing) {  // <tag>, <https://…>
                flush()
                out.t(String(c[i...close]), PreviewStyle.dim)
                i = close + 1
                continue
            }
            if let span = Self.emphasis(c, at: i, &missing) {       // **bold**, *it*, ~~gone~~
                flush()
                out.t(String(c[i..<i + span.marker]), PreviewStyle.punct)
                let inner = String(c[(i + span.marker)..<span.close])
                switch c[i] {
                case "~":
                    out.append(NSAttributedString(string: inner, attributes: [
                        .font: Self.mono, .foregroundColor: PreviewStyle.plain,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
                default:
                    out.t(inner, PreviewStyle.plain, [Self.italic, Self.bold, Self.boldItalic][span.marker - 1])
                }
                out.t(String(c[span.close..<span.close + span.marker]), PreviewStyle.punct)
                i = span.close + span.marker
                continue
            }
            if table, ch == "|" { flush(); out.t("|", PreviewStyle.punct); i += 1; continue }
            plain.append(ch)
            i += 1
        }
        flush()
    }

    // MARK: recognisers

    /// `---`, `***`, `___` (spaces allowed), and setext `===` underlines.
    private static func isRule(_ s: String) -> Bool {
        let chars = s.filter { $0 != " " }
        guard let first = chars.first, "-*_=".contains(first), chars.count >= 3 else { return false }
        return chars.allSatisfy { $0 == first }
    }

    /// End of `- `, `* `, `+ `, `12. `, `3) `, plus a following `[ ] ` or `[x] `.
    private static func listMarker(_ c: [Character], at i: Int) -> Int? {
        guard i < c.count else { return nil }
        var j = i
        if "-*+".contains(c[j]) { j += 1 }
        else {
            while j < c.count, c[j].isNumber, j - i < 9 { j += 1 }
            guard j > i, j < c.count, c[j] == "." || c[j] == ")" else { return nil }
            j += 1
        }
        guard j < c.count, c[j] == " " else { return nil }
        j += 1
        if j + 3 < c.count, c[j] == "[", " xX".contains(c[j + 1]), c[j + 2] == "]", c[j + 3] == " " { j += 4 }
        return j
    }

    private static func link(_ c: [Character], at i: Int,
                             _ missing: inout Set<String>) -> (textStart: Int, textEnd: Int, end: Int)? {
        let textStart = c[i] == "!" ? i + 2 : i + 1
        guard let textEnd = find("](", in: c, from: textStart, &missing) else { return nil }
        // A later link starts at this `](` or after it, and finds no `)` there either.
        guard let close = find(")", in: c, from: textEnd + 2, &missing) else {
            missing.insert("](")
            return nil
        }
        return (textStart, textEnd, close + 1)
    }

    /// `***x***`, `**x**`, `*x*` (or with `_`) and `~~x~~`, closed on the same line.
    /// An underscore inside a word (`snake_case`) is not emphasis.
    private static func emphasis(_ c: [Character], at i: Int,
                                 _ missing: inout Set<String>) -> (marker: Int, close: Int)? {
        let ch = c[i]
        guard "*_~".contains(ch) else { return nil }
        if ch == "_", i > 0, c[i - 1].isLetter || c[i - 1].isNumber { return nil }
        let run = c[i...].prefix(ch == "~" ? 2 : 3).prefix { $0 == ch }.count
        if ch == "~", run < 2 { return nil }
        let open = i + run
        guard open < c.count, c[open] != " ",
              let close = find(String(repeating: ch, count: run), in: c, from: open + 1, &missing),
              c[close - 1] != " " else { return nil }
        return (run, close)
    }

    /// `key: value` and `# comments` of YAML front matter.
    private func yaml(_ c: [Character], into out: NSMutableAttributedString) {
        let line = String(c)
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { out.t(line, PreviewStyle.comment); return }
        guard let colon = c.firstIndex(of: ":") else { out.t(line, PreviewStyle.string); return }
        out.t(String(c[..<colon]), PreviewStyle.key)
        out.t(":", PreviewStyle.punct)
        let value = String(c[(colon + 1)...])
        let bare = value.trimmingCharacters(in: .whitespaces)
        let color: NSColor = ["true", "false", "null", "~", "yes", "no"].contains(bare.lowercased())
            ? PreviewStyle.literal
            : Double(bare) != nil ? PreviewStyle.number : PreviewStyle.string
        out.t(value, color)
    }

    private static func matches(_ token: String, _ c: [Character], at i: Int) -> Bool {
        let t = Array(token)
        return i + t.count <= c.count && Array(c[i..<i + t.count]) == t
    }

    private static func find(_ token: String, in c: [Character], from start: Int) -> Int? {
        let t = Array(token)
        guard let first = t.first, c.count >= t.count else { return nil }
        var i = start
        while i <= c.count - t.count {
            if c[i] == first, t.indices.allSatisfy({ c[i + $0] == t[$0] }) { return i }
            i += 1
        }
        return nil
    }

    /// Where each run of backticks starts, by length of the run, last one
    /// first. Made once per line: searching the line again for every length
    /// that opens a code span takes quadratic time.
    private static func backtickRuns(_ c: [Character], from start: Int) -> [Int: [Int]] {
        var runs: [Int: [Int]] = [:]
        var i = c.count
        while i > start {
            guard c[i - 1] == "`" else { i -= 1; continue }
            var first = i - 1
            while first > start, c[first - 1] == "`" { first -= 1 }
            runs[i - first, default: []].append(first)
            i = first
        }
        return runs
    }

    /// Start of the next run of exactly `run` backticks, which is what closes
    /// a code span. `start` only grows along a line, so runs before it are
    /// dropped for good.
    private static func closingBackticks(_ run: Int, from start: Int, _ runs: inout [Int: [Int]]) -> Int? {
        while let next = runs[run]?.last, next < start { runs[run]?.removeLast() }
        return runs[run]?.last
    }

    /// `find`, remembering in `missing` a token the rest of the line lacks.
    private static func find(_ token: String, in c: [Character], from start: Int,
                             _ missing: inout Set<String>) -> Int? {
        if missing.contains(token) { return nil }
        guard let found = find(token, in: c, from: start) else {
            missing.insert(token)
            return nil
        }
        return found
    }
}
