import AppKit

/// Text with no grammar of its own here: shell startup files, ignore lists,
/// `.conf`, and source in languages macOS has never heard of.
///
/// Deliberately shallow. It knows where comments start, what a quoted string
/// is, and for shell files `$variables`, `NAME=` assignments and a handful of
/// keywords. That is most of what you scan an rc file for, and every rule is
/// one a wrong guess cannot spread past the end of its line — except block
/// comments, which only the C-like syntax turns on.
enum PlainTextRenderer {

    struct Syntax {
        var lineComments: [String] = []
        var blockComment: (open: String, close: String)?
        var quotes: Set<Character> = []
        /// Vimscript: `"` opens a comment at the start of a line and a string
        /// anywhere else.
        var commentsOnlyAtLineStart = false
        var variables = false
        var assignments = false
        var keywords: Set<String> = []
        /// Letters that may sit right before a quote and still open a string:
        /// Python's `f"…"`, `r'…'`, `rb"…"`.
        var stringPrefixes: Set<Character> = []
        /// Minified code (a line over 5,000 characters) gets line breaks
        /// first, like the XML previewer does: see CodeReflow.
        var reflowsMinified = false
        /// PHP: `#[` opens an attribute, not a comment.
        var hashAttributes = false
        /// Python: a comment starts at its marker wherever that is, as in
        /// `x = 1# one`. Elsewhere a `#` inside a word is part of it.
        var commentsAnywhere = false

        /// No colour at all, just the gutter. For text we know nothing about.
        static let plain = Syntax()

        /// `#` comments: ignore files, `.conf`, Ruby DSLs, Starlark, HCL-lite.
        static let hash = Syntax(lineComments: ["#"], quotes: ["\"", "'"], assignments: true)

        static let shell = Syntax(
            lineComments: ["#"], quotes: ["\"", "'", "`"], variables: true, assignments: true,
            keywords: ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done",
                       "case", "esac", "in", "function", "return", "export", "local", "readonly",
                       "declare", "typeset", "unset", "source", "alias", "unalias", "set",
                       "setopt", "unsetopt", "shopt", "autoload", "bindkey", "zstyle", "zmodload",
                       "eval", "exec", "trap"])

        static let cLike = Syntax(lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"])

        /// Terraform, Nomad, Nix: `#` and `//` and `/* */` all appear.
        static let hcl = Syntax(lineComments: ["#", "//"], blockComment: ("/*", "*/"),
                                quotes: ["\""], assignments: true)

        static let dashes = Syntax(lineComments: ["--"], quotes: ["\"", "'"])

        static let semicolon = Syntax(lineComments: [";"], quotes: ["\""])

        static let vim = Syntax(lineComments: ["\""], quotes: ["'", "\""], commentsOnlyAtLineStart: true)
    }

    /// Reads at most `maxBytes` and renders at most `maxLines` lines.
    static func render(url: URL, syntax: Syntax, maxBytes: Int = 4 << 20,
                       maxLines: Int = 5000) throws -> NSAttributedString {
        let source = try read(url, syntax, maxBytes: maxBytes, maxLines: maxLines)
        let tokens = Tokens(syntax)
        var inBlock = false

        return source.document(url) { _, line, body in
            inBlock = scanLine(line, syntax, tokens, inBlock: inBlock, into: body)
        }
    }

    // MARK: - scanning

    // Lines are scanned as UTF-16 units, not Characters. Every marker this
    // renderer knows is ASCII, and a minified bundle is megabytes of one line:
    // Unicode property lookups per Character made that take seconds.
    private typealias Unit = UInt16

    private static func unit(_ scalar: Unicode.Scalar) -> Unit { Unit(scalar.value) }

    private static let space = unit(" "), tab = unit("\t"), dash = unit("-"), dot = unit(".")
    private static let equals = unit("="), dollar = unit("$"), backslash = unit("\\"), apostrophe = unit("'")
    private static let colon = unit(":"), semicolon = unit(";"), openParen = unit("("), underscore = unit("_")
    private static let openBrace = unit("{"), closeBrace = unit("}")
    private static let export = Array("export ".utf16)
    private static let slashes = Array("//".utf16)
    private static let specialVariables = Set("?#@*!$-0123456789".utf16)

    private static let alphanumerics = CharacterSet.alphanumerics
    private static let digits = CharacterSet.decimalDigits

    private static func isAlphanumeric(_ u: Unit) -> Bool {
        if u < 0x80 { return (u >= 0x30 && u <= 0x39) || (u | 0x20 >= 0x61 && u | 0x20 <= 0x7A) }
        guard let scalar = Unicode.Scalar(u) else { return false }
        return alphanumerics.contains(scalar)
    }

    private static func isWord(_ u: Unit) -> Bool { u == underscore || isAlphanumeric(u) }

    private static func isDigit(_ u: Unit) -> Bool {
        if u < 0x80 { return u >= 0x30 && u <= 0x39 }
        guard let scalar = Unicode.Scalar(u) else { return false }
        return digits.contains(scalar)
    }

