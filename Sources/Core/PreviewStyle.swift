import AppKit

/// One palette for every previewer, so a .jsonl and a .yaml sitting next to
/// each other in Finder look like they came from the same tool.
enum PreviewStyle {
    static let fontSize = CGFloat(PreviewConfig.shared.fontSize)
    static let mono = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    static let monoBold = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)

    /// A measurement that was chosen beside 12-point text, at the size in use.
    static func scaled(_ points: CGFloat) -> CGFloat { (points * fontSize / 12).rounded() }
    static let key = NSColor.systemBlue
    static let string = NSColor.systemRed
    static let number = NSColor.systemPurple
    static let literal = NSColor.systemOrange
    static let tag = NSColor.systemTeal
    static let comment = NSColor.systemGreen
    static let plain = NSColor.labelColor
    static let punct = NSColor.secondaryLabelColor
    static let dim = NSColor.tertiaryLabelColor
    static let error = NSColor.systemRed

    /// The attributes of every palette color in both fonts, made once. A
    /// preview appends hundreds of thousands of runs, and building and
    /// bridging a fresh dictionary for each was most of the time it took.
    private static let palette: [(color: NSColor, font: NSFont, attributes: NSDictionary)] = {
        let colors = [key, string, number, literal, tag, comment, plain, punct, dim, error]
        return [mono, monoBold].flatMap { font in
            colors.map { (color: $0, font: font, attributes: attributes($0, font)) }
        }
    }()

    private static func attributes(_ color: NSColor, _ font: NSFont) -> NSDictionary {
        [NSAttributedString.Key.font: font, NSAttributedString.Key.foregroundColor: color]
    }

    static func attributes(for color: NSColor, _ font: NSFont) -> NSDictionary {
        for entry in palette where entry.color === color && entry.font === font {
            return entry.attributes
        }
        return attributes(color, font)
    }
}

extension NSMutableAttributedString {
    func t(_ s: String, _ color: NSColor, _ font: NSFont = PreviewStyle.mono) {
        guard !s.isEmpty else { return }
        let attributes = PreviewStyle.attributes(for: color, font)
        let text = self as CFMutableAttributedString
        let start = CFAttributedStringGetLength(text)
        let last = LastRun.current
        // Text appended at the end takes the attributes of the character
        // before it. When those are still the very dictionary the previous
        // call stored, the new text already looks right.
        let continues = start > 0 && last.requested === attributes
            && last.stored != nil && CFAttributedStringGetAttributes(text, start - 1, nil) == last.stored
        CFAttributedStringReplaceString(text, CFRange(location: start, length: 0), s as CFString)
        guard !continues else { return }
        let length = CFAttributedStringGetLength(text) - start
        CFAttributedStringSetAttributes(text, CFRange(location: start, length: length), attributes, true)
        last.requested = attributes
        last.stored = CFAttributedStringGetAttributes(text, start, nil)
    }
}

/// What `t()` last stored, one per thread: previews render on background
/// threads, sometimes two at once. `stored` is retained, so an identical
/// pointer at the end of a string is that same immutable dictionary, whichever
/// string it is in and whatever was done to the string in between.
private final class LastRun {
    var requested: NSDictionary?
    var stored: CFDictionary?

    private static let key: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key) { Unmanaged<LastRun>.fromOpaque($0).release() }
        return key
    }()

    static var current: LastRun {
        if let pointer = pthread_getspecific(key) {
            return Unmanaged<LastRun>.fromOpaque(pointer).takeUnretainedValue()
        }
        let created = LastRun()
        pthread_setspecific(key, Unmanaged.passRetained(created).toOpaque())
        return created
    }
}
