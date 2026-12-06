import Cocoa

@MainActor
final class PreviewViewController: TextPreviewController {
    nonisolated override class func render(url: URL) throws -> NSAttributedString {
        try FontRenderer.render(url: url)
    }
}
