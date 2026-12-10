import Darwin
import Foundation
import os

/// Where the disk's space went, measured from the top on a person's request: the home's folders, a few of `~/Library`'s,
/// the apps and this account's temporary space, each with its direct entries. Shown only; nothing here is deleted.
/// - Important: Never opens what is a person's or another app's: the places the expanded scan skips (Desktop, Documents,
///   Downloads, the media folders, the Trash), cloud folders, other apps' containers, mail, messages and Apple's privacy
///   stores. Those are left out whole, and a folder is checked before it is entered.
struct SpaceMap: Sendable {
    struct Node: Sendable, Identifiable {
        /// The real path, so rows' targets (resolved too) can be placed under it.
        let url: URL
        /// The words shown instead of the folder's name, for the temporary space.
        var title: String?
        var bytes: Int64 = 0
        /// The deadline came, or something could not be read, before all of it was counted.
        var lowerBound = false
        var children: [Node] = []
        /// On the volume the home is on, the one the disk card counts.
        var onHomeVolume = true

        var id: String { url.path(percentEncoded: false) }
        var name: String { title ?? url.lastPathComponent }
    }

    var roots: [Node] = []
    let measuredAt: Date
    /// The roots on the home's volume, added up: what the measured part of the volume holds by file sizes. APFS clones
    /// and shared blocks make it differ from the volume's own count, so the rest is never put down to anything.
    var measured: Int64 { roots.filter(\.onHomeVolume).reduce(0) { $0 + $1.bytes } }
    var lowerBound: Bool { roots.contains(where: \.lowerBound) }

    /// A measured map for snapshots; nothing here was read from a disk.
    static let sample: SpaceMap = {
        func gb(_ value: Double) -> Int64 { Int64(value * 1_000_000_000) }
        func node(_ path: String, _ size: Double, title: String? = nil, _ children: [Node] = []) -> Node {
            Node(url: URL(fileURLWithPath: "/nonexistent/sample/" + path), title: title, bytes: gb(size), children: children)
        }
        var map = SpaceMap(measuredAt: .now)
        map.roots = [
            node("dev", 135.1, [node("dev/demo", 124.0), node("dev/tools", 6.2)]),
            node("Developer", 111.2, [node("Developer/Xcode", 60.3), node("Developer/XcodeBuildMCP", 29.7), node("Developer/CoreSimulator", 11.6)]),
            node(".claude", 50.3, [node(".claude/jobs", 43.3)]),
            node(".cache", 32.6, [node(".cache/uv", 30.7)]),
            node("Application Support", 23.7, [node("Application Support/Claude", 12.4)]),
            node("Applications", 22.5, title: SpaceMap.applicationsTitle),
            node("T", 2.5, title: SpaceMap.tempTitle),
        ]
        return map
    }()

    static let applicationsTitle = "응용 프로그램"
    static let tempTitle = "macOS가 이 계정에 준 임시 공간"
    static let tempCacheTitle = "macOS가 이 계정에 준 캐시 공간"

    /// The home's top folders never measured, as the walk skips them.
    static var skippedTop: Set<String> { Set(ProjectDiscovery.excluded.flatMap(\.names)).union([".Trash"]) }
    /// What of `~/Library` is measured: the developer tools, caches, logs and apps' support folders.
    static let libraryAllowed = ["Developer", "Caches", "Logs", "Application Support"]
    /// Inside `Application Support`, Apple's own stores and the privacy-protected ones are left out.
    static func isPrivateSupport(_ name: String) -> Bool {
        name.hasPrefix("com.apple.") || ["AddressBook", "CallHistoryDB", "CallHistoryTransactions", "Knowledge", "MobileSync",
                                         "FileProvider", "CloudDocs", "DifferentialPrivacy", "Dock"].contains(name)
    }

