import Foundation

/// Colors a stylesheet in one pass, front to back, and records a color per
/// UTF-16 unit. What a word means depends on where it stands (selector,
/// property or value), so a keyword list would not do; the scanner follows
/// the structure instead, with a stack of open blocks (CSSBlocks.swift) or,
/// for Sass and Stylus, the indentation (CSSIndented.swift).
///
/// This colors; it does not parse. Every decision looks at the next few
/// characters at most (`lookahead`), so a wrong guess stays local and the
/// whole pass is linear.
struct CSSScanner {

    /// What the previewer paints; the raw value is what `colors` holds.
    enum Color: UInt8 { case plain, key, string, number, literal, tag, comment, punct }

    /// Selector words are `tag`; in a value, words are plain and `(` is punct.
    enum Mode { case selector, value }

    /// What the statements inside a `{` are. `group`: selectors (top level,
    /// `@media`). `rule`: a mix of declarations and nested rules, decided
    /// per statement. `decls`: declarations only (`@font-face`).
    enum Block { case group, rule, decls }

    static let maxDepth = 40
    static let lookahead = 200

    let u: [UInt16]
    /// `//` starts a comment: everything but plain CSS.
    let lineComments: Bool
    /// Sass and Stylus: a statement ends at the line end, braces mean nothing.
    let indented: Bool

    var colors: [UInt8]
    var i = 0
    var blocks: [Block] = []
    /// Where nesting went past `maxDepth`. The scanner stops there.
    var overflowAt: Int?
    /// The last `/* */`, so a fallback that starts mid-comment knows it.
    var lastBlockComment = 0..<0

    // An unquoted `url(` that fails to close fails for the rest of its line, and
    // remembering that keeps a line of them from costing n squared. A quote needs
    // no memory: once one fails, a later unescaped quote on the line would have closed it.
    private var lineEndCache = (from: -1, end: -1)
    private var failedParenLine = -1
    /// Parens open inside a `url(` that starts with `#{`, `$` or `@`: colored token
    /// by token, but its `//` is part of the address.
    private var urlNesting = 0
    /// Units spent on `looksLikeDeclaration` reads that found no end.
    var endlessReads = 0

    init(_ units: [UInt16], lineComments: Bool, indented: Bool) {
        u = units
        self.lineComments = lineComments
        self.indented = indented
        colors = [UInt8](repeating: Color.plain.rawValue, count: units.count)
    }

    // MARK: - characters

    func at(_ j: Int) -> UInt16 { j >= 0 && j < u.count ? u[j] : 0 }

