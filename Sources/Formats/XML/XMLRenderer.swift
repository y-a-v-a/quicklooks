import AppKit

/// Highlights XML: Spring and Maven configs, Hybris `*-items.xml`, XSD, XSLT,
/// Jasper reports, IntelliJ `.iml`.
///
/// Anything with a NUL in its first 8 KB is not text, whatever its extension
/// says, and is thrown back for the icon view.
enum XMLRenderer {

    private static let flavor = XMLHighlighter()

    static func render(url: URL, maxBytes: Int = 4 << 20, maxLines: Int = 5000) throws -> NSAttributedString {
        let totalBytes = fileSize(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: maxBytes) ?? Data()
        return flavor.document(url, try XMLHighlighter.source(prefix, totalBytes: totalBytes, maxLines: maxLines))
    }
}