    /// The roots and each one's direct entries, measured in parallel until `deadline`.
    static func measure(home: URL, until deadline: ContinuousClock.Instant, applications: URL = URL(fileURLWithPath: "/Applications"),
                        temporary: [URL] = SpaceMap.temporaryFolders()) -> SpaceMap {
        let fm = FileManager.default
        let homeVolume = volume(of: home)
        var places: [(url: URL, title: String?, children: [URL])] = []
        let entries = { (folder: URL, keep: (String) -> Bool) -> [URL] in
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? [])
                .filter { keep($0.lastPathComponent) && !isLink($0) && !isGuarded($0) }
        }
        // Nothing reached through a link: not the home itself, nor `~/Library` or the folders below it.
        guard isUnlinked(home) else { return SpaceMap(measuredAt: .now) }
        for top in entries(home, { !skippedTop.contains($0) && !CacheRules.zones.contains($0 + "/") && ![".ssh", ".gnupg", ".aws"].contains($0) }) {
            guard isFolder(top) else { continue }
            places.append((top, nil, entries(top, { _ in true })))
        }
        for name in libraryAllowed {
            let folder = home.appending(path: "Library/" + name)
            guard isFolder(folder), isUnlinked(folder) else { continue }
            places.append((folder, nil, entries(folder, { name != "Application Support" || !isPrivateSupport($0) })))
        }
        if isFolder(applications) { places.append((applications, applicationsTitle, entries(applications, { _ in true }))) }
        // `confstr` names this account's temporary folder `T` and its cache folder `C`.
        for folder in temporary where isFolder(folder) && !isLink(folder) {
            places.append((folder, folder.lastPathComponent == "C" ? tempCacheTitle : tempTitle, entries(folder, { _ in true })))
        }
        // Every direct entry measured on its own, in parallel; a root is its entries added up.
        let flat = places.flatMap(\.children)
        let sizes = OSAllocatedUnfairLock(initialState: [(bytes: Int64, complete: Bool)](repeating: (0, false), count: flat.count))
        // An entry on another volume than its root (a disk mounted inside the home) is not measured as part of it.
        let elsewhere: [Bool] = places.flatMap { place in
            let root = volume(of: place.url)
            return place.children.map { child in volume(of: child).map { mine in root.map { !mine.isEqual($0) } ?? true } ?? true }
        }
        DispatchQueue.concurrentPerform(iterations: flat.count) { index in
            let size = elsewhere[index] ? (Int64(0), true) : size(of: flat[index], until: deadline)
            sizes.withLock { $0[index] = size }
        }
        let measured = sizes.withLock { $0 }
        var map = SpaceMap(measuredAt: .now)
        var offset = 0
        for place in places {
            var node = Node(url: resolved(place.url), title: place.title)
            for child in place.children {
                let size = measured[offset]
                offset += 1
                node.children.append(Node(url: resolved(child), bytes: size.bytes, lowerBound: !size.complete))
            }
            node.bytes = node.children.reduce(0) { $0 + $1.bytes }
            node.lowerBound = node.children.contains(where: \.lowerBound)
            node.children.sort { $0.bytes > $1.bytes }
            // Only the home's volume counts toward `measured`; another volume's apps or temporary space are shown apart.
            node.onHomeVolume = homeVolume.map { home in volume(of: place.url).map { home.isEqual($0) } ?? false } ?? false
            map.roots.append(node)
        }
        map.roots.sort { $0.bytes > $1.bytes }
        return map
    }

    /// The allocated size of a file, or of a folder and everything in it that sits on its own volume; links are not
    /// followed, unreadable items are skipped (and make it a lower bound), and the walk ends at `deadline`.
    static func size(of url: URL, until deadline: ContinuousClock.Instant) -> (bytes: Int64, complete: Bool) {
        if ContinuousClock.now >= deadline { return (0, false) }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .volumeIdentifierKey]
        guard let top = try? url.resourceValues(forKeys: keys) else { return (0, false) }
        if top.isSymbolicLink == true || isGuarded(url) { return (0, true) }
        if top.isDirectory != true { return (Int64(top.totalFileAllocatedSize ?? 0), true) }
        let volume = top.volumeIdentifier as? NSObject
        var complete = true
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                          errorHandler: { _, _ in complete = false; return true }) else { return (0, false) }
        var bytes: Int64 = 0
        let clock = ContinuousClock()
        while let item = walker.nextObject() as? URL {
            if clock.now >= deadline { return (bytes, false) }
            guard let values = try? item.resourceValues(forKeys: keys) else { complete = false; continue }
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                // Checked before the walk lists it: another volume, or a place that is not this map's to open.
                if (values.volumeIdentifier as? NSObject).map({ !$0.isEqual(volume) }) ?? true || isGuarded(item) {
                    walker.skipDescendants()
                }
                continue
            }
            if values.isRegularFile == true { bytes += Int64(values.totalFileAllocatedSize ?? 0) }
        }
        return (bytes, complete)
    }

    /// A folder below a measured root that is a person's or another app's: containers, mail and messages, cloud folders.
    static func isGuarded(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return ["Containers", "Group Containers", "Mail", "Messages", "Mobile Documents", "CloudStorage", "Safari", "Photos Library.photoslibrary"]
            .contains(name) && url.deletingLastPathComponent().lastPathComponent == "Library" || name.hasSuffix(".photoslibrary")
    }

    /// This account's own temporary and cache folders under `/var/folders`, as macOS names them.
    static func temporaryFolders() -> [URL] {
        [_CS_DARWIN_USER_TEMP_DIR, _CS_DARWIN_USER_CACHE_DIR].compactMap { name in
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
            let path = String(cString: buffer)
            var info = stat()
            guard lstat(path, &info) == 0, info.st_uid == getuid() else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    /// The bytes of `rows` a person may pick whose every target sits under `node`, each file counted once: a row inside
    /// another counted row is left out.
    static func offered(under node: Node, _ rows: [CleanupCandidate]) -> Int64 {
        let base = ProjectDiscovery.key(node.url)
        let inside = rows.filter { row in
            row.isSelectable && !row.targets.isEmpty && row.targets.allSatisfy {
                let path = ProjectDiscovery.key($0.path)
                return path == base || path.hasPrefix(base + "/")
            }
        }
        // A row inside another counted row is left out, and of two rows over the same paths only the first counts.
        let paths = inside.map { Set($0.targets.map { ProjectDiscovery.key($0.path) }) }
        return inside.indices.filter { index in
            !inside.indices.contains { other in
                guard other != index else { return false }
                if paths[other] == paths[index] { return other < index }
                return paths[index].allSatisfy { path in paths[other].contains { path.hasPrefix($0 + "/") } }
            }
        }.reduce(0) { $0 + inside[$1].bytes }
    }

    /// Resolves to where it is written: no link anywhere on its path.
    static func isUnlinked(_ url: URL) -> Bool {
        guard let real = PathGuard.realPath(url) else { return false }
        return PathGuard.isTrusted(url, resolvedTo: real)
    }

    private static func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    private static func isLink(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true }
    private static func volume(of url: URL) -> NSObject? { (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
    private static func resolved(_ url: URL) -> URL { PathGuard.realPath(url).map { URL(fileURLWithPath: $0) } ?? url }
}
