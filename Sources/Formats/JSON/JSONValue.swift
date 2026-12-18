import AppKit

/// A parsed JSON document that remembers the order its keys were written in
/// and the exact text of its numbers.
///
/// `JSONSerialization` hands back an unordered dictionary and `NSNumber`s.
/// That is fine for JSONL, whose records get sorted on purpose so two previews
/// can be diffed by eye, but reordering the keys of a `package.json` is the
/// kind of help nobody asked for — and round-tripping through `NSNumber` turns
/// `1.0` into `1` and `1e3` into `1000`.
enum JSONValue {
    case object([(key: String, value: JSONValue)])
    case array([JSONValue])
    case string(String)     // raw source text, quotes included
    case number(String)     // raw source text
    case bool(Bool)
    case null

    /// Whether the document has more than `limit` values, counting itself:
    /// whether a JSONWriter with that `maxNodes` would cut it short.
    func hasMoreNodes(than limit: Int) -> Bool {
        var budget = limit
        return !fits(&budget)
    }

    private func fits(_ budget: inout Int) -> Bool {
        budget -= 1
        guard budget >= 0 else { return false }
        switch self {
        case .object(let members): return members.allSatisfy { $0.value.fits(&budget) }
        case .array(let elements): return elements.allSatisfy { $0.fits(&budget) }
        default: return true
        }
    }
}

struct JSONParser {

    enum Failure: Error {
        case syntax(index: Int, message: String)

        /// A UTF-8 offset into the text; `position(of:in:)` turns it into a
        /// line and column.
        var index: Int {
            switch self { case .syntax(let i, _): return i }
        }
        var message: String {
            switch self { case .syntax(_, let m): return m }
        }
    }

    // UTF-8 bytes, not Characters: every byte JSON gives meaning to is ASCII,
    // and grapheme breaking a megabyte document took most of a preview.
    private let c: [UInt8]
    private let text: String
    private var i = 0
    private let maxDepth: Int
    private let lenient: Bool

    private init(_ text: String, maxDepth: Int, lenient: Bool) {
        self.c = Array(text.utf8)
        self.text = text
        self.maxDepth = maxDepth
        self.lenient = lenient
    }

    /// Fragments are allowed at the top level, so a JSONL line holding a bare
    /// `123` or `"str"` parses.
    ///
    /// `lenient` accepts JSONC, the dialect of `tsconfig.json` and VS Code's
    /// settings: `//` and `/* */` comments, and a trailing comma before `}`
    /// or `]`. Nothing else is relaxed — JSON5's unquoted keys and single
    /// quotes still fail.
    static func parse(_ text: String, maxDepth: Int = 128, lenient: Bool = false) throws -> JSONValue {
        var p = JSONParser(text, maxDepth: maxDepth, lenient: lenient)
        p.skipWhitespace()
        let value = try p.parseValue(depth: 0)
        p.skipWhitespace()
        guard p.i == p.c.count else {
            throw Failure.syntax(index: p.i, message: "unexpected trailing content")
        }
        return value
    }

    /// 1-based line and column for a failure's index, for error messages.
    static func position(of index: Int, in text: String) -> (line: Int, column: Int) {
        let utf8 = text.utf8
        let end = utf8.index(utf8.startIndex, offsetBy: min(max(index, 0), utf8.count))
        var line = 1, column = 1
        for ch in text[..<end] {
            if ch.isNewline { line += 1; column = 1 } else { column += 1 }
        }
        return (line, column)
    }

    // MARK: - scanning

    private static let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\"), slash = UInt8(ascii: "/")
    private static let star = UInt8(ascii: "*"), comma = UInt8(ascii: ","), colon = UInt8(ascii: ":")
    private static let openBrace = UInt8(ascii: "{"), closeBrace = UInt8(ascii: "}")
    private static let openBracket = UInt8(ascii: "["), closeBracket = UInt8(ascii: "]")

    private func at(_ k: Int, _ byte: UInt8) -> Bool { k < c.count && c[k] == byte }

    /// The length of the line end at `k`, or 0: the bytes of what
    /// `Character.isNewline` accepts, U+000A to U+000D, U+0085, U+2028 and
    /// U+2029. Each of those is a grapheme of its own, so no combining mark
    /// can hide one.
    private func newline(at k: Int) -> Int {
        guard k < c.count else { return 0 }
        let b = c[k]
        if b >= 0x0A && b <= 0x0D { return 1 }
        if b == 0xC2, at(k + 1, 0x85) { return 2 }
        if b == 0xE2, at(k + 1, 0x80), k + 2 < c.count, c[k + 2] == 0xA8 || c[k + 2] == 0xA9 { return 3 }
        return 0
    }

