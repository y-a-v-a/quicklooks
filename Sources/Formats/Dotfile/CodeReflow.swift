import Foundation

/// Line breaks for minified C-like code, the way XMLHighlighter.reflow does
/// it for XML: one line of megabytes takes a text view seconds to lay out,
/// and none of it is readable anyway.
///
/// Breaks after `;` (not inside a `for (…)` header), after `{` and around
/// `}`, indented by brace depth. Strings, template literals, comments and
/// regex literals are copied untouched, so nothing inside them moves. Stops
/// one line past `maxLines` and says whether any code was left behind.
///
/// JSX is not read. A minifier compiles it away before it joins lines, so
/// minified JavaScript has none; `.jsx` files are never reflowed.
enum CodeReflow {

    /// True when some line is longer than `limit` characters. A line ends
    /// where reflow takes it to end.
    static func isMinified(_ text: String, limit: Int = 5000) -> Bool {
        var current = 0
        for s in text.unicodeScalars {
            if isLineBreak(s) { current = 0 } else { current += 1; if current > limit { return true } }
        }
        return false
    }

    /// Deeper braces are not indented further: thousands of nested blocks
    /// would otherwise turn a few kilobytes into megabytes of spaces, and
    /// push the code itself past where a long line is cut.
    private static let maxIndentDepth = 40

    static func reflow(_ text: String, maxLines: Int) -> (text: String, stoppedEarly: Bool) {
        var lexer = Lexer(Array(text.unicodeScalars))
        let c = lexer.c
        // An array, not a String.UnicodeScalarView: appending a slice to
        // that copies all of it, which made long lines quadratic.
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(c.count + c.count / 8)
        var lines = 1, depth = 0, i = 0
        var state = Lexer.State(lineBreak: true)
        // The parens open when each brace opened: `;` breaks only when none
        // are open at its own level, so a function body inside a call's
        // arguments, as in `(function(){…})()`, still breaks after `;`.
        var levels: [Int] = []
        var atLineStart = true
        var indent = 0                  // the spaces on the line while it is still empty

        /// Starts a new line, or re-indents the current one if it is still
        /// empty, as when two `}` follow each other.
        func newline() {
            if atLineStart {
                if indent == min(depth, maxIndentDepth) * 2 { return }
                out.removeLast(indent)
            } else {
                out.append("\n")
                lines += 1
            }
            indent = min(depth, maxIndentDepth) * 2
            out.append(contentsOf: repeatElement(" ", count: indent))
            atLineStart = true
        }
        func emit(_ from: Int, _ to: Int) {
            out.append(contentsOf: c[from..<to])
            atLineStart = false
        }
        func next(after j: Int) -> Unicode.Scalar? {
            var k = j
            while k < c.count, c[k] == " " || c[k] == "\t" { k += 1 }
            return k < c.count ? c[k] : nil
        }

        while i < c.count, lines <= maxLines {
            let ch = c[i]
            let end = lexer.token(at: i, &state)
            switch ch {
            case _ where isLineBreak(ch):
                newline()
            case _ where isBlank(ch):
                if !atLineStart { emit(i, end) }
            case "{" where next(after: end) == "}":         // `{}` stays together
                var close = end
                while c[close] != "}" { close += 1 }
                emit(i, end)
                i = lexer.token(at: close, &state)
                emit(close, i)
                continue
            case "{":
                emit(i, end)
                depth += 1
                levels.append(state.parens.count)
                newline()
            case "}":
                depth = max(depth - 1, 0)
                let base = levels.popLast() ?? 0
                if state.parens.count > base { state.parens.removeLast(state.parens.count - base) }
                newline()
                emit(i, end)
                if let n = next(after: end), !"),;.]".unicodeScalars.contains(n) { newline() }
            case ";":
                emit(i, end)
                if state.parens.count <= levels.last ?? 0, next(after: end) != "}" { newline() }
            default:
                emit(i, end)
            }
            i = end
        }
        let stoppedEarly = c[i...].contains { !$0.properties.isWhitespace }
        var result = ""
        result.unicodeScalars.append(contentsOf: out)
        return (result, stoppedEarly)
    }

