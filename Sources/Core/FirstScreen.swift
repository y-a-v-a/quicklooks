import Foundation

/// Set while a previewer renders the first screen of a file, so the panel
/// can open before the rest is coloured.
///
/// A renderer that honors it colours at most `lines` lines and calls `stop()`
/// when it left any out. What it returns must be the start of what a full
/// render returns, header included: TextPreviewController then adds the rest
/// below it without moving what is on screen. A renderer that ignores it
/// renders everything, and nothing is rendered twice.
final class FirstScreen: @unchecked Sendable {

    @TaskLocal static var current: FirstScreen?

    let lines: Int
    private(set) var stopped = false

    init(lines: Int) {
        self.lines = lines
    }

    func stop() { stopped = true }

    /// How many lines to colour: all of `count`, or the first screen's worth.
    static func lines(of count: Int) -> Int {
        guard let current, count > current.lines else { return count }
        current.stop()
        return current.lines
    }
}
