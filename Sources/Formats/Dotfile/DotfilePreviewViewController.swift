import Cocoa

@MainActor
final class PreviewViewController: TextPreviewController {
    nonisolated override class func render(url: URL) throws -> NSAttributedString {
        try DotfileRenderer.render(url: url)
    }

    /// Extensionless SQLite files, like Chrome's `History`, and archives land here too.
    nonisolated override class func wrapsLines(for url: URL) -> Bool {
        !SQLiteRenderer.isSQLite(url) && !ArchiveRenderer.isArchive(url)
    }
}
