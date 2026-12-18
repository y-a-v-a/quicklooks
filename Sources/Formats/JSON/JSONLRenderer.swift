import AppKit

enum JSONLRenderer {

    /// Reads at most `maxBytes` and renders at most `maxRecords` records.
    /// Both caps matter: quicklookd kills previews that take too long.
    static func render(url: URL, maxBytes: Int = 4 << 20, maxRecords: Int = 300) throws -> NSAttributedString {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let totalBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        let partial = (totalBytes ?? 0) > data.count

        return render(lines: lines(in: data, partial: partial), url: url,
                      totalBytes: totalBytes, partial: partial, maxRecords: maxRecords)
    }

    /// Second attempt for a `.json` file that did not parse as one document:
    /// log buffers and exports are often JSONL behind a .json extension. nil
    /// unless there are at least two records and every one parses, so a merely
    /// broken document keeps its line-and-column error.
    static func renderIfJSONL(data: Data, url: URL, totalBytes: Int?, partial: Bool,
                              maxRecords: Int = 300) -> NSAttributedString? {
        let lines = lines(in: data, partial: partial)
        let records = lines.filter { !$0.isEmpty }
        guard records.count >= 2,
              records.allSatisfy({ (try? JSONParser.parse(String(decoding: $0, as: UTF8.self))) != nil })
        else { return nil }

        return render(lines: lines, url: url, totalBytes: totalBytes, partial: partial,
                      maxRecords: maxRecords, note: "read as JSONL")
    }

    private static func lines(in data: Data, partial: Bool) -> [Data] {
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        // What `split(separator:omittingEmptySubsequences: false)` returns,
        // found by scanning the bytes: the generic split took most of a
        // first screen.
        var lines: [Data] = []
        var start = data.startIndex
        data.withUnsafeBytes { bytes in
            for (k, byte) in bytes.enumerated() where byte == 0x0A {
                lines.append(data[start..<data.startIndex + k])
                start = data.startIndex + k + 1
            }
        }
        lines.append(data[start..<data.endIndex])
        if partial, !lines.isEmpty { lines.removeLast() } // trailing fragment
        return lines
    }

    private static func render(lines: [Data], url: URL, totalBytes: Int?, partial: Bool,
                               maxRecords: Int, note: String? = nil) -> NSAttributedString {
        var shown: [(number: Int, line: Data)] = []
        var truncated = partial
        for (n, line) in lines.enumerated() where !line.isEmpty {
            if shown.count >= maxRecords { truncated = true; break }
            shown.append((n + 1, line))
        }
        let records = shown.count

        // A first screen writes records until its lines run out.
        var budget = FirstScreen.current?.lines
        var stopped = false
        let body = NSMutableAttributedString()
        for (lineNo, line) in shown {
            if let left = budget, left <= 0 {
                stopped = true
                break
            }
            body.t("\u{2500}\u{2500} \(lineNo) ", PreviewStyle.dim)
            body.t(String(repeating: "\u{2500}", count: 24) + "\n", PreviewStyle.dim)

            let text = String(decoding: line, as: UTF8.self)
            if let value = try? JSONParser.parse(text) {
                // Sorted, so diffing two previews by eye actually works. A
                // .json document keeps its own order instead — there the
                // author's ordering is the thing you recognise.
                var writer = JSONWriter(sortKeys: true)
                writer.lineBudget = budget
                writer.write(value, into: body)
                if writer.stopped {
                    stopped = true
                    break
                }
                budget = writer.lineBudget.map { $0 - 3 }
            } else {
                body.t("invalid JSON: ", PreviewStyle.error)
                body.t(String(text.prefix(400)), PreviewStyle.dim)
                budget = budget.map { $0 - 3 }
            }
            body.t("\n\n", PreviewStyle.punct)
        }
        if stopped { FirstScreen.current?.stop() }

        let header = NSMutableAttributedString()
        header.t(url.lastPathComponent, PreviewStyle.punct)
        header.t("  \u{2022}  \(records) record\(records == 1 ? "" : "s")", PreviewStyle.dim)
        if let totalBytes {
            header.t("  \u{2022}  \(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file))", PreviewStyle.dim)
        }
        if let note { header.t("  \u{2022}  \(note)", PreviewStyle.dim) }
        header.t(truncated ? "  \u{2022}  truncated\n\n" : "\n\n", PreviewStyle.dim)

        header.append(body)
        if truncated, !stopped {
            header.t("\u{2026} remainder not shown\n", PreviewStyle.dim)
        }
        return header
    }
}
