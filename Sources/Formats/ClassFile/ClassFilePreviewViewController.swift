import Cocoa

@MainActor
final class PreviewViewController: TextPreviewController {
    nonisolated override class func render(url: URL) throws -> NSAttributedString {
        try ClassFileRenderer.render(url: url)
    }

    nonisolated override class func wrapsLines(for url: URL) -> Bool { false }
}