    /// The markers of a syntax as UTF-16, made once per file: they are
    /// compared at every position of every line.
    private struct Tokens {
        let lineComments: [[Unit]]
        let blockOpen: [Unit]
        let blockClose: [Unit]
        let quotes: [Unit]
        let stringPrefixes: Set<Unit>

        init(_ syntax: Syntax) {
            lineComments = syntax.lineComments.map { Array($0.utf16) }
            blockOpen = Array((syntax.blockComment?.open ?? "").utf16)
            blockClose = Array((syntax.blockComment?.close ?? "").utf16)
            quotes = syntax.quotes.flatMap { Array(String($0).utf16) }
            stringPrefixes = Set(syntax.stringPrefixes.flatMap { Array(String($0).utf16) })
        }
    }

    /// Minified code, with a line over `TextSource.maxLineLength`, gets line
    /// breaks first when the syntax asks for it, as XMLHighlighter does for XML.
    private static func read(_ url: URL, _ syntax: Syntax, maxBytes: Int, maxLines: Int) throws -> TextSource {
        guard syntax.reflowsMinified else {
            return try TextSource.read(url, maxBytes: maxBytes, maxLines: maxLines)
        }
        let totalBytes = fileSize(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        var truncated = (totalBytes ?? 0) > data.count
        let decoded = try TextSource.decode(data, truncated: truncated)
        var text = decoded.text
        var notes = decoded.note.map { [$0] } ?? []
        if CodeReflow.isMinified(text, limit: TextSource.maxLineLength) {
            let reflowed = CodeReflow.reflow(text, maxLines: maxLines)
            text = reflowed.text
            truncated = truncated || reflowed.stoppedEarly
            notes.append("minified, line breaks added")
        }
        return TextSource(text: text, totalBytes: totalBytes, truncated: truncated, notes: notes, maxLines: maxLines)
    }

    /// Colors one line and returns whether a block comment is still open.
    /// For the Markdown previewer's fenced code blocks.
    static func scanLine(_ line: String, _ syntax: Syntax, inBlock: Bool,
                         into out: NSMutableAttributedString) -> Bool {
        scanLine(line, syntax, Tokens(syntax), inBlock: inBlock, into: out)
    }

    /// Colors one line and returns whether a block comment is still open.
    ///
    /// The line goes in whole, as plain text, and tokens are then painted
    /// over it by range. One append per line instead of one per token.
    private static func scanLine(_ line: String, _ syntax: Syntax, _ tokens: Tokens, inBlock: Bool,
                                 into out: NSMutableAttributedString) -> Bool {
        let c = Array(line.utf16)
        let base = out.length
        out.t(line, PreviewStyle.plain)
        func emit(_ range: Range<Int>, _ color: NSColor) {
            guard !range.isEmpty, color != PreviewStyle.plain else { return }
            out.addAttribute(.foregroundColor, value: color,
                             range: NSRange(location: base + range.lowerBound, length: range.count))
        }

        var i = 0
        if inBlock, !tokens.blockClose.isEmpty {
            guard let close = find(tokens.blockClose, in: c, from: 0) else {
                emit(0..<c.count, PreviewStyle.comment)
                return true
            }
            i = close + tokens.blockClose.count
            emit(0..<i, PreviewStyle.comment)
        }

        var indent = i
        while indent < c.count, c[indent] == space || c[indent] == tab { indent += 1 }
        emit(i..<indent, PreviewStyle.punct)
        i = indent

        // `export PATH=…`, `FOO=bar`, `key = value`. Shell forbids the spaces
        // around `=`; config files allow them.
        if syntax.assignments {
            var j = i
            if syntax.variables, c.count - j > export.count, matches(export, c, at: j) {
                emit(j..<j + export.count - 1, PreviewStyle.literal)
                emit(j + export.count - 1..<j + export.count, PreviewStyle.punct)
                j += export.count
                i = j
            }
            while j < c.count, isWord(c[j]) || c[j] == dot || c[j] == dash { j += 1 }
            var eq = j
            if !syntax.variables { while eq < c.count, c[eq] == space || c[eq] == tab { eq += 1 } }
            if j > i, eq < c.count, c[eq] == equals, c[i] != dash {
                emit(i..<j, PreviewStyle.key)
                emit(j..<eq + 1, PreviewStyle.punct)
                i = eq + 1
            }
        }

        // An unclosed quote or `${` is looked for to the end of the line. A
        // line made of nothing else would cost its length squared, so after
        // a few misses the rest of the line is left plain.
        var misses = 0
        let maxMisses = 32

        var plainStart = i
        while i < c.count {
            let u = c[i]

            if tokens.lineComments.contains(where: { startsComment($0, c, at: i, indent, syntax) }) {
                emit(plainStart..<i, PreviewStyle.plain)
                emit(i..<c.count, PreviewStyle.comment)
                return false
            }
            if !tokens.blockOpen.isEmpty, matches(tokens.blockOpen, c, at: i) {
                emit(plainStart..<i, PreviewStyle.plain)
                guard let close = find(tokens.blockClose, in: c, from: i + tokens.blockOpen.count) else {
                    emit(i..<c.count, PreviewStyle.comment)
                    return true
                }
                let end = close + tokens.blockClose.count
                emit(i..<end, PreviewStyle.comment)
                i = end
                plainStart = i
                continue
            }
            if misses < maxMisses, tokens.quotes.contains(u), opensString(c, at: i, tokens) {
                if let end = endOfQuoted(c, from: i) {
                    emit(plainStart..<i, PreviewStyle.plain)
                    emit(i..<end, PreviewStyle.string)
                    i = end
                    plainStart = i
                    continue
                }
                misses += 1
            }
            if misses < maxMisses, syntax.variables, u == dollar {
                if let end = endOfVariable(c, from: i) {
                    emit(plainStart..<i, PreviewStyle.plain)
                    emit(i..<end, PreviewStyle.tag)
                    i = end
                    plainStart = i
                    continue
                }
                if i + 1 < c.count, c[i + 1] == openBrace { misses += 1 }
            }
            if isWord(u) {
                var j = i + 1
                while j < c.count, isWord(c[j]) { j += 1 }
                let boundary = i == 0 || !(isWord(c[i - 1]) || c[i - 1] == dash || c[i - 1] == dot)
                let after = j == c.count || c[j] != dash              // `set-option` is not `set`
                if boundary, after, !syntax.keywords.isEmpty,
                   syntax.keywords.contains((line as NSString).substring(with: NSRange(location: i, length: j - i))) {
                    emit(plainStart..<i, PreviewStyle.plain)
                    emit(i..<j, PreviewStyle.literal)
                    plainStart = j
                } else if boundary, !tokens.lineComments.isEmpty, c[i..<j].allSatisfy(isDigit) {
                    emit(plainStart..<i, PreviewStyle.plain)
                    emit(i..<j, PreviewStyle.number)
                    plainStart = j
                }
                i = j
                continue
            }
            i += 1
        }
        emit(plainStart..<c.count, PreviewStyle.plain)
        return false
    }

    /// `#` only starts a comment at a word boundary, as in the shell, so
    /// `url#anchor` and `$#` stay what they are. `//` has to dodge `https://`.
    private static func startsComment(_ prefix: [Unit], _ c: [Unit], at i: Int,
                                      _ lineStart: Int, _ syntax: Syntax) -> Bool {
        guard matches(prefix, c, at: i) else { return false }
        if syntax.hashAttributes, prefix == [unit("#")], i + 1 < c.count, c[i + 1] == unit("[") { return false }
        if syntax.commentsOnlyAtLineStart { return i == lineStart }
        if syntax.commentsAnywhere { return true }
        guard i > 0 else { return true }
        let before = c[i - 1]
        if prefix == slashes { return before != colon }
        return before == space || before == tab || before == semicolon || before == openParen
    }

    /// A quote opens a string only where a word could start, so the
    /// apostrophe in `don't` in a comment-less `.gitignore` stays plain. Up to
    /// two of the syntax's string prefixes may come first, as in `rb"…"`.
    private static func opensString(_ c: [Unit], at i: Int, _ tokens: Tokens) -> Bool {
        var start = i
        while start > 0, i - start < 2, tokens.stringPrefixes.contains(c[start - 1]) { start -= 1 }
        return start == 0 || !isAlphanumeric(c[start - 1])
    }

    /// Index just past the closing quote, or nil if the line never closes it —
    /// then the quote is shown plain rather than coloring the rest red.
    private static func endOfQuoted(_ c: [Unit], from start: Int) -> Int? {
        let quote = c[start]
        var i = start + 1
        while i < c.count {
            if quote != apostrophe, c[i] == backslash { i += 2; continue }
            if c[i] == quote { return i + 1 }
            i += 1
        }
        return nil
    }

    /// `$NAME`, `${NAME:-default}`, `$1`, `$?`, `$#`.
    private static func endOfVariable(_ c: [Unit], from start: Int) -> Int? {
        let i = start + 1
        guard i < c.count else { return nil }
        if c[i] == openBrace {
            guard let close = c[i...].firstIndex(of: closeBrace) else { return nil }
            return close + 1
        }
        if specialVariables.contains(c[i]) { return i + 1 }
        var j = i
        while j < c.count, isWord(c[j]) { j += 1 }
        return j > i ? j : nil
    }

    private static func matches(_ token: [Unit], _ c: [Unit], at i: Int) -> Bool {
        guard i + token.count <= c.count else { return false }
        for k in token.indices where c[i + k] != token[k] { return false }
        return true
    }

    private static func find(_ token: [Unit], in c: [Unit], from start: Int) -> Int? {
        var i = start
        while i < c.count {
            if matches(token, c, at: i) { return i }
            i += 1
        }
        return nil
    }
}