    static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
    static func isLetter(_ c: UInt16) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }
    static func isWordStart(_ c: UInt16) -> Bool { isLetter(c) || c == Ch.underscore || c >= 0x80 || c == Ch.backslash }
    static func isWordPart(_ c: UInt16) -> Bool { isWordStart(c) || isDigit(c) || c == Ch.minus }
    static func isBlank(_ c: UInt16) -> Bool { c == Ch.space || c == Ch.tab || c == Ch.cr || c == Ch.newline }

    mutating func paint(_ from: Int, _ to: Int, _ color: Color) {
        guard color != .plain, from < to else { return }
        for k in from..<min(to, colors.count) { colors[k] = color.rawValue }
    }

    /// End of the word that starts at `j`: letters, digits, `_`, `-`, and an
    /// escaped character as in `.a\:b`.
    func endOfWord(_ j: Int) -> Int {
        var k = j
        while k < u.count {
            if u[k] == Ch.backslash { k += 2 } else if Self.isWordPart(u[k]) { k += 1 } else { break }
        }
        return min(k, u.count)
    }

    /// Index of the next newline at or after `j`, or the end of the text.
    mutating func lineEnd(_ j: Int) -> Int {
        if j >= lineEndCache.from, j <= lineEndCache.end { return lineEndCache.end }
        var k = j
        while k < u.count, u[k] != Ch.newline { k += 1 }
        lineEndCache = (j, k)
        return k
    }

    // MARK: - tokens, each returning where it ends

    /// `/* */`, or `//` to the end of the line where the dialect has it. Not
    /// after a `:`, so `http://` in a value is not a comment.
    mutating func scanComment() -> Int? {
        guard at(i) == Ch.slash else { return nil }
        if at(i + 1) == Ch.star {
            var j = i + 2
            var end = u.count
            while j + 1 < u.count {
                if u[j] == Ch.star, u[j + 1] == Ch.slash { end = j + 2; break }
                j += 1
            }
            paint(i, end, .comment)
            lastBlockComment = i..<end
            return end
        }
        guard lineComments, at(i + 1) == Ch.slash, at(i - 1) != Ch.colon else { return nil }
        let end = lineEnd(i)
        paint(i, end, .comment)
        return end
    }

    /// A string stays on its line, so an unclosed quote is shown plain
    /// instead of coloring the rest of the file.
    mutating func scanString() -> Int? {
        let quote = u[i]
        let limit = lineEnd(i)
        var j = i + 1
        while j < limit {
            if u[j] == Ch.backslash { j += 2; continue }
            if u[j] == quote { return j + 1 }
            j += 1
        }
        return nil
    }

    /// `#{…}` or `@{…}` starting at its `#` or `@`; short ones only (`lookahead`).
    func interpolationEnd(from start: Int) -> Int? {
        var depth = 0
        var j = start + 1
        let limit = min(u.count, start + Self.lookahead)
        while j < limit {
            if u[j] == Ch.lbrace { depth += 1 } else if u[j] == Ch.rbrace {
                depth -= 1
                if depth == 0 { return j + 1 }
            }
            j += 1
        }
        return nil
    }

    /// `12px`, `-.5em`, `50%`, `1e3`, `2`. Nil when there are no digits.
    func numberEnd(from start: Int) -> Int? {
        var k = start
        if at(k) == Ch.plus || at(k) == Ch.minus { k += 1 }
        var digits = 0
        while Self.isDigit(at(k)) { k += 1; digits += 1 }
        if at(k) == Ch.dot, Self.isDigit(at(k + 1)) {
            k += 1
            while Self.isDigit(at(k)) { k += 1; digits += 1 }
        }
        guard digits > 0 else { return nil }
        if at(k) | 0x20 == 0x65 {                                   // 1e3, 2E-3, but not 1em
            let sign = at(k + 1) == Ch.plus || at(k + 1) == Ch.minus
            if Self.isDigit(at(k + (sign ? 2 : 1))) {
                k += sign ? 2 : 1
                while Self.isDigit(at(k)) { k += 1 }
            }
        }
        if at(k) == Ch.percent { return k + 1 }
        while Self.isLetter(at(k)) { k += 1 }
        return k
    }

    func startsNumber(_ j: Int) -> Bool {
        let c = at(j)
        if Self.isDigit(c) || (c == Ch.dot && Self.isDigit(at(j + 1))) { return true }
        return (c == Ch.plus || c == Ch.minus) && (Self.isDigit(at(j + 1)) || (at(j + 1) == Ch.dot && Self.isDigit(at(j + 2))))
    }

    /// The `)` that closes an unquoted `url(`, from `start`. Not for a quote,
    /// a variable or an interpolation: those are colored as usual.
    mutating func unquotedURLEnd(from start: Int) -> Int? {
        let first = at(start)
        guard start < u.count, first != Ch.quote, first != Ch.apostrophe, first != Ch.rparen,
              first != Ch.dollar, first != Ch.at, !(first == Ch.hash && at(start + 1) == Ch.lbrace) else { return nil }
        let limit = lineEnd(start)
        if failedParenLine == limit { return nil }
        var j = start
        while j < limit {
            if u[j] == Ch.backslash { j += 2; continue }
            if u[j] == Ch.rparen { return j }
            j += 1
        }
        failedParenLine = limit
        return nil
    }

    // MARK: - one statement

    /// Colors tokens from `i` until the statement ends and stops there, in
    /// front of the `{`, `;` or `}` that ended it, or at a line end in the
    /// indented dialects. The caller decides what that character means.
    mutating func scanStatement(_ mode: Mode) {
        var parens = 0
        urlNesting = 0
        while i < u.count {
            let c = u[i]
            switch c {
            case Ch.space, Ch.tab, Ch.cr:
                i += 1
            case Ch.newline:
                if indented { return }
                i += 1
            case Ch.lbrace, Ch.rbrace, Ch.semicolon:
                if !indented { return }
                paint(i, i + 1, .punct)
                i += 1
            case Ch.slash:
                if urlNesting > 0, at(i + 1) == Ch.slash { i += 1 } else if let end = scanComment() { i = end } else { i += 1 }
            case Ch.quote, Ch.apostrophe:
                if let end = scanString() { paint(i, end, .string); i = end } else { i += 1 }
            case Ch.hash:
                if at(i + 1) == Ch.lbrace, let end = interpolationEnd(from: i) {
                    paint(i, end, .literal)
                    i = end
                } else {
                    let end = max(endOfWord(i + 1), i + 1)           // `#fff` is a color, `#main` an id
                    paint(i, end, mode == .value ? .number : .tag)
                    i = end
                }
            case Ch.at, Ch.dollar, Ch.bang:
                if c == Ch.at, at(i + 1) == Ch.lbrace, let end = interpolationEnd(from: i) {
                    paint(i, end, .literal)
                    i = end
                } else {
                    let end = max(endOfWord(i + 1), i + 1)
                    paint(i, end, end > i + 1 ? .literal : .plain)
                    i = end
                }
            case Ch.comma:
                paint(i, i + 1, .punct)
                i += 1
            case Ch.colon:
                paint(i, i + 1, mode == .value ? .punct : .tag)
                i += 1
            case Ch.lparen, Ch.rparen:
                parens = max(0, parens + (c == Ch.lparen ? 1 : -1))
                if urlNesting > 0 { urlNesting += c == Ch.lparen ? 1 : -1 }
                paint(i, i + 1, mode == .value ? .punct : .tag)
                i += 1
            default:
                scanOther(mode, parens)
            }
        }
    }

    /// Words, numbers and the characters that are only meaningful in a selector.
    private mutating func scanOther(_ mode: Mode, _ parens: Int) {
        let c = u[i]
        if mode == .selector, parens == 0, c == Ch.gt || c == Ch.tilde || c == Ch.plus || c == Ch.ampersand {
            paint(i, i + 1, .punct)
            i += 1
            return
        }
        if mode == .value, startsNumber(i), let end = numberEnd(from: i) {
            paint(i, end, .number)
            i = end
            return
        }
        guard Self.isWordStart(c) || (c == Ch.minus && (Self.isWordStart(at(i + 1)) || at(i + 1) == Ch.minus)) else {
            paint(i, i + 1, mode == .selector ? .tag : .plain)
            i += 1
            return
        }
        let end = endOfWord(i)
        guard mode == .value else {
            paint(i, end, .tag)
            i = end
            return
        }
        if end - i == 3, at(end) == Ch.lparen, u[i] | 0x20 == 0x75, u[i + 1] | 0x20 == 0x72, u[i + 2] | 0x20 == 0x6C {
            paint(i, end, .key)                                       // url(
            paint(end, end + 1, .punct)
            var k = end + 1
            while at(k) == Ch.space || at(k) == Ch.tab { k += 1 }
            if let close = unquotedURLEnd(from: k) {
                paint(k, close, .string)
                paint(close, close + 1, .punct)
                i = close + 1
                return
            }
            i = end + 1
            if at(k) == Ch.dollar || at(k) == Ch.at || (at(k) == Ch.hash && at(k + 1) == Ch.lbrace) { urlNesting = 1 }
            return
        }
        if at(end) == Ch.lparen {
            paint(i, end, .key)                                       // calc(, var(, rgb(
        } else if u[i] == Ch.minus, at(i + 1) == Ch.minus {
            paint(i, end, .literal)                                   // var(--brand): a variable
        } else if parens > 0 {
            var k = end
            while at(k) == Ch.space || at(k) == Ch.tab { k += 1 }
            if at(k) == Ch.colon { paint(i, end, .key) }              // (min-width: 600px), (a: b)
        }
        i = end
    }
}
