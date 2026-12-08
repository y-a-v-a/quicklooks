import AppKit

/// What the folder preview shows: the folder's items and, for each subfolder,
/// the items directly inside it. One level down and no further, so a preview
/// costs one directory read per subfolder however deep the tree goes.
struct FolderItem: Sendable {
    let url: URL
    let name: String
    let isFolder: Bool          // packages (.app) count as files, as in Finder
    let isHidden: Bool
    let date: Date?
    let kind: String
    /// A file's own size. A subfolder's is the sum of the files directly in
    /// it; nil for folders one level down, whose contents are not read.
    var size: Int64?
    /// A subfolder's first items by name: see FolderListing. The counts
    /// are of everything in it.
    var children: [FolderItem] = []
    var childCount = 0
    var visibleChildCount = 0
    /// Why a subfolder's contents could not be read, shown in its row.
    var problem: String?

    fileprivate static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey,
                                                 .contentModificationDateKey,
                                                 .localizedTypeDescriptionKey, .fileSizeKey]

    init(url: URL) {
        let v = try? url.resourceValues(forKeys: Set(Self.keys))
        self.url = url
        name = url.lastPathComponent
        let directory = v?.isDirectory ?? false
        isFolder = directory && !(v?.isPackage ?? false)
        isHidden = v?.isHidden ?? name.hasPrefix(".")
        date = v?.contentModificationDate
        kind = v?.localizedTypeDescription ?? ""
        size = directory ? nil : Int64(v?.fileSize ?? 0)
    }

    /// This subfolder with its contents read, one level deep. One that
    /// cannot be read keeps its row and says why.
    func opened(cap: Int = FolderListing.subfolderCap, stop: StopFlag? = nil) -> FolderItem {
        var folder = self
        do {
            let listing = try FolderListing.read(url, cap: cap, stop: stop)
            folder.children = listing.items
            folder.childCount = listing.count
            folder.visibleChildCount = listing.visibleCount
            folder.size = listing.size
        } catch {
            folder.problem = error.localizedDescription
        }
        return folder
    }
}

/// A folder's contents, bounded: a folder can hold a million items, and a
/// row object for each would outgrow what a Quick Look extension may use.
/// `items` holds, by name, the first `cap` of all items and the first `cap`
/// of those not hidden, so the list is right with hidden files on or off.
/// The counts and the size are of everything.
struct FolderListing: Sendable {
    static let topCap = 5000
    static let subfolderCap = 200

    var items: [FolderItem] = []
    var count = 0
    var visibleCount = 0
    var size: Int64 = 0             // the files directly inside

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .fileSizeKey]

    /// Finder never shows `.DS_Store`, and neither do we, even with hidden
    /// files on.
    static func read(_ url: URL, cap: Int, stop: StopFlag? = nil) throws -> FolderListing {
        let entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: FolderItem.keys)
            .map { (name: $0.lastPathComponent, url: $0) }
            .filter { $0.name != ".DS_Store" }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var listing = FolderListing()
        for entry in entries {
            if stop?.isSet == true { throw CancellationError() }
            let v = try? entry.url.resourceValues(forKeys: Set(keys))
            let hidden = v?.isHidden ?? entry.name.hasPrefix(".")
            listing.count += 1
            if !hidden { listing.visibleCount += 1 }
            if !(v?.isDirectory ?? false) { listing.size += Int64(v?.fileSize ?? 0) }
            if listing.count <= cap || (!hidden && listing.visibleCount <= cap) {
                listing.items.append(FolderItem(url: entry.url))
            }
        }
        return listing
    }
}

/// Set when the preview goes away, so reading its subfolders stops.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// One line of the list.
enum FolderRow {
    case item(FolderItem, depth: Int)
    case more(Int, depth: Int)          // "… 1,234 more items" where a long folder is cut

    /// At most `topCap` items, each subfolder followed by at most `cap` of
    /// its children.
    static func rows(_ listing: FolderListing, showHidden: Bool, topCap: Int = FolderListing.topCap,
                     cap: Int = FolderListing.subfolderCap) -> [FolderRow] {
        var rows: [FolderRow] = []
        let top = listing.items.filter { showHidden || !$0.isHidden }.prefix(topCap)
        for item in top {
            rows.append(.item(item, depth: 0))
            let children = item.children.filter { showHidden || !$0.isHidden }.prefix(cap)
            rows += children.map { .item($0, depth: 1) }
            let more = (showHidden ? item.childCount : item.visibleChildCount) - children.count
            if more > 0 { rows.append(.more(more, depth: 1)) }
        }
        let more = (showHidden ? listing.count : listing.visibleCount) - top.count
        if more > 0 { rows.append(.more(more, depth: 0)) }
        return rows
    }
}
