import AppKit

/// Log files, newest lines included.
///
/// A log grows at the end, so a file larger than `maxBytes` is read from the
/// tail: one seek, whatever its size. Lines are then numbered from the start
/// of what is shown, and the header says how much came before.
///
/// Colours levels, timestamps, exception names and stack frames. Binary
/// content under a `.log` name, like a database's write-ahead log, gets
/// metadata only.
enum LogRenderer {

    static func render(url: URL, maxBytes: Int = 1 << 20, maxLines: Int = 5000) throws -> NSAttributedString {
        let size = fileSize(url) ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let start = max(size - maxBytes, 0)
        var data = try handle.read(at: UInt64(start), upTo: maxBytes)

        if data.prefix(8192).filter({ $0 == 0 }).count > 16 {
            let out = reportHeader(url, size: size, ["binary content"])
            out.t("Not a text log, not shown.\n", PreviewStyle.dim)
            return out
        }

        var skippedBytes = start
        if start > 0, let newline = data.firstIndex(of: 0x0A) {
            skippedBytes += newline + 1 - data.startIndex
            data = data[(newline + 1)...]
        }
        let text = String(decoding: data, as: UTF8.self)
        var lines = TextSource.lines(of: TextSource.contains(0x0D, in: text) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text)
        if lines.last == "" { lines.removeLast() }
        var droppedLines = 0
        if lines.count > maxLines {
            droppedLines = lines.count - maxLines
            lines = Array(lines.suffix(maxLines))
        }
        let tailed = skippedBytes > 0 || droppedLines > 0

        var facts: [String] = []
        facts.append(tailed ? "last \(lines.count.formatted()) lines" : "\(lines.count.formatted()) line\(lines.count == 1 ? "" : "s")")
        var counts: [Level: Int] = [:]
        let body = NSMutableAttributedString()
        let gutter = String(max(lines.count, 1)).count
        var cutLines = false
        // The first screen colours its own lines, and only reads the level
        // of the others, which the header counts.
        let shown = FirstScreen.lines(of: lines.count)
        for (n, line) in lines.enumerated() {
            guard n < shown else {
                if let level = classify(line).level?.level { counts[level, default: 0] += 1 }
                if line.utf16.count > TextSource.maxLineLength { cutLines = true }
                continue
            }
            TextSource.writeGutter(n + 1, width: gutter, into: body)
            let lineStart = body.length
            if let level = write(line, into: body) { counts[level, default: 0] += 1 }
            if TextSource.cutLine(in: body, from: lineStart) { cutLines = true }
            body.t("\n", PreviewStyle.punct)
        }
        if let e = counts[.error] { facts.append("\(e.formatted()) error\(e == 1 ? "" : "s")") }
        if let w = counts[.warning] { facts.append("\(w.formatted()) warning\(w == 1 ? "" : "s")") }
        if cutLines { facts.append("long lines cut") }

        let out = reportHeader(url, size: size, facts)
        if tailed {
            out.t("\u{2026} earlier lines not shown (\(formatBytes(skippedBytes)) before these)\n\n", PreviewStyle.dim)
        }
        out.append(body)
        return out
    }

    private enum Level { case error, warning, info, debug }

