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
