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
        /// The small folders of a parent folded into one tile, `restCount` of them; it names no folder of its own.
        var restCount = 0
        /// The files sitting directly in the parent, as one tile, so its tiles add up to it.
        var directFiles = false

        var isRest: Bool { restCount > 0 }
        /// A tile that stands for a real folder or file, one a person can look at or go into.
        var isPlace: Bool { !isRest && !directFiles }
        var id: String { url.path(percentEncoded: false) + (isRest ? "/…" : directFiles ? "/·" : "") }
        var name: String { isRest ? "그 밖 \(restCount)개" : directFiles ? "이 폴더의 파일" : title ?? url.lastPathComponent }
    }

    /// How many levels below each root's direct entries are kept.
    static let depth = 3
    /// A folder smaller than both of these, against its parent, is folded with the other small ones.
    static let foldBytes: Int64 = 100_000_000
    static let foldShare = 0.01
    /// At most this many folders are kept per parent, largest first; the rest are folded.
    static let keptPerParent = 40

    /// The children worth a tile of their own, largest first, the rest folded into one, and the parent's own files as one
    /// when there are folders beside them.
    static func folded(_ children: [Node], parent: URL, parentBytes: Int64, ownFiles: Int64 = 0) -> [Node] {
        // The parent's own files keep a tile of their own beside its folders, never folded with the small ones.
        let files = ownFiles > 0 && !children.isEmpty ? [Node(url: parent, bytes: ownFiles, directFiles: true)] : []
        return (foldedFolders(children, parent: parent, parentBytes: parentBytes) + files).sorted { $0.bytes > $1.bytes }
    }

    private static func foldedFolders(_ children: [Node], parent: URL, parentBytes: Int64) -> [Node] {
        let sorted = children.sorted { $0.bytes > $1.bytes }
        var kept: [Node] = [], rest: [Node] = []
        for child in sorted {
            let large = child.bytes >= foldBytes || Double(child.bytes) >= foldShare * Double(max(parentBytes, 1))
            if large && kept.count < keptPerParent { kept.append(child) } else { rest.append(child) }
        }
        guard !rest.isEmpty else { return kept }
        if rest.count == 1, let only = rest.first, only.bytes > 0 { return (kept + [only]).sorted { $0.bytes > $1.bytes } }
        let bytes = rest.reduce(0) { $0 + $1.bytes }
        guard bytes > 0 else { return kept }
        // ponytail: one folded tile per parent; list what it holds if people ask to see the small ones.
        return kept + [Node(url: parent, bytes: bytes, lowerBound: rest.contains(where: \.lowerBound), restCount: rest.count)]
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
            node("dev", 135.1, [node("dev/demo", 98.0, [node("dev/demo/_build", 18.0), node("dev/demo/review", 31.0), node("dev/demo/mobile", 49.0)]),
                                node("dev/tools", 26.2), node("dev/notes", 4.0), node("dev/archive", 6.9)]),
            node("Developer", 111.2, [node("Developer/Xcode", 60.3), node("Developer/XcodeBuildMCP", 29.7), node("Developer/CoreSimulator", 21.2)]),
            node(".claude", 50.3, [node(".claude/jobs", 43.3), node(".claude/projects", 7.0)]),
            node(".cache", 32.6, [node(".cache/uv", 30.7), node(".cache/huggingface", 1.9)]),
            node("Application Support", 23.7, [node("Application Support/Claude", 12.4), node("Application Support/Slack", 4.1)]),
            node("Applications", 22.5, title: SpaceMap.applicationsTitle),
            node("Caches", 10.1),
            node("T", 2.5, title: SpaceMap.tempTitle),
        ]
        return map
    }()

    static let applicationsTitle = "응용 프로그램"
    static let tempTitle = "macOS가 이 계정에 준 임시 공간"
    static let tempCacheTitle = "macOS가 이 계정에 준 캐시 공간"

    /// The home's top folders never measured, as the walk skips them.
    static var skippedTop: Set<String> { Set(ProjectDiscovery.excluded.flatMap(\.names).map { $0.lowercased() }).union([".trash"]) }
    /// What of `~/Library` is measured: the developer tools, caches, logs and apps' support folders.
    static let libraryAllowed = ["Developer", "Caches", "Logs", "Application Support"]
    /// Inside `Application Support`, Apple's own stores and the privacy-protected ones are left out.
    /// Names compared without case: on the usual volumes `documents` is the same folder as `Documents`.
    static func isPrivateSupport(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix("com.apple.") || ["addressbook", "callhistorydb", "callhistorytransactions", "knowledge", "mobilesync",
                                                "fileprovider", "clouddocs", "differentialprivacy", "dock"].contains(name)
    }

    /// The roots and each one's direct entries, measured in parallel until `deadline`.
    static func measure(home: URL, until deadline: ContinuousClock.Instant, applications: URL = URL(fileURLWithPath: "/Applications"),
                        temporary: [URL] = SpaceMap.temporaryFolders()) -> SpaceMap {
        let fm = FileManager.default
        let homeVolume = volume(of: home)
        var places: [(url: URL, title: String?, children: [URL])] = []
        let entries = { (folder: URL, keep: (String) -> Bool) -> [URL] in
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? [])
                .filter { keep($0.lastPathComponent) && !isGuarded($0) && !isLink($0) }
        }
        // Nothing reached through a link: not the home itself, nor `~/Library` or the folders below it.
        guard isUnlinked(home) else { return SpaceMap(measuredAt: .now) }
        let zones = Set(CacheRules.zones.map { $0.lowercased() })
        for top in entries(home, { name in
            let folded = name.lowercased()
            return !skippedTop.contains(folded) && !zones.contains(folded + "/") && ![".ssh", ".gnupg", ".aws"].contains(folded)
        }) {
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
        let trees = OSAllocatedUnfairLock(initialState: [Node?](repeating: nil, count: flat.count))
        DispatchQueue.concurrentPerform(iterations: flat.count) { index in
            let tree = autoreleasepool { elsewhere[index] ? Node(url: resolved(flat[index])) : tree(of: flat[index], depth: depth, until: deadline) }
            trees.withLock { $0[index] = tree }
        }
        let measured = trees.withLock { $0 }
        var map = SpaceMap(measuredAt: .now)
        var offset = 0
        for place in places {
            var node = Node(url: resolved(place.url), title: place.title)
            var children: [Node] = []
            for child in place.children {
                children.append(measured[offset] ?? Node(url: resolved(child), lowerBound: true))
                offset += 1
            }
            node.bytes = children.reduce(0) { $0 + $1.bytes }
            node.lowerBound = children.contains(where: \.lowerBound)
            node.children = folded(children, parent: node.url, parentBytes: node.bytes)
            // Only the home's volume counts toward `measured`; another volume's apps or temporary space are shown apart.
            node.onHomeVolume = homeVolume.map { home in volume(of: place.url).map { home.isEqual($0) } ?? false } ?? false
            map.roots.append(node)
        }
        map.roots.sort { $0.bytes > $1.bytes }
        return map
    }

    /// A file's allocated size, or a folder's with everything in it that sits on its own volume, and the folders inside it
    /// `depth` levels down, each with its own size, in one walk. Links are not followed; a folder on another volume or not
    /// this map's to open is skipped before it is listed; unreadable items are skipped and make it a lower bound, and so
    /// does the walk reaching `deadline`.
    static func tree(of url: URL, depth: Int, until deadline: ContinuousClock.Instant) -> Node {
        if ContinuousClock.now >= deadline { return Node(url: resolved(url), lowerBound: true) }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .volumeIdentifierKey]
        guard let top = try? url.resourceValues(forKeys: keys) else { return Node(url: resolved(url), lowerBound: true) }
        if top.isSymbolicLink == true || isGuarded(url) { return Node(url: resolved(url)) }
        if top.isDirectory != true { return Node(url: resolved(url), bytes: Int64(top.totalFileAllocatedSize ?? 0)) }
        let volume = top.volumeIdentifier as? NSObject
        var complete = true
        var failedNow = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                          errorHandler: { _, _ in complete = false; failedNow = true; return true }) else {
            return Node(url: resolved(url), lowerBound: true)
        }
        // The folders being walked, outermost first, each with what was counted in it so far. The walk goes depth first, so
        // a folder is done when an item at its own level or above comes.
        struct Frame { let url: URL; let level: Int; var bytes: Int64 = 0; var own: Int64 = 0; var partial = false; var children: [Node] = [] }
        var stack = [Frame(url: url, level: 0)]
        // Folders below are named by the real path too (`/var` is `/private/var`), as rows' targets are.
        let written = url.path(percentEncoded: false).hasSuffix("/") ? String(url.path(percentEncoded: false).dropLast()) : url.path(percentEncoded: false)
        let real = resolved(url).path(percentEncoded: false)
        func named(_ item: URL) -> URL {
            let path = item.path(percentEncoded: false)
            guard written != real, path.hasPrefix(written) else { return item }
            return URL(fileURLWithPath: real + path.dropFirst(written.count))
        }
        func close() {
            let frame = stack.removeLast()
            let place = named(frame.url)
            stack[stack.count - 1].bytes += frame.bytes
            // Something below not read makes every folder above it a lower bound too.
            if frame.partial { stack[stack.count - 1].partial = true }
            stack[stack.count - 1].children.append(Node(url: place, bytes: frame.bytes, lowerBound: frame.partial,
                                                        children: folded(frame.children, parent: place, parentBytes: frame.bytes, ownFiles: frame.own)))
        }
        let clock = ContinuousClock()
        var late = false
        walker.forEachItem { item in
            if clock.now >= deadline { late = true; return false }
            let level = walker.level
            // A folder the walk could not list was the one before this item: it, and the folders above, are lower bounds.
            if failedNow {
                stack[stack.count - 1].partial = true
                failedNow = false
            }
            while stack.count > 1, stack[stack.count - 1].level >= level { close() }
            // Unread: not entered, whatever it is.
            guard let values = try? item.resourceValues(forKeys: keys) else {
                complete = false
                stack[stack.count - 1].partial = true
                walker.skipDescendants()
                return true
            }
            if values.isSymbolicLink == true { return true }
            if values.isDirectory == true {
                // Checked before the walk lists it: another volume, or a place that is not this map's to open.
                if (values.volumeIdentifier as? NSObject).map({ !$0.isEqual(volume) }) ?? true || isGuarded(item) {
                    walker.skipDescendants()
                } else if level <= depth {
                    stack.append(Frame(url: item, level: level))
                }
                return true
            }
            if values.isRegularFile == true {
                let size = Int64(values.totalFileAllocatedSize ?? 0)
                stack[stack.count - 1].bytes += size
                // Directly in that folder, or deeper than the kept levels (counted in the deepest kept folder).
                stack[stack.count - 1].own += size
            }
            return true
        }
        while stack.count > 1 { close() }
        let root = stack[0]
        return Node(url: resolved(url), bytes: root.bytes, lowerBound: late || !complete,
                    children: folded(root.children, parent: resolved(url), parentBytes: root.bytes, ownFiles: root.own))
    }

    /// A folder below a measured root that is a person's or another app's: containers, mail and messages, cloud folders,
    /// the photo library, the Music and TV apps' stores.
    static func isGuarded(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let parent = url.deletingLastPathComponent().lastPathComponent.lowercased()
        if isMediaStore(name, in: parent) || name.hasSuffix(".photoslibrary") { return true }
        return parent == "library" && ["containers", "group containers", "mail", "messages", "mobile documents", "cloudstorage", "safari"].contains(name)
    }

    /// The Music and TV apps' own stores, told by a folder's name and its parent's, without case. No scan lists one.
    /// - Important: Listing one makes macOS ask the person for access to Apple Music and their media library, which Macbak
    ///   never needs. Seen for `~/Library/Caches/com.apple.Music` (2026-12-31); the others are left out to be safe.
    static func isMediaStore(_ name: String, in parent: @autoclosure () -> String) -> Bool {
        let name = name.lowercased()
        return ["com.apple.music", "com.apple.tv"].contains(name) || name.hasSuffix(".musiclibrary") || name.hasSuffix(".tvlibrary")
            || name == "music" && parent().lowercased() == "application support"
    }

    static func isMediaStore(_ url: URL) -> Bool {
        isMediaStore(url.lastPathComponent, in: url.deletingLastPathComponent().lastPathComponent)
    }

    /// Whether the path names a store or anything inside one.
    static func isInMediaStore(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return zip(parts, [""] + parts).contains { isMediaStore($0, in: $1) }
    }

    /// Whether opening `url` would open a store, whatever links on the way lead there.
    static func leadsIntoMediaStore(_ url: URL) -> Bool { PathGuard.realPath(url).map(isInMediaStore) ?? false }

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
        CandidateIndex(rows).rows(under: node.url).reduce(0) { $0 + $1.bytes }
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

