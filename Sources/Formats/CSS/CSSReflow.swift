import Foundation

/// Line breaks for minified CSS, as CodeReflow does for JavaScript: one line
/// of megabytes takes a text view seconds to lay out, and none of it is
/// readable anyway.
///
/// Only lines over `limit` are touched; the rest of the file stays as written.
/// A break goes after `{`, `;` and `}`, indented two spaces per level of
/// nesting, plus the indent the line already had. Strings, comments (also a
/// `/* */` that began on an earlier line, and `//` where the dialect has it),
/// `url(…)`, `#{…}`, `@{…}` and anything in parentheses are copied as they are,
/// so nothing inside them moves. Nothing is guessed, so unlike JavaScript there
/// is no place where reflowing has to give up.
enum CSSReflow {

    /// Deeper blocks are not indented further, as in CodeReflow.
    private static let maxIndentDepth = 40
    private static let lookahead = CSSScanner.lookahead

    /// True when some line is over `limit` units. Counts UTF-8 bytes, which
    /// is never fewer, so it is a cheap first test.
    static func hasLongLine(_ text: String, limit: Int) -> Bool {
        var current = 0
        for byte in text.utf8 {
            if byte == 0x0A { current = 0 } else {
                current += 1
                if current > limit { return true }
            }
        }
        return false
    }

    /// `changed` is false when no line was long enough to be touched.
    /// `lineComments`: `//` starts a comment (everything but plain CSS).
    static func reflow(_ text: String, limit: Int, maxLines: Int,
                       lineComments: Bool) -> (text: String, changed: Bool, stoppedEarly: Bool) {
        var result: [String] = []
        var count = 0
        var changed = false
        var inBlock = false                 // a `/* */` from an earlier line is still open
        let lines = text.components(separatedBy: "\n")
        for (n, line) in lines.enumerated() {
            if count >= maxLines {
                let rest = lines[n...].contains { $0.contains { !$0.isWhitespace } }
                return (result.joined(separator: "\n"), changed, rest)
            }
            let units = Array(line.utf16)
            let startsInBlock = inBlock
            inBlock = endsInBlockComment(units, startsInBlock: startsInBlock, lineComments: lineComments)
            guard units.count > limit else {
                result.append(line)
                count += 1
                continue
            }
            changed = true
            let pieces = split(units, startsInBlock: startsInBlock, lineComments: lineComments,
                               maxLines: maxLines - count)
            result.append(contentsOf: pieces.lines)
            count += pieces.lines.count
            if pieces.stoppedEarly { return (result.joined(separator: "\n"), changed, true) }
        }
        return (result.joined(separator: "\n"), changed, false)
    }

    /// True when a `/* */` is still open at the end of the line. Strings and
    /// `//` comments are skipped the way `split` skips them, so not inside
    /// an open `url(`.
    private static func endsInBlockComment(_ c: [UInt16], startsInBlock: Bool, lineComments: Bool) -> Bool {
        var i = 0
        var parens = 0
        var urlDepth = 0
        func closeOfComment(from j: Int) -> Int? {
            var k = j
            while k + 1 < c.count { if c[k] == Ch.star && c[k + 1] == Ch.slash { return k + 2 }; k += 1 }
            return nil
        }
        if startsInBlock {
            guard let end = closeOfComment(from: 0) else { return true }
            i = end
        }
        while i < c.count {
            let unit = c[i]
            if unit == Ch.quote || unit == Ch.apostrophe {
                var j = i + 1
                while j < c.count, c[j] != unit { j += c[j] == Ch.backslash ? 2 : 1 }
                i = j + 1
            } else if unit == Ch.slash, i + 1 < c.count, c[i + 1] == Ch.star {
                guard let end = closeOfComment(from: i + 2) else { return true }
                i = end
            } else if lineComments, urlDepth == 0, startsLineComment(c, i) {
                return false
            } else {
                if unit == Ch.lparen {
                    parens += 1
                    if opensURL(c, i) { urlDepth = parens }
                } else if unit == Ch.rparen {
                    if parens == urlDepth { urlDepth = 0 }
                    parens = max(0, parens - 1)
                }
                i += 1
            }
        }
        return false
    }

    /// The `(` at `i` follows `url`, in any case.
    private static func opensURL(_ c: [UInt16], _ i: Int) -> Bool {
        i >= 3 && c[i - 3...i - 1].map { $0 | 0x20 } == [0x75, 0x72, 0x6C]
    }

