import AppKit

/// What `INIPreviewer` shows. `.config` resolves to `public.toml`, but .NET's
/// `web.config` and `app.config` are XML. An INI or TOML file never starts
/// with `<`, so the first character after any byte order mark and whitespace
/// decides.
enum ConfigRenderer {

    static func render(url: URL) throws -> NSAttributedString {
        try startsWithTag(url) ? XMLRenderer.render(url: url) : INIRenderer.render(url: url)
    }

    /// Looks at UTF-16 code units, not at a decoded string: the prefix read
    /// here may end in the middle of a character, which fails to decode.
    private static func startsWithTag(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = [UInt8](try handle.read(upToCount: 512) ?? Data())

        let units: [UInt16]
        if head.starts(with: [0xFF, 0xFE]) {
            units = stride(from: 0, to: head.count - 1, by: 2).map { UInt16(head[$0]) | UInt16(head[$0 + 1]) << 8 }
        } else if head.starts(with: [0xFE, 0xFF]) {
            units = stride(from: 0, to: head.count - 1, by: 2).map { UInt16(head[$0]) << 8 | UInt16(head[$0 + 1]) }
        } else {
            units = Array(String(decoding: head, as: UTF8.self).utf16)
        }
        let first = units.first { unit in
            unit != 0xFEFF && !(Unicode.Scalar(unit)?.properties.isWhitespace ?? false)
        }
        return first == UInt16(UInt8(ascii: "<"))
    }
}
