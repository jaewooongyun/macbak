import Foundation
import os
import Testing
@testable import Macbak

/// A cache folder a person handed over by a rule, held open by a program left running: once every program seen holding it
/// has quit, it may go whole though it changed lately; a program running again, or a document put there, keeps it.
@Suite(.timeLimit(.minutes(1))) struct QuitThenPickTests {
    static let deep = RuleListingTests.deep
    static var id: String { UserRulesTests.id(deep) }

    /// A rule folder changed an hour ago: kept for recent use unless the lift applies.
    static func home() throws -> Sandbox {
        let box = try Sandbox()
        try box.file(deep + "/a1b2c3", bytes: 1_500_000, modified: Date.now.addingTimeInterval(-3_600))
        try box.file(deep + "/d4e5f6", bytes: 1_500_000, modified: Date.now.addingTimeInterval(-3_600))
        return box
    }

    static func row(_ box: Sandbox, open: [String] = [], held: [String: [String]] = [:], running: Set<String>?) -> CleanupCandidate? {
        var context = ScanContext(home: box.root, now: .now, openFiles: OpenFiles.parse(lsofOutput(open)), runningBundleIDs: [],
                                  installedBundleIDs: [])
        context.userRules = [deep]
        context.heldBefore = held
        context.runningNames = running
        return GeneralCacheScanner.scan(context).first { $0.id == id }
    }

    @Test func lsofPidsAreKeptBesideTheirPaths() throws {
        let open = try #require(OpenFiles.parse(HolderTests.output([(41, "Indexer", ["/a/b/x"]), (42, nil, ["/a/b/y"]), (43, "Other", ["/c"])]),
                                                ownPID: 99))
        #expect(open.holderPIDs(under: "/a/b") == [41, 42])
        #expect(open.holders(under: "/a/b") == ["Indexer"])
        #expect(open.holders(under: "/a/b", keepUnnamed: true) == ["Indexer", OpenFiles.unnamed])
    }

    @Test func aRuleFolderStaysKeptForRecentUseWithoutAQuitHolder() throws {
        let box = try Self.home()
        defer { box.remove() }
        let row = try #require(Self.row(box, running: ["zsh"]))
        #expect(row.verdict.reason == "최근에 썼습니다.")
        #expect(row.guards.processNames.isEmpty)
    }

    @Test func onceEveryHolderHasQuitTheFolderGoesWhole() throws {
        let box = try Self.home()
        defer { box.remove() }
        let row = try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: ["zsh", "Finder"]))
        #expect(row.isSelectable, "\(row.verdict.reason)")
        #expect(row.manualOnly && !row.isPreselected)
        #expect(row.guards.processNames == ["MyTool"])
        #expect(row.detail.contains("MyTool을(를) 끈 뒤라"))
    }

    @Test func aHolderStillRunningAnUnnamedOneOrAnUnreadListKeepsIt() throws {
        let box = try Self.home()
        defer { box.remove() }
        #expect(try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: ["MyTool"])).verdict.reason == "최근에 썼습니다.")
        #expect(try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: nil)).verdict.reason == "최근에 썼습니다.")
        #expect(try #require(Self.row(box, held: [Self.id: ["MyTool", OpenFiles.unnamed]], running: [])).verdict.reason == "최근에 썼습니다.")
    }

    @Test func aDocumentPutThereKeepsTheRecency() throws {
        let box = try Self.home()
        defer { box.remove() }
        try box.file(Self.deep + "/notes/plan.pdf", bytes: 2_000, modified: Date.now.addingTimeInterval(-600))
        let row = try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: []))
        #expect(!row.isSelectable, "a person's file put there lately must keep the folder")
    }

    @Test(arguments: ["deep/inner/todo.md", "patch.c", "deep/include/api.h"])
    func aNoteOrSourceFileKeepsTheRecencyToo(_ path: String) throws {
        let box = try Self.home()
        defer { box.remove() }
        try box.file(Self.deep + "/" + path, bytes: 200, modified: Date.now.addingTimeInterval(-600))
        #expect(!(try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: []))).isSelectable)
    }

    /// A note put into one of its folders after the scan: the executor walks each target of the lifted row again before it
    /// goes and keeps it. (A file put beside the targets is not one of them and is never touched.)
    @Test func theExecutorKeepsALiftedFolderThatGotANote() async throws {
        let box = try Self.home()
        defer { box.remove() }
        try box.file(Self.deep + "/sub/deep/e7f8a9", bytes: 1_500_000, modified: Date.now.addingTimeInterval(-3_600))
        var scanned = try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: []))
        scanned.scannedAt = .now
        let row = scanned
        let ages = row.ages
        let folder = URL(fileURLWithPath: RuleListingTests.folder(box, Self.deep))
        // Deeper than the target's own entries, so its identity stays the same and only the walk can see it.
        try box.file(Self.deep + "/sub/deep/notes.txt", bytes: 100)
        let executor = fixtureExecutor(roots: [folder], audit: box.root.appending(path: "audit.log")) {
            $0.home = box.root
            $0.currentAges = { ages }
            $0.runningProcessNames = { [] }
        }
        let report = await executor.run([row]) { _ in }
        #expect("\(String(describing: report.items.first?.outcome))".contains("notes.txt"), "\(String(describing: report.items.first?.outcome))")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "sub/deep/notes.txt").path))
    }

    @Test func aFolderStillOpenIsKeptAndItsHoldersAreRemembered() throws {
        let box = try Self.home()
        defer { box.remove() }
        let path = box.root.appending(path: Self.deep + "/a1b2c3").path(percentEncoded: false)
        let snapshot = OpenFiles.parse(HolderTests.output([(77, "MyTool", [path])]), ownPID: 99)
        var context = ScanContext(home: box.root, now: .now, openFiles: snapshot, runningBundleIDs: [], installedBundleIDs: [])
        context.userRules = [Self.deep]
        context.runningNames = ["MyTool"]
        let row = try #require(GeneralCacheScanner.scan(context).first { $0.id == Self.id })
        #expect(row.verdict.reason == Evidence.inUseReason)
        #expect(row.holderPIDs == [77])
        #expect(CleanupCoordinator.held([row], before: [:]) == [Self.id: ["MyTool"]])
        #expect(CleanupCoordinator.held([row], before: [Self.id: ["Old"]]) == [Self.id: ["MyTool", "Old"]])
    }

    /// The executor asks again before the first target: the program may start between the row's check and the deletion.
    @Test func theExecutorRefusesWhenAQuitHolderRunsAgain() async throws {
        let box = try Self.home()
        defer { box.remove() }
        var scanned = try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: []))
        scanned.scannedAt = .now
        let row = scanned
        let ages = row.ages
        let folder = URL(fileURLWithPath: RuleListingTests.folder(box, Self.deep))
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let executor = fixtureExecutor(roots: [folder], audit: box.root.appending(path: "audit.log")) {
            $0.home = box.root
            $0.currentAges = { ages }
            // Off at the row's up-front check, on again by the first target.
            $0.runningProcessNames = { calls.withLock { $0 += 1; return $0 } == 1 ? [] : ["MyTool"] }
        }
        let report = await executor.run([row]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.failed("MyTool이(가) 다시 켜져 있습니다"), "\(String(describing: report.items.first?.outcome))")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).count == 2)
    }

    @Test func theExecutorDeletesTheLiftedFolderWhileTheHolderStaysOff() async throws {
        let box = try Self.home()
        defer { box.remove() }
        var scanned = try #require(Self.row(box, held: [Self.id: ["MyTool"]], running: []))
        scanned.scannedAt = .now
        let row = scanned
        let ages = row.ages
        let folder = URL(fileURLWithPath: RuleListingTests.folder(box, Self.deep))
        let executor = fixtureExecutor(roots: [folder], audit: box.root.appending(path: "audit.log")) {
            $0.home = box.root
            $0.currentAges = { ages }
            $0.runningProcessNames = { ["zsh"] }
        }
        let report = await executor.run([row]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.deleted, "\(String(describing: report.items.first?.outcome))")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
    }

    @Test func aProcessListCutShortOrWithAnUnreadOwnProcessIsNotTrusted() {
        let me = getuid()
        var snapshot = ProcessSnapshot(entries: [1: .init(pid: 1, uid: me, name: "zsh"), 2: .init(pid: 2, uid: 0)], taken: .now)
        #expect(snapshot.names(uid: me) == ["zsh"], "another account's process without a name does not matter")
        snapshot.entries[3] = .init(pid: 3, uid: me)
        #expect(snapshot.names(uid: me) == nil)
        snapshot.entries[3] = nil
        snapshot.truncated = true
        #expect(snapshot.names(uid: me) == nil)
    }
}