    /// `//`, but not after a `:` (`http://`), as in CSSScanner.scanComment.
    private static func startsLineComment(_ c: [UInt16], _ i: Int) -> Bool {
        c[i] == Ch.slash && i + 1 < c.count && c[i + 1] == Ch.slash && (i == 0 || c[i - 1] != Ch.colon)
    }

    /// One long line as several. Stops after `maxLines` lines and says
    /// whether anything was left behind. A line that begins inside a block
    /// comment is copied up to its end, as it is.
    private static func split(_ c: [UInt16], startsInBlock: Bool, lineComments: Bool,
                              maxLines: Int) -> (lines: [String], stoppedEarly: Bool) {
        var lines: [String] = []
        var current: [UInt16] = []
        var depth = 0
        var parens = 0
        var urlDepth = 0                    // `parens` just inside an open `url(`, where `//` is no comment
        var hasContent = false              // false while a line holds nothing but its indent
        var i = 0

        // The line's own indent is kept, under the nesting that is added.
        var base: [UInt16] = []
        if !startsInBlock {
            while base.count < maxIndentDepth, base.count < c.count, c[base.count] == Ch.space || c[base.count] == Ch.tab {
                base.append(c[base.count])
            }
        }

        func put(_ unit: UInt16) {
            if !hasContent { current = base + Array(repeating: Ch.space, count: min(depth, maxIndentDepth) * 2) }
            current.append(unit)
            hasContent = true
        }
        func copy(_ from: Int, _ to: Int) { for k in from..<to { put(c[k]) } }
        func endLine() {
            if hasContent { lines.append(String(decoding: current, as: UTF16.self)) }
            current.removeAll(keepingCapacity: true)
            hasContent = false
        }

        if startsInBlock {
            var j = 0
            while j + 1 < c.count, !(c[j] == Ch.star && c[j + 1] == Ch.slash) { j += 1 }
            let end = min(j + 2, c.count)
            copy(0, end)
            i = end
        }

        while i < c.count {
            if lines.count >= maxLines {
                return (lines, c[i...].contains { !CSSScanner.isBlank($0) })
            }
            let unit = c[i]
            switch unit {
            case Ch.quote, Ch.apostrophe:
                var j = i + 1
                while j < c.count, c[j] != unit { j += c[j] == Ch.backslash ? 2 : 1 }
                let end = min(j + 1, c.count)
                copy(i, end)
                i = end
            case Ch.slash where i + 1 < c.count && c[i + 1] == Ch.star:
                var j = i + 2
                while j + 1 < c.count, !(c[j] == Ch.star && c[j + 1] == Ch.slash) { j += 1 }
                let end = min(j + 2, c.count)
                copy(i, end)
                i = end
            case Ch.slash where lineComments && urlDepth == 0 && startsLineComment(c, i):
                copy(i, c.count)
                i = c.count
            case Ch.hash where i + 1 < c.count && c[i + 1] == Ch.lbrace,
                 Ch.at where i + 1 < c.count && c[i + 1] == Ch.lbrace:
                var nesting = 0
                var j = i + 1
                let limit = min(c.count, i + lookahead)
                var end = i + 1
                while j < limit {
                    if c[j] == Ch.lbrace { nesting += 1 } else if c[j] == Ch.rbrace {
                        nesting -= 1
                        if nesting == 0 { end = j + 1; break }
                    }
                    j += 1
                }
                copy(i, end)
                i = end
            case Ch.lparen:
                parens += 1
                if opensURL(c, i) { urlDepth = parens }
                put(unit)
                i += 1
            case Ch.rparen:
                if parens == urlDepth { urlDepth = 0 }
                parens = max(0, parens - 1)
                put(unit)
                i += 1
            case Ch.lbrace where parens == 0:
                put(unit)
                endLine()
                depth += 1
                i += 1
            case Ch.semicolon where parens == 0:
                put(unit)
                endLine()
                i += 1
            case Ch.rbrace where parens == 0:
                endLine()
                depth = max(depth - 1, 0)
                put(unit)
                endLine()
                i += 1
            case Ch.space, Ch.tab, Ch.cr:
                if hasContent { put(unit) }                              // none at a line start
                i += 1
            default:
                put(unit)
                i += 1
            }
        }
        endLine()
        return (lines, false)
    }
}
