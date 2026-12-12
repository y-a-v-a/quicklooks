import Foundation

/// Sass and Stylus: the indentation says what a line is. A line with deeper
/// lines under it is a selector, any other is a declaration. That needs no
/// list of property names, and Stylus' optional colons and semicolons make
/// no difference. Braces mean nothing here, so there is no depth to lose.
extension CSSScanner {

    mutating func runIndented() {
        while i < u.count {
            var j = i
            while at(j) == Ch.space || at(j) == Ch.tab { j += 1 }
            if j >= u.count { return }
            if u[j] == Ch.newline || u[j] == Ch.cr {
                i = j + 1
                continue
            }
            let indent = j - i
            i = j
            let start = i
            if let end = scanComment() {
                i = end
                continue
            }

            let c = u[i]
            let end = lineEnd(i)
            if c == Ch.at || ((c == Ch.equals || c == Ch.plus) && Self.isWordStart(at(i + 1))) {
                let nameEnd = max(endOfWord(i + 1), i + 1)            // `@media`, `=mixin`, `+include`
                paint(i, nameEnd, .literal)
                i = nameEnd
                scanStatement(.value)
            } else if c == Ch.ampersand || endsWithComma(end) || nextLineIsDeeper(indent) {
                scanStatement(.selector)
            } else {
                declaration()
            }
            if i < u.count, u[i] == Ch.newline { i += 1 }
            if i == start { i += 1 }
        }
    }

    /// A selector list continued on the next line.
    private func endsWithComma(_ lineEnd: Int) -> Bool {
        var j = lineEnd - 1
        while j >= 0, u[j] == Ch.space || u[j] == Ch.tab || u[j] == Ch.cr { j -= 1 }
        return at(j) == Ch.comma
    }

    private mutating func nextLineIsDeeper(_ indent: Int) -> Bool {
        var j = lineEnd(i)
        while j < u.count {
            j += 1
            var k = j
            while at(k) == Ch.space || at(k) == Ch.tab { k += 1 }
            if k >= u.count { return false }
            if u[k] == Ch.newline || u[k] == Ch.cr {
                j = k
                continue
            }
            return k - j > indent
        }
        return false
    }
}
