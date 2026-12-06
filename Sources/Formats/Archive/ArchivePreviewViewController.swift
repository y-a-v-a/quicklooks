import Cocoa

@MainActor
final class PreviewViewController: TextPreviewController {
    nonisolated override class func render(url: URL) throws -> NSAttributedString {
        try ArchiveRenderer.render(url: url)
    }

    nonisolated override class func wrapsLines(for url: URL) -> Bool { false }
}