    // MARK: tokens

    /// Words after which a `/` starts a regex rather than a division: an
    /// expression follows them, and none of them can name a variable,
    /// except `yield` and `await` in old scripts.
    private static let regexAfterWords: Set<String> = ["return", "typeof", "instanceof", "in", "case", "default",
                                                       "do", "else", "new", "delete", "void", "throw", "extends",
                                                       "yield", "await"]

    /// Words whose `(…)` is followed by a statement, so a `/` after it
    /// starts a regex too.
    private static let headerWords: Set<String> = ["if", "while", "for", "with"]

    private static func isLineBreak(_ s: Unicode.Scalar) -> Bool {
        s == "\n" || s == "\r" || s == "\u{2028}" || s == "\u{2029}"
    }

    private static func isBlank(_ s: Unicode.Scalar) -> Bool {
        s.isASCII ? s == " " || s == "\t" || s == "\u{0B}" || s == "\u{0C}" : s.properties.isWhitespace || s == "\u{FEFF}"
    }

    private static func isWordStart(_ s: Unicode.Scalar) -> Bool {
        s.isASCII ? s.properties.isAlphabetic || s == "_" || s == "$" || s == "\\" || s == "#"
                  : s.properties.isIDStart
    }

    private static func isWordPart(_ s: Unicode.Scalar) -> Bool {
        s.isASCII ? s.properties.isAlphabetic || s.properties.numericType != nil || s == "_" || s == "$"
                  : s.properties.isIDContinue || s == "\u{200C}" || s == "\u{200D}"
    }

    /// Splits JavaScript into tokens the way its own tokenizer does, as far
    /// as reflowing needs: whether a `/` starts a regex or is a division
    /// follows from the token before it, with blanks and comments skipped.
    /// A literal is one token, so nothing inside it is ever looked at again.
    private struct Lexer {

        enum Brace { case block, object, functionExpression }

        struct State {
            var lineBreak = false       // since the last token; the start of the file counts as one
            var regex = true            // a `/` here starts a regex literal
            var word = ""               // the last token, when a word that is not a property name
            var afterDot = false
            var parens: [Bool] = []     // the open parens; true for an `if`, `while`, `for` or `with` header
            var block = true            // a `{` here opens a block, not an object literal
            var statement = true        // a statement starts here, so a `function` here is a declaration
            var braces: [Brace] = []    // the open braces
            var ternaries = [0]         // the `?` still waiting for their `:`, for each open brace
            // A function expression is `function`, maybe `*` and a name, its
            // parameters and its body, one right after the other: anything
            // else in between and it was not one, as with a key named `function`.
            var functionHead = false    // the last tokens were that `function`, `*` or name
            var functionParens: [Int] = []  // the parens open outside each such function's parameters
            var functionBody = false    // the last token closed such parameters
            var asyncExpression = false // the last token was an `async` where an expression starts
            var wholeStatement = false  // the last token was `break`, `continue` or `debugger`: a line break ends it
        }

        let c: [Unicode.Scalar]
        // A `/` that finds no end costs a scan of the rest of its line. The
        // budget keeps a file full of those linear instead of quadratic.
        private var regexBudget: Int

        init(_ c: [Unicode.Scalar]) {
            self.c = c
            regexBudget = max(c.count * 2, 10_000)
        }

        private func at(_ j: Int) -> Unicode.Scalar? { j < c.count ? c[j] : nil }

