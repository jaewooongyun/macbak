import Foundation
import Testing
@testable import Macbak

/// A coding tool that keeps a git work tree per task in its own support folder: the build outputs in those work trees are
/// found by the expanded scan like a project's under the home, judged by the same grants, and really deleted — wherever
/// the tool's own workspace lives, and without naming any tool.
@Suite(.timeLimit(.minutes(1))) struct SupportWorkTreeTests {
    static let tree = "Library/Application Support/Some Tool/development/dev_01/worktrees/app"

    /// A task's work tree with a Gradle module whose `build` git ignores, and an Xcode build made with
    /// `-derivedDataPath build/tool`, all five days old.
    @discardableResult
    static func workTree(_ box: Sandbox, _ path: String = tree) throws -> URL {
        let repo = try box.folder(path)
        try TargetGrantTests.git(["init", "-q"], in: repo)
        try "build/\n.gradle/\n".write(to: repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try box.file(path + "/mobile/build.gradle")
        try box.file(path + "/mobile/build/outputs/blob", bytes: 2_000_000, modified: daysAgo(5))
        try ProjectDiscoveryTests.derivedData(box, path + "/build/tool", age: 5)
        return repo
    }

    @Test func workTreesInAnAppsSupportFolderAreFound() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let repo = try Self.workTree(box)
        #expect(ProjectDiscovery.supportWorkTrees(home: box.root).trees.map(\.path) == [repo.path])
        let found = ProjectDiscovery.walk(home: box.root)
        #expect(found.derivedData.map { ProjectDiscovery.key($0) } == [ProjectDiscovery.key(repo.appending(path: "build/tool"))])
        #expect(found.artifacts.map { ProjectDiscovery.key($0.folder) } == [ProjectDiscovery.key(repo.appending(path: "mobile/build"))])
    }

    @Test func privateStoresHiddenFoldersAndDeepTreesAreNotSearched() throws {
        let box = try Sandbox()
        defer { box.remove() }
        for path in ["Library/Application Support/AddressBook/x", "Library/Application Support/com.apple.tool/x",
                     "Library/Application Support/Music/x",
                     "Library/Application Support/Tool/.hidden/x", "Library/Application Support/Tool/a/b/c/d/e/f/x"] {
            try box.file(path + "/.git/HEAD")
        }
        #expect(ProjectDiscovery.supportWorkTrees(home: box.root).trees.isEmpty)
    }

    /// The outputs are judged by their grants where they are, inside `~/Library`, and go; the work tree's own files stay.
    @Test func theirOutputsAreChoicesAndAreDeleted() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let repo = try Self.workTree(box)
        let found = ProjectDiscovery.walk(home: box.root)
        let context = ProjectDiscoveryTests.context(box.root)
        let rows = ProjectOutputScanner.artifactRows(found.artifacts, context: context)
            + ProjectOutputScanner.rows(found.derivedData, context: context, lending: .init(), reprove: false)
        #expect(rows.count == 2)
        for row in rows { #expect(row.isSelectable && !row.isShallow && !row.isPreselected, "\(row.name): \(row.verdict.reason)") }
        let executor = fixtureExecutor(roots: [], audit: box.root.appending(path: "audit.log")) { $0.home = box.root }
        let report = await executor.run(rows.map { var row = $0; row.scannedAt = .now; return row }) { _ in }
        #expect(report.items.allSatisfy { $0.outcome == .deleted }, "\(report.items.map(\.outcome))")
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: "mobile/build").path))
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: "build/tool").path))
        #expect(FileManager.default.fileExists(atPath: repo.appending(path: "mobile/build.gradle").path))
    }

    /// A build cache inside a work tree that git does not ignore whole (a tracked file in it) is the person's.
    @Test func aBuildCacheGitTracksIsKept() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let repo = try Self.workTree(box)
        try box.file(Self.tree + "/build/tool/Build/Seed.swift", modified: daysAgo(5))
        try TargetGrantTests.git(["add", "-f", "build/tool/Build/Seed.swift"], in: repo)
        let found = ProjectDiscovery.walk(home: box.root)
        let row = try #require(ProjectOutputScanner.rows(found.derivedData, context: ProjectDiscoveryTests.context(box.root), lending: .init(),
                                                         reprove: false).first)
        #expect(row.verdict.reason == "git이 무시하는 폴더가 아닙니다")
    }

    /// The tool at work on the task holds its source open, not its outputs: the outputs stay too.
    @Test func aSourceFileOpenInTheWorkTreeKeepsItsOutputs() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let repo = try Self.workTree(box)
        try box.file(Self.tree + "/mobile/src/Main.kt")
        let found = ProjectDiscovery.walk(home: box.root)
        let context = ProjectDiscoveryTests.context(box.root, open: [repo.appending(path: "mobile/src/Main.kt").path])
        let row = try #require(ProjectOutputScanner.artifactRows(found.artifacts, context: context).first)
        #expect(row.verdict.reason == "작업 트리에서 쓰는 파일이 있습니다")
    }

    @Test func aSearchCutShortSaysSo() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Self.workTree(box)
        #expect(ProjectDiscovery.supportWorkTrees(home: box.root, limit: 2).cut)
        #expect(ProjectDiscovery.supportWorkTrees(home: box.root, until: .now - .seconds(1)).cut)
        #expect(!ProjectDiscovery.supportWorkTrees(home: box.root).cut)
    }

    /// A task the tool is working on holds files open in its work tree: its outputs stay.
    @Test func anOpenWorkTreeKeepsItsBuildCache() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let repo = try Self.workTree(box)
        let found = ProjectDiscovery.walk(home: box.root)
        let context = ProjectDiscoveryTests.context(box.root, open: [repo.appending(path: "build/tool/Build/blob").path])
        let row = try #require(ProjectOutputScanner.rows(found.derivedData, context: context, lending: .init(), reprove: false).first)
        #expect(!row.isSelectable)
    }
}
