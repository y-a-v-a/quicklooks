import Foundation

/// Settings a person can change without rebuilding, read once per extension
/// process from `~/.config/quicklooks/config.json`:
///
///     { "fontSize": 16 }
///
/// The extensions are sandboxed, so the folder is opened to them, read-only,
/// by an entitlement in build-quicklooks.sh. A file that is missing, unreadable
/// or wrong never costs a preview: each setting falls back to its default.
struct PreviewConfig: Equatable {

    static let defaultFontSize: Double = 14
    static let fontSizes: ClosedRange<Double> = 9...36

    var fontSize = PreviewConfig.defaultFontSize

    static let shared = load(from: file)

    /// The sandbox moves `NSHomeDirectory()` into a container, so the real
    /// home comes from the user database.
    static var file: URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent(".config/quicklooks/config.json")
    }

    static func load(from url: URL) -> PreviewConfig {
        guard let data = try? Data(contentsOf: url) else { return PreviewConfig() }
        return parse(data)
    }

    static func parse(_ data: Data) -> PreviewConfig {
        var config = PreviewConfig()
        guard let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return config }
        if let size = values["fontSize"] as? NSNumber, !(size === kCFBooleanTrue || size === kCFBooleanFalse),
           size.doubleValue.isFinite {
            config.fontSize = min(max(size.doubleValue, fontSizes.lowerBound), fontSizes.upperBound)
        }
        return config
    }
}