    /// Comments count as whitespace in lenient mode. An unterminated `/*`
    /// runs to the end, where the caller then reports what is missing.
    private mutating func skipWhitespace() {
        while i < c.count {
            let b = c[i]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { i += 1; continue }
            guard lenient, b == Self.slash, i + 1 < c.count else { return }
            if c[i + 1] == Self.slash {
                while i < c.count, newline(at: i) == 0 { i += 1 }
            } else if c[i + 1] == Self.star {
                i += 2
                while i < c.count, !(c[i] == Self.star && at(i + 1, Self.slash)) { i += 1 }
                i = min(i + 2, c.count)
            } else {
                return
            }
        }
    }

    private mutating func parseValue(depth: Int) throws -> JSONValue {
        guard depth <= maxDepth else {
            throw Failure.syntax(index: i, message: "nested more than \(maxDepth) deep")
        }
        guard i < c.count else { throw Failure.syntax(index: i, message: "unexpected end of input") }

        switch c[i] {
        case Self.openBrace: return try parseObject(depth: depth)
        case Self.openBracket: return try parseArray(depth: depth)
        case Self.quote: return .string(try parseString())
        case UInt8(ascii: "t"): try expect("true"); return .bool(true)
        case UInt8(ascii: "f"): try expect("false"); return .bool(false)
        case UInt8(ascii: "n"): try expect("null"); return .null
        default: return .number(try parseNumber())
        }
    }

    private mutating func parseObject(depth: Int) throws -> JSONValue {
        i += 1                                          // {
        var members: [(key: String, value: JSONValue)] = []
        skipWhitespace()
        if at(i, Self.closeBrace) { i += 1; return .object(members) }

        while true {
            skipWhitespace()
            guard at(i, Self.quote) else {
                throw Failure.syntax(index: i, message: "expected a quoted key")
            }
            let key = try parseString()
            skipWhitespace()
            guard at(i, Self.colon) else {
                throw Failure.syntax(index: i, message: "expected ':' after key")
            }
            i += 1
            skipWhitespace()
            members.append((key, try parseValue(depth: depth + 1)))
            skipWhitespace()

            guard i < c.count else { throw Failure.syntax(index: i, message: "unclosed object") }
            if c[i] == Self.comma {
                i += 1
                skipWhitespace()
                if lenient, at(i, Self.closeBrace) { i += 1; return .object(members) }
                continue
            }
            if c[i] == Self.closeBrace { i += 1; return .object(members) }
            throw Failure.syntax(index: i, message: "expected ',' or '}'")
        }
    }

    private mutating func parseArray(depth: Int) throws -> JSONValue {
        i += 1                                          // [
        var elements: [JSONValue] = []
        skipWhitespace()
        if at(i, Self.closeBracket) { i += 1; return .array(elements) }

        while true {
            skipWhitespace()
            elements.append(try parseValue(depth: depth + 1))
            skipWhitespace()

            guard i < c.count else { throw Failure.syntax(index: i, message: "unclosed array") }
            if c[i] == Self.comma {
                i += 1
                skipWhitespace()
                if lenient, at(i, Self.closeBracket) { i += 1; return .array(elements) }
                continue
            }
            if c[i] == Self.closeBracket { i += 1; return .array(elements) }
            throw Failure.syntax(index: i, message: "expected ',' or ']'")
        }
    }

    private static let escapes = Set("\"\\/bfnrtu".utf8)