        /// The end of the token at `i`, with `s` moved past it. Blanks and
        /// comments are tokens too, but only note a line break.
        mutating func token(at i: Int, _ s: inout State, nesting: Int = 0) -> Int {
            let ch = c[i]
            if isLineBreak(ch) { s.lineBreak = true; return i + 1 }
            if isBlank(ch) { return i + 1 }
            if ch == "/" && at(i + 1) == "/"
                || ch == "#" && i == 0 && at(1) == "!"
                || ch == "<" && at(i + 1) == "!" && at(i + 2) == "-" && at(i + 3) == "-"
                || ch == "-" && s.lineBreak && at(i + 1) == "-" && at(i + 2) == ">" {
                var j = i
                while j < c.count, !isLineBreak(c[j]) { j += 1 }
                return j
            }
            if ch == "/", at(i + 1) == "*" {
                let end = endOfBlockComment(from: i)
                if c[i..<end].contains(where: isLineBreak) { s.lineBreak = true }
                return end
            }

            var end = i + 1, regex = true, word = "", afterDot = false, block = false, asyncExpression = false
            var wholeStatement = false, statement = false, functionHead = false, functionBody = false
            switch ch {
            case "\"", "'":
                end = endOfString(from: i)
                regex = false
            case "`":
                end = nesting < 32 ? endOfTemplate(from: i, nesting: nesting) : c.count
                regex = false
            case "/" where (s.regex || s.wholeStatement && s.lineBreak) && regexBudget > 0:
                let found = endOfRegex(from: i)
                if found.closed { end = found.end; regex = false } else { regexBudget -= found.end - i }
            case "(":
                if s.functionHead { s.functionParens.append(s.parens.count) }
                s.parens.append(headerWords.contains(s.word))
            case ")":
                regex = s.parens.popLast() ?? false
                (block, statement) = (regex, regex)
                while let open = s.functionParens.last, open >= s.parens.count {
                    functionBody = open == s.parens.count
                    s.functionParens.removeLast()
                }
            case "{":
                let brace = s.functionBody ? Brace.functionExpression : s.regex && !s.block ? .object : .block
                s.braces.append(brace)
                s.ternaries.append(0)
                (block, statement) = (true, brace != .object)
            case "}":
                // A slash after a block starts a regex; after an object or a
                // function expression it divides.
                regex = (s.braces.popLast() ?? .block) == .block
                if s.ternaries.count > 1 { s.ternaries.removeLast() }
                (block, statement) = (regex, regex)
            case ";":
                (block, statement) = (true, true)
            case "?" where at(i + 1) == "?":
                end = i + 2
            case "?" where at(i + 1) == "." && at(i + 2)?.properties.numericType == nil:
                break
            case "?":
                s.ternaries[s.ternaries.count - 1] += 1
            case ":":                                        // of a conditional, a property, or a label or `case`
                if s.ternaries[s.ternaries.count - 1] > 0 {
                    s.ternaries[s.ternaries.count - 1] -= 1
                } else if s.braces.last != .object {
                    (block, statement) = (true, true)
                }
            case "*" where s.functionHead:
                functionHead = true
            case "=" where at(i + 1) == ">":
                end = i + 2
                block = true
            case "]":
                regex = false
            case "+" where at(i + 1) == "+", "-" where at(i + 1) == "-":
                end = i + 2
                regex = s.regex || s.lineBreak              // only a postfix one ends an expression
            case "." where at(i + 1) == "." && at(i + 2) == ".":
                end = i + 3
            case "." where at(i + 1)?.properties.numericType != nil && at(i + 1)?.isASCII == true, "0"..."9":
                end = endOfNumber(from: i)
                regex = false
            case ".":
                afterDot = true
            default:
                if isWordStart(ch) {
                    end = endOfWord(from: i)
                    if s.afterDot {
                        regex = false
                    } else {
                        if end - i <= 10, "a"..."z" ~= ch { word = String(String.UnicodeScalarView(c[i..<end])) }
                        regex = regexAfterWords.contains(word) || word == "of" && s.parens.last == true && !s.regex
                        block = word == "else" || word == "do"
                        statement = block
                        wholeStatement = word == "break" || word == "continue" || word == "debugger"
                        // After `export default` it is a declaration all the same.
                        let expression = s.regex && !s.statement && s.word != "default"
                        asyncExpression = word == "async" && expression
                        functionHead = s.functionHead || word == "function" && (expression || s.asyncExpression)
                    }
                }
            }
            s.lineBreak = false
            s.regex = regex
            s.word = word
            s.afterDot = afterDot
            s.block = block
            s.statement = statement
            s.functionHead = functionHead
            s.functionBody = functionBody
            s.asyncExpression = asyncExpression
            s.wholeStatement = wholeStatement
            return end
        }

