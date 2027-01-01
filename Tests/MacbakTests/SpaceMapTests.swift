import Darwin
import Foundation
import Testing
@testable import Macbak

/// The space map measures from the top what a person asks about, never opening a person's or another app's places, and
/// shows how much of each folder the list offers without counting a file twice.
@Suite(.timeLimit(.minutes(1))) struct SpaceMapTests {
    static func measure(_ box: Sandbox, until: ContinuousClock.Instant = .now + .seconds(30)) -> SpaceMap {
        SpaceMap.measure(home: box.root, until: until, applications: box.root.appending(path: "none"), temporary: [])
    }

    /// Allocated bytes as the file system reports them, read independently of the walk.
    static func allocated(_ urls: [URL]) -> Int64 {
        urls.reduce(0) { total, url in
            var info = stat()
            return total + (lstat(url.path, &info) == 0 ? Int64(info.st_blocks) * 512 : 0)
        }
    }

    static func node(_ map: SpaceMap, _ name: String) -> SpaceMap.Node? { map.roots.first { $0.url.lastPathComponent == name } }

    @Test func folderSizesAreTheirFilesAdded() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let files = [try box.file("dev/a/one.bin", bytes: 300_000), try box.file("dev/a/deep/two.bin", bytes: 1_200_000),
                     try box.file("dev/b.bin", bytes: 50_000)]
        let cache = try box.file(".cache/tool/blob", bytes: 700_000)
        let map = Self.measure(box)
        let dev = try #require(Self.node(map, "dev"))
        #expect(dev.bytes == Self.allocated(files))
        #expect(!dev.lowerBound)
        #expect(dev.children.first?.url.lastPathComponent == "a", "largest first")
        #expect(Self.node(map, ".cache")?.bytes == Self.allocated([cache]))
        #expect(map.measured == Self.allocated(files + [cache]))
    }

    /// Places that are a person's or another app's are left out before they are opened: made unreadable here, any attempt
    /// to open them would leave its node a lower bound.
    @Test func privatePlacesAreNeverOpened() throws {
        let box = try Sandbox()
        defer {
            for path in ["Documents", "Library/Mail", "Library/Application Support/AddressBook", "Library/Application Support/com.apple.x",
                         "dev/Photos.photoslibrary"] {
                chmod(box.root.appending(path: path).path, 0o755)
            }
            box.remove()
        }
        for path in ["Documents/secret.txt", "Library/Mail/m.emlx", "Library/Application Support/AddressBook/ab.db",
                     "Library/Application Support/com.apple.x/y", "dev/Photos.photoslibrary/p.jpg", "Library/Application Support/Tool/data.bin",
                     "dev/code.swift"] {
            try box.file(path, bytes: 10_000)
        }
        for path in ["Documents", "Library/Mail", "Library/Application Support/AddressBook", "Library/Application Support/com.apple.x",
                     "dev/Photos.photoslibrary"] {
            #expect(chmod(box.root.appending(path: path).path, 0o000) == 0)
        }
        let map = Self.measure(box)
        #expect(Self.node(map, "Documents") == nil)
        #expect(Self.node(map, "Library") == nil)
        let support = try #require(Self.node(map, "Application Support"))
        #expect(support.children.map(\.url.lastPathComponent) == ["Tool"])
        #expect(!support.lowerBound)
        let dev = try #require(Self.node(map, "dev"))
        #expect(!dev.lowerBound, "the photo library was skipped before it was listed")
    }

    /// macOS asks for access to Apple Music when the Music app's stores are listed. Unreadable here, so opening one would
    /// leave a lower bound.
    @Test func theMusicAppsStoresAreNeverOpened() throws {
        let box = try Sandbox()
        let stores = ["Library/Caches/com.apple.Music", "Library/Caches/com.apple.TV", "Library/Application Support/Music",
                      "dev/Old.musiclibrary", "C/com.apple.Music"]
        defer {
            for path in stores { chmod(box.root.appending(path: path).path, 0o755) }
            box.remove()
        }
        for path in stores + ["Library/Caches/com.example.tool", "Library/Application Support/Tool", "dev/music"] {
            try box.file(path + "/data.bin", bytes: 10_000)
        }
        for path in stores { #expect(chmod(box.root.appending(path: path).path, 0o000) == 0) }
        let map = SpaceMap.measure(home: box.root, until: .now + .seconds(30), applications: box.root.appending(path: "none"),
                                   temporary: [box.root.appending(path: "C")])
        #expect(!map.lowerBound)
        #expect(Self.node(map, "Caches")?.children.map(\.url.lastPathComponent) == ["com.example.tool"])
        #expect(Self.node(map, "Application Support")?.children.map(\.url.lastPathComponent) == ["Tool"])
        #expect(Self.node(map, "dev")?.children.map(\.url.lastPathComponent) == ["music"], "a person's own folder of that name still counts")
        // The usual scan looks into every app's support folder; one it could not list would be told here. Asked of the
        // patterns themselves, since `denied(home:)` leaves out what the scan excludes, as it does these.
        var denied = Set<String>()
        for pattern in GeneralCacheScanner.patterns { _ = GeneralCacheScanner.expand(pattern, home: box.root, denied: &denied) }
        #expect(denied.isEmpty)
        // Nor does a person's rule that names one, readable again here so nothing else keeps it out.
        let ruled = "Library/Application Support/Music", other = "Library/Application Support"
        chmod(box.root.appending(path: ruled).path, 0o755)
        let found = GeneralCacheScanner.classify(home: box.root, userRules: [ruled]).map(\.relative)
        #expect(found.contains(other + "/Tool/data.bin") && !found.contains { $0.hasPrefix(ruled) })
        #expect(GeneralCacheScanner.isExcluded(ruled + "/inside", home: box.root, claimed: []))
        // Nor one that names the folder above it: what that holds cannot be told without looking into the store.
        #expect(GitBoundary.state(of: box.root.appending(path: other), home: box.root) == .unknown)
        #expect(!GeneralCacheScanner.classify(home: box.root, userRules: [other]).map(\.relative).contains(other))
        // Told by the path, before anything in the store is asked for.
        try box.folder(ruled + "/inside/.git")
        #expect(GitBoundary.state(of: box.root.appending(path: ruled + "/inside"), home: box.root) == .unknown)
        // Nor the walks that judge a folder: one that holds a store is kept for it, and only named.
        let cache = "Library/Application Support/Vendor/Cache"
        try box.file(cache + "/Old.musiclibrary/data.bin", bytes: 10_000)
        let facts = TreeWalk.inspect(box.root.appending(path: cache))
        #expect(facts.alarm == "Old.musiclibrary" && !facts.isComplete && facts.files == 0)
        #expect(!TreeWalk.inspect(box.root.appending(path: ruled)).isComplete)
        _ = try box.link(cache + "/linked", to: box.root.appending(path: ruled))
        #expect(CacheRules.listing(home: box.root, relative: cache).inside == "Old.musiclibrary/, linked/")
        let deeper = ExplorerProbes.listDeeper(box.root.appending(path: cache))
        #expect(deeper.contains("Old.musiclibrary/") && !deeper.contains("data.bin"))
        #expect(ExplorerProbes.measure(box.root.appending(path: cache)).hasPrefix("1 files"), "the link, and nothing in the store")
        try box.file("Library/Caches/Old.tvlibrary/data.bin", bytes: 2_000_000)
        let context = ScanContext(home: box.root, now: .now, openFiles: OpenFiles.capture(), runningBundleIDs: [], installedBundleIDs: [])
        #expect(!AppCacheScanner.scan(context).contains { $0.name == "Old.tvlibrary" })
        // And in a person's own folders.
        for name in ["package.json", "node_modules/x.js"] { try box.file("work/com.apple.Music/" + name, bytes: 10) }
        #expect(MediaWalk.inspect(box.root.appending(path: "work")).alarm == "com.apple.Music")
        #expect(ProjectDiscovery.walk(home: box.root).nodeModules.isEmpty)
    }

    /// A cache folder may be a link into a store under another name. Everything here can be read, so what a listing says
    /// shows whether it looked.
    @Test func aLinkIntoAStoreIsNotOpened() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let store = "Library/Caches/com.apple.Music", link = "Library/Caches/com.example.tool", inside = link + "/deep"
        for name in ["data.bin", "sessions/s.bin", "deep/x.mov"] { try box.file(store + "/" + name, bytes: 10_000) }
        _ = try box.link(link, to: box.root.appending(path: store))
        for path in [link, inside] {
            let url = box.root.appending(path: path)
            #expect(CacheRules.listing(home: box.root, relative: path).inside == "(unreadable)")
            #expect(CacheRules.stateName(of: url, listing: "") == nil)
            #expect(ExplorerProbes.listDeeper(url) == "unreadable")
            #expect(GeneralCacheScanner.expand(path + "/*", home: box.root).isEmpty)
            #expect(!TreeWalk.inspect(url).isComplete && TreeWalk.inspect(url).files == 0)
            let media = MediaWalk.inspect(url)
            #expect(media.files == 0 && (media.alarm != nil || !media.isComplete))
        }
        #expect(CacheRules.listing(home: box.root, relative: inside).beside == "(unreadable)")
        #expect(ExplorerProbes.measure(box.root.appending(path: link)).hasPrefix("1 files"), "the link itself")
        #expect(ExplorerProbes.measure(box.root.appending(path: inside)) == "unreadable")
        // Nor what the AI screens and the other scanners list: a tool's folder may be such a link too.
        try box.file(store + "/deep/a.jsonl")
        #expect(SessionLog(root: inside, fileExtension: "jsonl", layout: .anywhere).stats(home: box.root, now: .now).logs == 0)
        #expect(FolderScanner.size(of: box.root.appending(path: link)).files == 0)
        #expect(FolderScanner.size(of: box.root.appending(path: inside)).files == 0)
        #expect(ScanSupport.children(of: box.root.appending(path: inside)) == nil)
        #expect(AISessions.read(box.root.appending(path: link).path) == nil)
        _ = try box.link("other", to: box.folder("elsewhere"))
        #expect(AISessions.read(box.root.appending(path: "other").path)?.isEmpty == true, "a link elsewhere is followed as before")
        // The same folder under a name of its own is looked into.
        let own = "Library/Caches/com.example.own", url = box.root.appending(path: own)
        for name in ["data.bin", "sessions/s.bin"] { try box.file(own + "/" + name, bytes: 10_000) }
        #expect(CacheRules.listing(home: box.root, relative: own).inside.contains("data.bin"))
        #expect(CacheRules.stateName(of: url, listing: "") == "sessions")
        #expect(ExplorerProbes.listDeeper(url).contains("data.bin") && ExplorerProbes.measure(url).hasPrefix("2 files"))
        #expect(GeneralCacheScanner.expand(own + "/*", home: box.root).count == 2 && TreeWalk.inspect(url).files == 2)
    }

    @Test func linksAreNotFollowedAndALateMapIsALowerBound() throws {
        let box = try Sandbox()
        defer { box.remove() }
        // Several of each, so some files come after a link in whatever order the folder is read.
        let own = try ["a", "g", "m", "own", "z"].map { try box.file("dev/in/\($0).bin", bytes: 100_000) }
        let away = try box.folder("away")
        try box.file("away/big.bin", bytes: 3_000_000)
        _ = try box.link("dev/linked", to: away)
        for name in ["b", "k", "linked", "t"] { _ = try box.link("dev/in/" + name, to: away) }
        #expect(Self.node(Self.measure(box), "dev")?.bytes == Self.allocated(own))
        let late = Self.measure(box, until: .now - .seconds(1))
        #expect(late.lowerBound)
    }

    @Test func eachOfferedFileIsCountedOnceUnderItsFolder() {
        func row(_ id: String, _ paths: [String], bytes: Int64, selectable: Bool = true) -> CleanupCandidate {
            var evidence = Evidence(verified: true, inUse: false, regenerable: true)
            if !selectable { evidence.protectedReason = "kept" }
            return CleanupCandidate(id: id, name: id, detail: "", symbol: "doc", bytes: bytes, evidence: evidence,
                                    targets: paths.map { CleanupTarget(path: URL(fileURLWithPath: $0), root: URL(fileURLWithPath: "/h"), identity: nil, action: .removeItem) })
        }
        let node = SpaceMap.Node(url: URL(fileURLWithPath: "/h/dev"))
        let rows = [
            row("outer", ["/h/dev/app/build"], bytes: 100),
            row("inner", ["/h/dev/app/build/Sim.app"], bytes: 40),
            row("split", ["/h/dev/x", "/h/other/y"], bytes: 7),
            row("kept", ["/h/dev/kept"], bytes: 9, selectable: false),
            row("near", ["/h/devtools/z"], bytes: 5),
        ]
        #expect(SpaceMap.offered(under: node, rows) == 100)
    }

    @Test func theSummaryShowsBothCountsWithoutSubtracting() {
        var map = SpaceMap(measuredAt: .now)
        map.roots = [SpaceMap.Node(url: URL(fileURLWithPath: "/h/dev"), bytes: 125_000_000_000)]
        #expect(SpaceMapCard.summary(map, used: 548_000_000_000) == "디스크 사용 중 548 GB · 지도에 담긴 크기 125 GB")
        map.roots[0].lowerBound = true
        #expect(SpaceMapCard.summary(map, used: nil) == "지도에 담긴 크기 ≥ 125 GB · 시간이 다 돼 일부만 담았습니다")
    }

    /// The private places are told without case: a lowercase `documents` is the same protected folder.
    @Test func privatePlacesAreToldWithoutCase() {
        #expect(SpaceMap.skippedTop.contains("documents"))
        #expect(SpaceMap.isPrivateSupport("addressbook") && SpaceMap.isPrivateSupport("COM.APPLE.x"))
        #expect(SpaceMap.isGuarded(URL(fileURLWithPath: "/h/library/containers")))
        #expect(SpaceMap.isGuarded(URL(fileURLWithPath: "/h/pics/Old.PHOTOSLIBRARY")))
    }
}
