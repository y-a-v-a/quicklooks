import Foundation

/// The braces dialects: CSS, SCSS, Less, PostCSS. A stack of open blocks says
/// what the next statement can be; the rest is the token scanning of CSSScanner.
extension CSSScanner {

    /// Inside these at-rules the nested statements are selectors again, as at
    /// the top level, except where the at-rule itself sits inside a rule.
    private static let groupRules: Set<String> = ["media", "supports", "layer", "container", "document",
                                                  "-moz-document", "scope", "starting-style"]
    /// Inside these, only declarations.
    private static let declarationRules: Set<String> = ["font-face", "page", "property", "counter-style",
                                                        "font-palette-values", "viewport", "-ms-viewport"]

    mutating func runBraces() {
        while i < u.count, overflowAt == nil {
            let start = i
            switch u[i] {
            case Ch.space, Ch.tab, Ch.cr, Ch.newline:
                i += 1
            case Ch.rbrace:
                if !blocks.isEmpty { blocks.removeLast() }            // a stray `}` leaves the depth at 0
                paint(i, i + 1, .punct)
                i += 1
            case Ch.semicolon:
                paint(i, i + 1, .punct)
                i += 1
            case Ch.lbrace:
                open(.rule)
            case Ch.at where at(i + 1) != Ch.lbrace:                  // `@{name}` is a Less interpolation
                atRule()
            case Ch.slash:
                if let end = scanComment() { i = end } else { statement() }
            default:
                statement()
            }
            if i == start { i += 1 }
        }
    }

    /// Consumes the `{` at `i`. Nesting this deep is not a stylesheet anyone
    /// reads, so the scanner stops and the renderer falls back to the plain
    /// C-like colors for the rest of the file.
    private mutating func open(_ kind: Block) {
        paint(i, i + 1, .punct)
        i += 1
        blocks.append(kind)
        if blocks.count > Self.maxDepth { overflowAt = i - 1 }
    }

    /// `@media (…) {`, `@include x;`, `@import url(…);`, and Less `@var: 1;`,
    /// whose name is colored like any at-rule: both are `literal`.
    private mutating func atRule() {
        let nameEnd = endOfWord(i + 1)
        paint(i, nameEnd, .literal)
        let name = String(decoding: u[(i + 1)..<nameEnd], as: UTF16.self).lowercased()
        i = nameEnd
        scanStatement(.value)
        guard at(i) == Ch.lbrace else { return }
        if name.hasSuffix("keyframes") {
            open(.group)                                              // the steps `from`, `50%` are selectors
        } else if Self.declarationRules.contains(name) {
            open(.decls)
        } else if Self.groupRules.contains(name) {
            open(blocks.last == .rule ? .rule : .group)
        } else {
            open(.rule)                                               // @mixin, @include { }, @if, @each, …
        }
    }

    private mutating func statement() {
        switch blocks.last ?? .group {
        case .group:
            if u[i] == Ch.dollar { declaration() } else { scanStatement(.selector) }   // top-level `$var: 1px;`
        case .decls:
            declaration()
        case .rule:
            if looksLikeDeclaration() { declaration() } else { scanStatement(.selector) }
        }
    }

    /// The property or variable name, then the value. Shared with the
    /// indented dialects.
    mutating func declaration() {
        if at(i) == Ch.dollar || (at(i) == Ch.at && at(i + 1) != Ch.lbrace) {
            let end = max(endOfWord(i + 1), i + 1)
            paint(i, end, .literal)
            i = end
        } else {
            if at(i) == Ch.star { i += 1 }                            // the old IE hack `*zoom`
            var start = i
            while i < u.count {
                if u[i] == Ch.hash || u[i] == Ch.at, at(i + 1) == Ch.lbrace, let end = interpolationEnd(from: i) {
                    paint(start, i, .key)
                    paint(i, end, .literal)
                    i = end
                    start = end
                } else if Self.isWordPart(u[i]) {
                    i = endOfWord(i)
                } else {
                    break
                }
            }
            paint(start, i, .key)
        }
        scanStatement(.value)
    }

    /// Inside a rule `a:hover { }` and `color: red;` both start with a word
    /// and a colon. Only the first few hundred characters are read, up to the
    /// first `{`, `;` or `}`:
    ///
    /// - after the colon a space, digit, `#`, `$`, `(` or quote: a declaration
    /// - after it a letter (`a:hover`, minified `color:red`): the terminator
    ///   decides, `{` for a selector, `;` or `}` for a declaration, and none
    ///   within reach (a long `url(data:…)`) for a declaration
    /// - no colon: a selector if it ends in `{`
    ///
    /// A read that finds no end (an unclosed `(` hides every `;` and `{`
    /// after it) costs the whole lookahead, and a file of `x(;` repeated asks
    /// again at every statement. Those reads are paid for from a budget of one
    /// pass over the text; once it is spent they look 24 units ahead. A real
    /// stylesheet stays far under it: its reads end at the first `;`, and a
    /// long `url(data:…)` is a handful of reads against thousands of units.
    private mutating func looksLikeDeclaration() -> Bool {
        switch u[i] {
        case Ch.dollar:
            return true
        case Ch.minus:
            if at(i + 1) == Ch.minus { return true }                  // --custom-property
        case Ch.ampersand, Ch.gt, Ch.tilde, Ch.plus, Ch.lbracket, Ch.colon, Ch.dot, Ch.percent:
            return false                                              // selectors, and Less `.mixin();`
        case Ch.hash:
            if at(i + 1) != Ch.lbrace { return false }                // `#id`; `#{$p}: 1px` is a property
        case Ch.star:
            return Self.isWordStart(at(i + 1))
        default:
            break
        }

        var j = i
        let limit = min(u.count, i + (endlessReads > u.count ? 24 : Self.lookahead))
        var parens = 0
        var colon = -1
        var end: UInt16 = 0
        scan: while j < limit {
            let c = u[j]
            switch c {
            case Ch.quote, Ch.apostrophe:
                var k = j + 1
                while k < limit, u[k] != c { k += u[k] == Ch.backslash ? 2 : 1 }
                j = k + 1
                continue scan
            case Ch.hash, Ch.at:
                if at(j + 1) == Ch.lbrace, let close = interpolationEnd(from: j) { j = close; continue scan }
            case Ch.lparen:
                parens += 1
            case Ch.rparen:
                parens = max(0, parens - 1)
            case Ch.colon:
                if parens == 0, colon < 0 { colon = j }
            case Ch.lbrace, Ch.semicolon, Ch.rbrace:
                if parens == 0 { end = c; break scan }
            default:
                break
            }
            j += 1
        }

        if end == 0 { endlessReads += min(j, limit) - i }
        let endsStatement = end == Ch.semicolon || end == Ch.rbrace
        guard colon >= 0 else { return endsStatement }
        let after = at(colon + 1)
        if Self.isBlank(after) || Self.isDigit(after) || [Ch.hash, Ch.dollar, Ch.lparen, Ch.quote, Ch.apostrophe, Ch.at].contains(after) {
            return true
        }
        return end != Ch.lbrace                                       // no end in sight: a long value, `url(data:…)`
    }
}