/// The clean-up rows with their targets' paths folded once, for the map to ask, tile by tile, which sit under a folder.
struct CandidateIndex {
    private struct Entry {
        let row: CleanupCandidate
        let paths: [String]
    }

    private let choosable: [Entry]
    private let kept: [Entry]

    init(_ rows: [CleanupCandidate]) {
        func paths(_ row: CleanupCandidate) -> [String] {
            let targets = row.targets.map { Self.plain($0.path) }
            return targets.isEmpty ? (row.location.map { [Self.plain($0)] } ?? []) : targets
        }
        choosable = rows.filter { $0.isSelectable && !$0.targets.isEmpty }.map { Entry(row: $0, paths: paths($0)) }
        kept = rows.filter { !$0.isSelectable }.map { Entry(row: $0, paths: paths($0)) }.filter { !$0.paths.isEmpty }
    }

    /// A path as written on disk, without a trailing "/": compared as it is, since on a case-sensitive volume two folders
    /// may differ only in case. Both the map and the rows take their paths from the disk's own listings.
    static func plain(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func inside(_ paths: [String], _ base: String) -> Bool {
        !paths.isEmpty && paths.allSatisfy { $0 == base || $0.hasPrefix(base + "/") }
    }

    /// The rows a person may pick whose every target sits in `folder` or below, largest first, each file once: a row
    /// inside another listed row is left out, and of two rows over the same paths only the first is kept.
    func rows(under folder: URL) -> [CleanupCandidate] {
        let base = Self.plain(folder)
        let inside = choosable.filter { Self.inside($0.paths, base) }
        let sets = inside.map { Set($0.paths) }
        return inside.indices.filter { index in
            !inside.indices.contains { other in
                guard other != index else { return false }
                if sets[other] == sets[index] { return other < index }
                return sets[index].allSatisfy { path in sets[other].contains { path.hasPrefix($0 + "/") } }
            }
        }.map { inside[$0].row }.sorted { $0.bytes > $1.bytes }
    }

    /// The rows kept from deleting that sit in `folder` or below, for the map to say so.
    func kept(under folder: URL) -> [CleanupCandidate] {
        let base = Self.plain(folder)
        return kept.filter { Self.inside($0.paths, base) }.map(\.row)
    }
}