    private static let levelWords: [String: Level] = [
        "FATAL": .error, "CRITICAL": .error, "CRIT": .error, "SEVERE": .error, "ERROR": .error,
        "ERR": .error, "EMERG": .error, "ALERT": .error, "PANIC": .error,
        "WARNING": .warning, "WARN": .warning,
        "INFO": .info, "NOTICE": .info,
        "DEBUG": .debug, "TRACE": .debug, "FINE": .debug, "FINER": .debug, "FINEST": .debug, "VERBOSE": .debug
    ]
    /// Every level word in one pattern, so a line is searched once. Two words
    /// cannot both match at one place, each needing a word boundary after
    /// it, so the first match is the first word of any level.
    private static let levels = try! NSRegularExpression(
        pattern: #"\b("# + levelWords.keys.sorted().joined(separator: "|") + #")\b"#)

    private static let timestamp = try! NSRegularExpression(pattern:
        #"^\s*\[?(\d{4}[-/]\d{2}[-/]\d{2}[T ]\d{2}:\d{2}(:\d{2}([.,]\d+)?)?(Z|[+-]\d{2}:?\d{2}| ?[A-Z]{3,4})?|"#
        + #"[A-Z][a-z]{2} +\d{1,2} \d{2}:\d{2}:\d{2}|\d{2}:\d{2}:\d{2}([.,]\d+)?|"#
        + #"\d{2}/[A-Z][a-z]{2}/\d{4}:\d{2}:\d{2}:\d{2} [+-]\d{4})\]?"#)
    /// The Java Service Wrapper, which Hybris runs under, prefixes every line
    /// with its own `INFO   | jvm 1    | main    | 2026/09/22 15:49:53.318 | `,
    /// always INFO whatever the application logged after it.
    private static let wrapper = try! NSRegularExpression(pattern: #"^[A-Z]+\s*\| jvm \d+\s*\|[^|]*\|[^|]*\| ?"#)
    private static let exception = try! NSRegularExpression(pattern:
        #"\b([a-z_$][\w$]*\.)*[A-Z][\w$]*(Exception|Error|Throwable)\b"#)
    private static let frame = try! NSRegularExpression(pattern: #"^\s+(at |\.\.\. \d+ more)"#)
    private static let quoted = try! NSRegularExpression(pattern: #""[^"\n]{0,400}""#)

    /// How a line starts and the level it names, if any: all the header
    /// needs to know about it.
    private struct Shape {
        /// The visible part of the line.
        var whole: NSRange
        /// The Java Service Wrapper prefix, if there is one.
        var wrapper: NSRange?
        /// The line after that prefix.
        var rest: NSRange
        /// A stack frame, which names no level.
        var isFrame: Bool
        var level: (level: Level, range: NSRange)?
    }

    private static func classify(_ line: String) -> Shape {
        // Only the part of a line that will be shown is matched: a megabyte
        // of dotted names on one line is quadratic work for these patterns.
        let ns = line as NSString
        let shown = min(ns.length, TextSource.maxLineLength)
        let whole = NSRange(location: 0, length: shown)
        let prefix = wrapper.firstMatch(in: line, range: whole)?.range
        let rest = prefix.map { NSRange(location: $0.length, length: shown - $0.length) } ?? whole
        if frame.firstMatch(in: line, range: rest) != nil {
            return Shape(whole: whole, wrapper: prefix, rest: rest, isFrame: true)
        }
        let head = NSRange(location: rest.location, length: min(rest.length, 200))
        let level = levels.firstMatch(in: line, range: head).flatMap { match in
            levelWords[ns.substring(with: match.range)].map { (level: $0, range: match.range) }
        }
        return Shape(whole: whole, wrapper: prefix, rest: rest, isFrame: false, level: level)
    }

    /// Appends one coloured line; returns its level, if it names one.
    private static func write(_ line: String, into out: NSMutableAttributedString) -> Level? {
        let shape = classify(line)
        let whole = shape.whole
        let styled = NSMutableAttributedString(string: line, attributes: [
            .font: PreviewStyle.mono, .foregroundColor: PreviewStyle.plain
        ])
        func paint(_ r: NSRange, _ color: NSColor, bold: Bool = false) {
            styled.addAttribute(.foregroundColor, value: color, range: r)
            if bold { styled.addAttribute(.font, value: PreviewStyle.monoBold, range: r) }
        }

        if shape.isFrame {
            paint(whole, PreviewStyle.dim)
            paint(shape.rest, PreviewStyle.punct)
            out.append(styled)
            return nil
        }
        if let prefix = shape.wrapper { paint(prefix, PreviewStyle.dim) }
        quoted.enumerateMatches(in: line, range: whole) { m, _, _ in if let m { paint(m.range, PreviewStyle.string) } }
        exception.enumerateMatches(in: line, range: whole) { m, _, _ in if let m { paint(m.range, PreviewStyle.error) } }
        if let m = timestamp.firstMatch(in: line, range: shape.rest) { paint(m.range, PreviewStyle.punct) }

        if let (level, range) = shape.level {
            switch level {
            case .error: paint(range, PreviewStyle.error, bold: true)
            case .warning: paint(range, PreviewStyle.literal, bold: true)
            case .info: paint(range, PreviewStyle.key)
            case .debug: paint(range, PreviewStyle.dim)
            }
        }
        out.append(styled)
        return shape.level?.level
    }
}