    private static func isHexDigit(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b | 0x20 >= 0x61 && b | 0x20 <= 0x66)
    }

    /// Returns the raw source text including its quotes, so the preview shows
    /// the escapes the file actually contains rather than our re-encoding.
    private mutating func parseString() throws -> String {
        let start = i
        i += 1                                          // opening quote
        while i < c.count {
            let b = c[i]
            if b == Self.backslash {
                guard i + 1 < c.count else { break }
                guard Self.escapes.contains(c[i + 1]) else {
                    throw Failure.syntax(index: i, message: "invalid escape '\\\(character(at: i + 1))'")
                }
                if c[i + 1] == UInt8(ascii: "u") {
                    guard i + 5 < c.count, c[(i + 2)...(i + 5)].allSatisfy(Self.isHexDigit) else {
                        throw Failure.syntax(index: i, message: "invalid \\u escape")
                    }
                    i += 6
                } else {
                    i += 2
                }
                continue
            }
            if b == Self.quote {
                i += 1
                return String(decoding: c[start..<i], as: UTF8.self)
            }
            if newline(at: i) > 0 { throw Failure.syntax(index: i, message: "unterminated string") }
            i += 1
        }
        throw Failure.syntax(index: start, message: "unterminated string")
    }

    /// The whole character that starts at byte `k`, for a message.
    private func character(at k: Int) -> Character {
        let utf8 = text.utf8
        return text[utf8.index(utf8.startIndex, offsetBy: k)...].first ?? "?"
    }

    /// The JSON grammar and nothing looser: `01`, `.5`, `1.` and `+1` are
    /// what other parsers reject, so the preview must not call them valid.
    private mutating func parseNumber() throws -> String {
        let start = i
        func isDigit(_ k: Int) -> Bool { k < c.count && c[k] >= 0x30 && c[k] <= 0x39 }
        func skipDigits() { while isDigit(i) { i += 1 } }

        if at(i, UInt8(ascii: "-")) { i += 1 }
        guard isDigit(i) else { throw Failure.syntax(index: start, message: "not a JSON value") }
        if c[i] == UInt8(ascii: "0") { i += 1 } else { skipDigits() }
        if isDigit(i) { throw Failure.syntax(index: start, message: "a number cannot start with 0") }
        if at(i, UInt8(ascii: ".")) {
            i += 1
            guard isDigit(i) else { throw Failure.syntax(index: i, message: "expected a digit after .") }
            skipDigits()
        }
        if at(i, UInt8(ascii: "e")) || at(i, UInt8(ascii: "E")) {
            i += 1
            if at(i, UInt8(ascii: "+")) || at(i, UInt8(ascii: "-")) { i += 1 }
            guard isDigit(i) else { throw Failure.syntax(index: i, message: "expected a digit in the exponent") }
            skipDigits()
        }
        return String(decoding: c[start..<i], as: UTF8.self)
    }

    private mutating func expect(_ word: StaticString) throws {
        let bytes = UnsafeBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount)
        let end = i + bytes.count
        guard end <= c.count, c[i..<end].elementsEqual(bytes) else {
            throw Failure.syntax(index: i, message: "not a JSON value")
        }
        i = end
    }
}

/// Pretty-prints a parsed document. Shared by the JSON and JSONL previewers,
/// which differ only in `sortKeys`.
struct JSONWriter {

    let sortKeys: Bool
    let maxNodes: Int
    private(set) var truncated = false
    private var nodes = 0
    /// Line ends still to write before stopping, for a first screen. Nil
    /// writes everything.
    var lineBudget: Int?
    /// The line budget ran out: the text stops after a line end, wherever
    /// that is in the document.
    var stopped: Bool { lineBudget.map { $0 <= 0 } ?? false }

    init(sortKeys: Bool, maxNodes: Int = 50_000) {
        self.sortKeys = sortKeys
        self.maxNodes = maxNodes
    }

    private mutating func endLine(_ s: String, into out: NSMutableAttributedString) {
        out.t(s, PreviewStyle.punct)
        if let budget = lineBudget { lineBudget = budget - 1 }
    }

    mutating func write(_ value: JSONValue, into out: NSMutableAttributedString, depth: Int = 0) {
        guard !truncated, !stopped else { return }
        nodes += 1
        if nodes > maxNodes { truncated = true; out.t("\u{2026}", PreviewStyle.dim); return }

        let pad = String(repeating: "  ", count: depth + 1)
        let close = String(repeating: "  ", count: depth)

        switch value {
        case .object(let members):
            guard !members.isEmpty else { out.t("{}", PreviewStyle.punct); return }
            endLine("{\n", into: out)
            let ordered = sortKeys ? members.sorted { $0.key < $1.key } : members
            for (n, member) in ordered.enumerated() {
                if stopped { return }
                out.t(pad, PreviewStyle.punct)
                out.t(member.key, PreviewStyle.key)
                out.t(": ", PreviewStyle.punct)
                write(member.value, into: out, depth: depth + 1)
                if stopped { return }
                endLine(n == ordered.count - 1 ? "\n" : ",\n", into: out)
                if truncated { break }
            }
            if stopped { return }
            out.t(close + "}", PreviewStyle.punct)

        case .array(let elements):
            guard !elements.isEmpty else { out.t("[]", PreviewStyle.punct); return }
            endLine("[\n", into: out)
            for (n, element) in elements.enumerated() {
                if stopped { return }
                out.t(pad, PreviewStyle.punct)
                write(element, into: out, depth: depth + 1)
                if stopped { return }
                endLine(n == elements.count - 1 ? "\n" : ",\n", into: out)
                if truncated { break }
            }
            if stopped { return }
            out.t(close + "]", PreviewStyle.punct)

        case .string(let raw):  out.t(raw, PreviewStyle.string)
        case .number(let raw):  out.t(raw, PreviewStyle.number)
        case .bool(let flag):   out.t(flag ? "true" : "false", PreviewStyle.literal)
        case .null:             out.t("null", PreviewStyle.literal)
        }
    }
}
