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
    /// it; nil for folders one level down and for packages, whose contents
    /// are not read: a package is one row, and has no size to show.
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
    static let childBudget = 20_000

    /// How many items each subfolder lists: `subfolderCap`, or fewer where
    /// the folder has so many subfolders that together they would list more
    /// than `childBudget`. The rows kept for one preview stay bounded
    /// however many subfolders there are.
    static func childCap(subfolders: Int) -> Int {
        max(1, min(subfolderCap, childBudget / max(subfolders, 1)))
    }

    var items: [FolderItem] = []
    var count = 0
    var visibleCount = 0
    var size: Int64 = 0             // the files directly inside
    var childCap = subfolderCap     // what its subfolders were, or will be, opened with

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .fileSizeKey]
    private static let keySet = Set(keys)

    /// Finder never shows `.DS_Store`, and neither do we, even with hidden
    /// files on. The folder is read entry by entry and only the first `cap`
    /// of all and of the visible are kept, so a read uses memory in
    /// proportion to `cap`, not to the size of the folder. Names that
    /// `localizedStandardCompare` finds equal are ordered by their bytes,
    /// so the order does not depend on the order the disk returns them in.
    /// Throws what listing the folder throws, or CancellationError once
    /// `stop` is set.
    static func read(_ url: URL, cap: Int, stop: StopFlag? = nil) throws -> FolderListing {
        var failure: Error?
        guard let entries = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys,
            options: .skipsSubdirectoryDescendants,
            errorHandler: { _, error in failure = error; return false }
        ) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url]) }

        var listing = FolderListing()
        var first = Shortlist(cap: cap), firstVisible = Shortlist(cap: cap)
        var more = true
        while more {
            if stop?.isSet == true { throw CancellationError() }
            more = autoreleasepool {
                guard let next = entries.nextObject() as? URL else { return false }
                let entry = Entry(name: next.lastPathComponent, url: next)
                guard entry.name != ".DS_Store" else { return true }
                let v = try? next.resourceValues(forKeys: keySet)
                let hidden = v?.isHidden ?? entry.name.hasPrefix(".")
                listing.count += 1
                if !(v?.isDirectory ?? false) { listing.size = sum(listing.size, Int64(v?.fileSize ?? 0)) }
                first.offer(entry)
                if !hidden {
                    listing.visibleCount += 1
                    firstVisible.offer(entry)
                }
                return true
            }
        }
        if let failure { throw failure }

        let kept = first.sorted()
        let laterVisible = kept.last.map { last in firstVisible.sorted().filter { Entry.precedes(last, $0) } } ?? []
        for entry in kept + laterVisible {
            if stop?.isSet == true { throw CancellationError() }
            listing.items.append(FolderItem(url: entry.url))
        }
        return listing
    }

    /// `a + b`, or Int64.max where that overflows: sparse files can claim
    /// sizes that add up past it.
    static func sum(_ a: Int64, _ b: Int64) -> Int64 {
        let (total, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : total
    }

    private struct Entry {
        let name: String
        let url: URL

        static func precedes(_ a: Entry, _ b: Entry) -> Bool {
            switch a.name.localizedStandardCompare(b.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.name.utf8.lexicographicallyPrecedes(b.name.utf8)
            }
        }
    }

    /// The first `cap` entries offered, by name. Holds at most twice that:
    /// when full it sorts and drops the rest, and from then on turns away,
    /// with one comparison, whatever sorts after the last one it kept.
    private struct Shortlist {
        let cap: Int
        private var entries: [Entry] = []
        private var last: Entry?

        init(cap: Int) { self.cap = max(cap, 0) }

        mutating func offer(_ entry: Entry) {
            guard cap > 0 else { return }
            if let last, !Entry.precedes(entry, last) { return }
            entries.append(entry)
            if entries.count - cap >= cap {
                entries = sorted()
                last = entries.last
            }
        }

        func sorted() -> [Entry] {
            Array(entries.sorted(by: Entry.precedes).prefix(cap))
        }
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

    /// At most `topCap` items, each subfolder followed by at most `cap`
    /// (the listing's `childCap` unless given) of
    /// its children.
    static func rows(_ listing: FolderListing, showHidden: Bool, topCap: Int = FolderListing.topCap,
                     cap: Int? = nil) -> [FolderRow] {
        let cap = cap ?? listing.childCap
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