        // MARK: literals: each returns the index just past its end

        private func endOfString(from start: Int) -> Int {
            var j = start + 1
            while j < c.count, c[j] != "\n", c[j] != "\r" {
                if c[j] == "\\" { j += at(j + 1) == "\r" && at(j + 2) == "\n" ? 3 : 2; continue }
                if c[j] == c[start] { return j + 1 }
                j += 1
            }
            return min(j, c.count)
        }

        /// `` `…${ expr }…` ``: the expression is read as tokens, so a brace
        /// in a string, comment, regex or nested template inside it does not
        /// count. The nesting is bounded, so a crafted file cannot exhaust
        /// the stack: past the bound, the rest of the file is the template.
        private mutating func endOfTemplate(from start: Int, nesting: Int) -> Int {
            var j = start + 1
            while j < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "`" { return j + 1 }
                if c[j] == "$", at(j + 1) == "{" {
                    var s = State(block: false, statement: false), level = 1         // an expression, not a statement
                    j += 2
                    while j < c.count {
                        let ch = c[j]
                        j = token(at: j, &s, nesting: nesting + 1)
                        if ch == "{" { level += 1 } else if ch == "}" { level -= 1; if level == 0 { break } }
                    }
                    continue
                }
                j += 1
            }
            return c.count
        }

        private func endOfBlockComment(from start: Int) -> Int {
            var j = start + 2
            while j + 1 < c.count {
                if c[j] == "*", c[j + 1] == "/" { return j + 2 }
                j += 1
            }
            return c.count
        }

        /// `/…/flags`, with `/` allowed inside a `[…]` class. Not closed
        /// when the line ends first: then it was a division after all, and
        /// `end` says how far the scan went.
        private func endOfRegex(from start: Int) -> (end: Int, closed: Bool) {
            var j = start + 1, inClass = false
            while j < c.count, !isLineBreak(c[j]) {
                switch c[j] {
                case "\\" where at(j + 1).map(isLineBreak) == false: j += 1
                case "[": inClass = true
                case "]": inClass = false
                case "/" where !inClass:
                    j += 1
                    while j < c.count, isWordPart(c[j]) { j += 1 }
                    return (j, true)
                default: break
                }
                j += 1
            }
            return (j, false)
        }

        /// `1`, `1.5`, `.5`, `1e-3`, `0x1F`, `1_000n`: a division follows.
        private func endOfNumber(from start: Int) -> Int {
            let hex = c[start] == "0" && (at(start + 1) == "x" || at(start + 1) == "X")
            var j = start + 1
            while j < c.count {
                if isWordPart(c[j]) || c[j] == "." {
                    j += 1
                } else if c[j] == "+" || c[j] == "-", !hex, c[j - 1] == "e" || c[j - 1] == "E" {
                    j += 1
                } else {
                    break
                }
            }
            return j
        }

        /// A name, keyword or `#private` name, with `a` and `\u{61}`
        /// escapes in it.
        private func endOfWord(from start: Int) -> Int {
            var j = c[start] == "#" ? start + 1 : start
            while j < c.count {
                if c[j] == "\\" {
                    j += 2
                    if at(j - 1) == "u", at(j) == "{" {
                        j += 1
                        while let d = at(j), d.properties.isASCIIHexDigit { j += 1 }
                        if at(j) == "}" { j += 1 }
                    }
                } else if isWordPart(c[j]) {
                    j += 1
                } else {
                    break
                }
            }
            return min(max(j, start + 1), c.count)
        }
    }
}
