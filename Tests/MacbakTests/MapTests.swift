import Darwin
import Foundation
import SwiftUI
import Testing
@testable import Macbak

/// The disk and memory maps: deep sizes that add up, the rows a folder's tile offers, ticks changed only through the
/// board's own rules, and a memory map whose parts make the memory installed.
@Suite(.timeLimit(.minutes(1))) struct MapTests {
    static func row(_ id: String, _ path: String, bytes: Int64 = 100, ready: Bool = true) -> CleanupCandidate {
        var evidence = Evidence(verified: true, inUse: false, regenerable: true)
        if !ready { evidence.userData = true }
        var row = CleanupCandidate(id: id, name: id, detail: "", symbol: "doc", bytes: bytes, evidence: evidence,
                                   targets: [CleanupTarget(path: URL(fileURLWithPath: path), root: URL(fileURLWithPath: "/h"), identity: nil, action: .removeItem)])
        row.manualOnly = !ready
        return row
    }

    static func allocated(_ urls: [URL]) -> Int64 {
        urls.reduce(0) { total, url in
            var info = stat()
            return total + (lstat(url.path, &info) == 0 ? Int64(info.st_blocks) * 512 : 0)
        }
    }

    // MARK: Deep sizes

    /// A folder's tiles add up to it: its folders, and its own files as one tile.
    @Test func aFoldersTilesAddUpToItIncludingItsOwnFiles() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let own = try box.file("dev/app/readme.bin", bytes: 200_000)
        let deep = [try box.file("dev/app/src/a.bin", bytes: 300_000), try box.file("dev/app/src/x/y/z/deep.bin", bytes: 500_000)]
        let node = SpaceMap.tree(of: box.root.appending(path: "dev/app"), depth: SpaceMap.depth, until: .now + .seconds(30))
        #expect(node.bytes == Self.allocated([own] + deep))
        #expect(node.children.reduce(0) { $0 + $1.bytes } == node.bytes)
        let files = try #require(node.children.first { $0.directFiles })
        #expect(files.bytes == Self.allocated([own]) && files.name == "이 폴더의 파일" && !files.isPlace)
        let src = try #require(node.children.first { $0.url.lastPathComponent == "src" })
        #expect(src.bytes == Self.allocated(deep))
    }

    @Test func anUnreadableFolderIsSkippedAndMakesItALowerBound() throws {
        let box = try Sandbox()
        let locked = try box.folder("dev/app/locked")
        try box.file("dev/app/locked/inside.bin", bytes: 10_000)
        try box.file("dev/app/open.bin", bytes: 10_000)
        #expect(chmod(locked.path, 0o000) == 0)
        defer {
            chmod(locked.path, 0o755)
            box.remove()
        }
        let node = SpaceMap.tree(of: box.root.appending(path: "dev/app"), depth: SpaceMap.depth, until: .now + .seconds(30))
        #expect(node.lowerBound)
        #expect(node.bytes >= Self.allocated([box.root.appending(path: "dev/app/open.bin")]))
    }

    @Test func smallFoldersFoldIntoOneTileThatKeepsTheirSize() {
        let parent = URL(fileURLWithPath: "/h/dev")
        let children = [SpaceMap.Node(url: parent.appending(path: "big"), bytes: 900_000_000)]
            + (0..<5).map { SpaceMap.Node(url: parent.appending(path: "s\($0)"), bytes: 1_000) }
        let folded = SpaceMap.folded(children, parent: parent, parentBytes: 900_005_000)
        #expect(folded.count == 2)
        let rest = folded.last
        #expect(rest?.isRest == true && rest?.restCount == 5 && rest?.bytes == 5_000 && rest?.isPlace == false)
        #expect(folded.reduce(0) { $0 + $1.bytes } == 900_005_000)
    }

    // MARK: Rows under a tile

    @Test func aTileOffersTheRowsUnderItEachFileOnce() {
        let rows = [Self.row("outer", "/h/dev/app/build", bytes: 100), Self.row("inner", "/h/dev/app/build/Sim.app", bytes: 40),
                    Self.row("beside", "/h/devtools/x", bytes: 5), Self.row("exact", "/h/dev", bytes: 7)]
        var kept = Self.row("kept", "/h/dev/keep", bytes: 9)
        kept = kept.with(evidence: { var e = kept.evidence; e.protectedReason = "kept"; return e }(), aiEvidence: nil)
        let index = CandidateIndex(rows + [kept])
        #expect(index.rows(under: URL(fileURLWithPath: "/h/dev/app")).map(\.id) == ["outer"])
        #expect(index.rows(under: URL(fileURLWithPath: "/h/dev")).map(\.id) == ["exact"], "a row over the whole folder holds the others")
        #expect(index.kept(under: URL(fileURLWithPath: "/h/dev")).map(\.id) == ["kept"])
        #expect(index.rows(under: URL(fileURLWithPath: "/h/dev/app/build/Sim.app")).map(\.id) == ["inner"])
    }

    // MARK: Ticks

    @Test func ticksGoOnlyToRowsThatMayBeTickedAndNeverAcrossAnother() {
        let outer = Self.row("outer", "/h/dev/app/build"), inner = Self.row("inner", "/h/dev/app/build/Sim.app")
        var kept = Self.row("kept", "/h/dev/keep")
        kept = kept.with(evidence: { var e = kept.evidence; e.protectedReason = "kept"; return e }(), aiEvidence: nil)
        let current = [outer, inner, kept]
        let first = CleanupBoard<EmptyView>.chosen([outer, kept], on: true, selected: [], current: current)
        #expect(first.selected == ["outer"])
        #expect(first.refused["kept"] != nil)
        let second = CleanupBoard<EmptyView>.chosen([inner], on: true, selected: first.selected, current: current)
        #expect(second.selected == ["outer"] && second.refused["inner"] == "고른 다른 항목과 경로가 겹칩니다")
        #expect(CleanupBoard<EmptyView>.chosen([outer], on: false, selected: ["outer"], current: current).selected.isEmpty)
        let gone = CleanupBoard<EmptyView>.chosen([Self.row("gone", "/h/x")], on: true, selected: [], current: current)
        #expect(gone.selected.isEmpty && gone.refused["gone"] != nil, "a row no longer listed is not ticked")
    }

    @Test func aTickWhoseRowAScanChangedIsFound() {
        let before = Self.row("media", "/h/dev/shots")
        var after = before
        after.targets = [CleanupTarget(path: URL(fileURLWithPath: "/h/dev/shots"), root: URL(fileURLWithPath: "/h/dev/shots"), identity: nil,
                                       action: .removeFiles([]))]
        let ticked = ["media": before.targets]
        #expect(CleanupBoard<EmptyView>.changedSinceTicked([before], ticked: ticked).isEmpty)
        #expect(CleanupBoard<EmptyView>.changedSinceTicked([after], ticked: ticked).map(\.id) == ["media"])
        #expect(CleanupBoard<EmptyView>.changedSinceTicked([after], ticked: [:]).isEmpty, "a row ticked to begin with is the scan's own")
    }

    /// A row shown before a scan changed its files, or one whose id two rows share, is refused rather than ticked unseen.
    @Test func aRowIsTickedOnlyAsItWasShown() {
        let shown = Self.row("media", "/h/dev/shots")
        var now = shown
        now.targets = [CleanupTarget(path: URL(fileURLWithPath: "/h/dev/shots"), root: URL(fileURLWithPath: "/h/dev/shots"), identity: nil,
                                     action: .removeFiles([]))]
        let stale = CleanupBoard<EmptyView>.chosen([shown], on: true, selected: [], current: [now])
        #expect(stale.selected.isEmpty && stale.refused["media"] != nil)
        #expect(CleanupBoard<EmptyView>.chosen([now], on: true, selected: [], current: [now]).selected == ["media"])
        let twin = Self.row("media", "/h/Dev/shots")
        let shared = CleanupBoard<EmptyView>.chosen([shown], on: true, selected: [], current: [shown, twin])
        #expect(shared.selected.isEmpty && shared.refused["media"] != nil)
    }

    /// Two rows sharing an id are never ticked by themselves, and a row a person unticked stays unticked when its twin goes.
    @Test func rowsSharingAnIdAreNotTicked() {
        let one = Self.row("cache", "/h/Cache"), two = Self.row("cache", "/h/cache"), alone = Self.row("other", "/h/other")
        #expect(CleanupBoard<EmptyView>.shared([one, two, alone]) == ["cache"])
        let before = CleanupBoard<EmptyView>.preselected([one, alone])
        let withTwin = CleanupBoard<EmptyView>.reselect(["other"], preselectedBefore: before, rows: [one, two, alone])
        #expect(withTwin == ["other"])
        let twinGone = CleanupBoard<EmptyView>.reselect(withTwin, preselectedBefore: CleanupBoard<EmptyView>.preselected([one, two, alone]), rows: [one, alone])
        #expect(twinGone == ["other"], "the unticked row is not ticked again")
        #expect(CleanupBoard<EmptyView>.kept(["cache", "other"], idsBefore: ["cache", "other"], rows: [one, two, alone]) == ["other"])
    }

    // MARK: Memory

    @Test func programsAreLargestFirstAndTheRestFolded() {
        let apps = (1...40).map { AppMemory(id: pid_t($0), name: "App\($0)", icon: nil, footprint: UInt64($0) * 1_000) }
        let programs = MemoryMap.programs(apps: apps, simulators: [], machines: [])
        #expect(programs.first?.name == "App40")
        let tiles = MemoryMap.tiles(programs, keep: 30)
        #expect(tiles.count == 31 && tiles.last?.name == "그 밖 10개")
        #expect(tiles.reduce(0) { $0 + $1.value } == programs.reduce(0) { $0 + Double($1.bytes) })
    }

    @Test func aMachineAnAppHoldsCountsOnce() {
        var app = AppMemory(id: 10, name: "VM Host", icon: nil, footprint: 1_000)
        app.helperPIDs = [77]
        app.helpers = 8_000
        let machine = DevMachine(pid: 77, kind: .qemu, owner: "VM Host", footprint: 8_000)
        let programs = MemoryMap.programs(apps: [app], simulators: [], machines: [machine])
        #expect(programs.map(\.id) == ["app.10"])
        #expect(programs.first?.bytes == 9_000)
    }

    @Test func aFoldersOwnFilesAreNeverFoldedAway() {
        let parent = URL(fileURLWithPath: "/h/big")
        let children = [SpaceMap.Node(url: parent.appending(path: "huge"), bytes: 10_000_000_000)]
            + (0..<3).map { SpaceMap.Node(url: parent.appending(path: "s\($0)"), bytes: 1_000) }
        let folded = SpaceMap.folded(children, parent: parent, parentBytes: 10_030_003_000, ownFiles: 30_000_000)
        #expect(folded.contains { $0.directFiles && $0.bytes == 30_000_000 })
        #expect(folded.contains { $0.isRest && $0.restCount == 3 })
        #expect(folded.reduce(0) { $0 + $1.bytes } == 10_030_003_000)
    }

    @Test func aFolderNotReadBelowMakesEveryFolderAboveALowerBound() throws {
        let box = try Sandbox()
        let locked = try box.folder("dev/app/src/locked")
        try box.file("dev/app/src/locked/x.bin", bytes: 1_000)
        try box.file("dev/app/src/ok.bin", bytes: 1_000)
        #expect(chmod(locked.path, 0o000) == 0)
        defer {
            chmod(locked.path, 0o755)
            box.remove()
        }
        let node = SpaceMap.tree(of: box.root.appending(path: "dev/app"), depth: SpaceMap.depth, until: .now + .seconds(30))
        let src = try #require(node.children.first { $0.url.lastPathComponent == "src" })
        #expect(src.lowerBound && node.lowerBound)
    }
}
