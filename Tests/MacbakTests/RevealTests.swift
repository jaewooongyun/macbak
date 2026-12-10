import Foundation
import Testing
@testable import Macbak

/// A row's path opens in Finder: a folder to look through, while an app bundle or a file is only selected, never run.
@Suite(.timeLimit(.minutes(1))) struct RevealTests {
    static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "reveal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aPlainFolderOpensAndABundleOrFileIsOnlySelected() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let shots = root.appending(path: "shots")
        let app = root.appending(path: "Demo.app")
        let file = root.appending(path: "build.apk")
        let link = root.appending(path: "linked")
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: app.appending(path: "Info.plist"))
        try Data("x".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: shots)
        #expect(Reveal.action(for: shots, opensFolder: true) == .open, "a folder of captures opens to be looked through")
        #expect(Reveal.action(for: shots, opensFolder: false) == .select, "any other folder is selected: Finder may write .DS_Store into one it opens")
        #expect(Reveal.action(for: app, opensFolder: true) == .select, "opening an .app would launch it")
        #expect(Reveal.action(for: file, opensFolder: true) == .select, "opening a file would start its program")
        #expect(Reveal.action(for: link, opensFolder: true) == .select)
        #expect(Reveal.action(for: root.appending(path: "gone"), opensFolder: true) == .select)
    }

    @Test func theLocationIsTheRowsFolderThenItsOneTargetThenTheTargetsFolder() {
        let a = URL(fileURLWithPath: "/x/cache/a"), b = URL(fileURLWithPath: "/x/cache/b"), cache = URL(fileURLWithPath: "/x/cache")
        func target(_ url: URL) -> CleanupTarget { CleanupTarget(path: url, root: cache, identity: nil, action: .removeItem) }
        let checked = Evidence(verified: true, inUse: false, regenerable: true)
        var row = CleanupCandidate(id: "general.x", name: "x", detail: "", symbol: "folder", bytes: 1, evidence: checked, targets: [target(a)])
        #expect(row.location == a)
        row.targets = [target(a), target(b)]
        #expect(row.location == cache)
        row.place = URL(fileURLWithPath: "/x/stands-for")
        #expect(row.location == URL(fileURLWithPath: "/x/stands-for"))
        #expect(row.with(evidence: checked, aiEvidence: nil).location == URL(fileURLWithPath: "/x/stands-for"), "kept when the model looks")
        var none = CleanupCandidate(id: "jobs.x", name: "x", detail: "", symbol: "folder", bytes: 1, evidence: checked)
        #expect(none.location == nil)
        none.guards.watchPaths = [cache]
        #expect(none.location == cache)
    }

    @Test func theDetailsPathSegmentBecomesTheLink() {
        #expect(DetailWithPath.split("~/dev/a.app · 3일 전 사용", path: "~/dev/a.app")! == ("", " · 3일 전 사용"))
        #expect(DetailWithPath.split("앱 캐시 · ~/Library/Caches/x · 오늘 사용", path: "~/Library/Caches/x")! == ("앱 캐시 · ", " · 오늘 사용"))
        #expect(DetailWithPath.split("~/dev/a", path: "~/dev/a")! == ("", ""))
        #expect(DetailWithPath.split("~/dev/ab · 1일", path: "~/dev/a") == nil, "a longer path is not the row's")
    }
}
