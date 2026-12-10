import Foundation
import Testing
@testable import Macbak

/// Simulator builds and folders of captures left in work folders: found by the expanded walk outside git work trees and
/// the person's places, judged by one function for the scan and the executor, and — when nothing holds them back — really
/// deleted: a build whole, captures file by file, only the files the scan listed.
@Suite(.timeLimit(.minutes(1))) struct LeftoverTests {
    static let old = daysAgo(20)

    /// An app bundle with an `Info.plist` naming `platforms` and an executable starting with a Mach-O magic number.
    @discardableResult
    static func bundle(_ box: Sandbox, _ path: String, platforms: [String]? = ["iPhoneSimulator"], executable: Bool = true,
                       machO: Bool = true, modified: Date = old) throws -> URL {
        var plist: [String: Any] = ["CFBundleExecutable": "App", "CFBundleIdentifier": "com.example.app"]
        if let platforms { plist["CFBundleSupportedPlatforms"] = platforms }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let url = try box.folder(path)
        try data.write(to: url.appending(path: "Info.plist"))
        if executable {
            let head: [UInt8] = machO ? [0xcf, 0xfa, 0xed, 0xfe] : [0x23, 0x21, 0x2f, 0x62]
            try Data(head + [UInt8](repeating: 0, count: 2_000_000)).write(to: url.appending(path: "App"))
        }
        try box.file(path + "/Assets.car", bytes: 300_000, modified: modified)
        for name in ["Info.plist"] + (executable ? ["App"] : []) {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.appending(path: name).path)
        }
        return url
    }

    static func walk(_ box: Sandbox, budget: ProjectDiscovery.Budget = .init()) -> ProjectDiscovery.Result {
        ProjectDiscovery.walk(home: box.root, budget: budget, ignored: { _, _ in [] })
    }

    static func context(_ box: Sandbox, open: [String] = []) -> ScanContext {
        ScanContext(home: box.root, now: .now, openFiles: OpenFiles.parse(lsofOutput(open)), runningBundleIDs: [], installedBundleIDs: [])
    }

    static func names(_ urls: [URL], _ box: Sandbox) -> Set<String> {
        Set(urls.map { String(ProjectDiscovery.key($0).dropFirst(ProjectDiscovery.key(box.root).count + 1)) })
    }

    static func executor(_ box: Sandbox, open: [String] = []) -> CleanupExecutor {
        fixtureExecutor(roots: [], audit: box.root.appending(path: "audit.log"), open: open) { $0.home = box.root }
    }

    static func scanned(_ row: CleanupCandidate) -> CleanupCandidate {
        var row = row
        row.scannedAt = .now
        return row
    }

    // MARK: - Walk

    @Test func onlySimulatorBuildsAreFound() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Self.bundle(box, "dev/a/_build/sim/Sim.app")
        try Self.bundle(box, "dev/a/_build/tv/TV.app", platforms: ["AppleTVSimulator"])
        try Self.bundle(box, "dev/a/device/Device.app", platforms: ["iPhoneOS"])
        try Self.bundle(box, "dev/a/mixed/Mixed.app", platforms: ["iPhoneSimulator", "iPhoneOS"])
        try Self.bundle(box, "dev/a/noplatform/None.app", platforms: nil)
        try Self.bundle(box, "dev/a/noexec/NoExec.app", executable: false)
        try Self.bundle(box, "dev/a/script/Script.app", machO: false)
        try box.file("dev/a/mac/Mac.app/Contents/Info.plist")
        try box.file("dev/a/release/app-release.apk", bytes: 2_000_000, modified: Self.old)
        try Self.bundle(box, "Applications/Installed.app")
        #expect(Self.names(Self.walk(box).appCopies, box) == ["dev/a/_build/sim/sim.app", "dev/a/_build/tv/tv.app"])
    }

    @Test func nothingInsideAGitWorkTreeIsFound() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.folder("dev/repo/.git")
        try Self.bundle(box, "dev/repo/build/Sim.app")
        try box.file("dev/repo/shots/a.png", bytes: 100, modified: Self.old)
        let found = Self.walk(box)
        #expect(found.appCopies.isEmpty)
        #expect(found.mediaFolders.isEmpty)
    }

    @Test func theTopmostFolderOfOnlyCapturesIsFound() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("dev/work/shots/a.png", modified: Self.old)
        try box.file("dev/work/shots/.DS_Store")
        try box.file("dev/work/shots/raw/b.mov", modified: Self.old)
        try box.file("dev/work/notes.md")
        try box.file("dev/mixed/report.json")
        try box.file("dev/mixed/clip.mp4")
        try box.file("dev/mixed/frames/c.png")
        try box.file("dev/photos/IMG_0001.heic")
        try box.folder("dev/empty/inner")
        #expect(Self.names(Self.walk(box).mediaFolders, box) == ["dev/work/shots", "dev/mixed/frames"])
    }

    @Test func aLinkPackageOrUnopenedFolderInsideKeepsAFolderOut() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("dev/linked/a.png")
        _ = try box.link("dev/linked/elsewhere", to: try box.folder("other"))
        try box.file("dev/bundled/a.png")
        try Self.bundle(box, "dev/bundled/Sim.app")
        try box.file("dev/cut/a.png")
        try box.file("dev/cut/later/b.png")
        let found = Self.walk(box)
        #expect(!Self.names(found.mediaFolders, box).contains("dev/linked"))
        #expect(!Self.names(found.mediaFolders, box).contains("dev/bundled"))
        // Cut short after `dev` and one folder below it: `cut/later` is never opened, so `cut` is not known to be captures only.
        let only = try Sandbox()
        defer { only.remove() }
        try only.file("dev/cut/a.png")
        try only.file("dev/cut/later/b.png")
        var budget = ProjectDiscovery.Budget()
        budget.items = 2
        let cut = Self.walk(only, budget: budget)
        #expect(cut.partial)
        #expect(cut.mediaFolders.isEmpty)
    }

    // MARK: - Judgement and deletion

    @Test func aSimulatorBuildIsAChoiceAndIsDeletedWhole() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let app = try Self.bundle(box, "dev/a/_build/sim/Sim.app")
        let found = LeftoverScanner.rows(apps: Self.walk(box).appCopies, media: [], context: Self.context(box))
        let row = try #require(found.rows.first)
        #expect(row.isSelectable && row.manualOnly && !row.isPreselected && !row.isShallow)
        #expect(row.verdict.status == .review && row.verdict.reason == LeftoverScanner.appReason)
        #expect(row.kind == .appCopies && row.location.map(ProjectDiscovery.key) == ProjectDiscovery.key(app))
        let report = await Self.executor(box).run([Self.scanned(row)]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.deleted, "\(String(describing: report.items.first?.outcome))")
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: app.deletingLastPathComponent().path), "only the bundle goes")
    }

    @Test func aRecentBuildIsCountedNotListedAndAnOpenOneIsKept() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Self.bundle(box, "dev/new/Sim.app", modified: daysAgo(2))
        let open = try Self.bundle(box, "dev/open/Sim.app")
        let apps = Self.walk(box).appCopies
        let found = LeftoverScanner.rows(apps: apps, media: [], context: Self.context(box, open: [open.appending(path: "App").path]))
        #expect(found.recent == 1)
        #expect(found.rows.count == 1)
        #expect(found.rows.first?.verdict.reason == "지금 쓰는 파일이 있습니다")
    }

    @Test func aHomeThatIsAGitRepositoryKeepsEverything() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let app = try Self.bundle(box, "dev/a/Sim.app")
        try box.folder(".git")
        let judged = LeftoverScanner.refusal(TargetGrant(kind: .appCopy, path: app), .init(now: .now, ages: CleanupAges(),
            open: OpenFiles.parse(lsofOutput([])), borrowers: [], reprove: false, home: box.root))
        #expect(judged.refusal == LeftoverScanner.homeRepositoryReason)
    }

    @Test func aFolderReachedThroughALinkIsRefusedBeforeItIsRead() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let real = try box.folder("other/shots")
        try box.file("other/shots/a.png", bytes: 100, modified: Self.old)
        try box.folder("dev")
        _ = try box.link("dev/shots", to: real)
        let judged = LeftoverScanner.refusal(TargetGrant(kind: .mediaFolder, path: box.root.appending(path: "dev/shots")),
            .init(now: .now, ages: CleanupAges(), open: OpenFiles.parse(lsofOutput([])), borrowers: [], reprove: false, home: box.root))
        #expect(judged.refusal?.contains("링크") == true, "\(String(describing: judged.refusal))")
        #expect(judged.facts.files == 0, "nothing inside was walked")
    }

    /// Captures go file by file: Finder's `.DS_Store`, written when a person opens the folder to look, stays and does not
    /// stop the run; the folders stay too.
    @Test func capturesAreDeletedFileByFileAfterAPersonLooked() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let a = try box.file("dev/shots/a.png", bytes: 6_000_000, modified: Self.old)
        let b = try box.file("dev/shots/raw/b.mov", bytes: 6_000_000, modified: Self.old)
        let found = LeftoverScanner.rows(apps: [], media: Self.walk(box).mediaFolders, context: Self.context(box))
        let row = try #require(found.rows.first)
        #expect(row.isSelectable && row.manualOnly && row.kind == .media)
        #expect(row.verdict.reason == LeftoverScanner.mediaReason)
        try box.file("dev/shots/.DS_Store")
        let report = await Self.executor(box).run([Self.scanned(row)]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.deleted, "\(String(describing: report.items.first?.outcome))")
        #expect(!FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: b.path))
        #expect(FileManager.default.fileExists(atPath: box.root.appending(path: "dev/shots/.DS_Store").path))
        #expect(FileManager.default.fileExists(atPath: box.root.appending(path: "dev/shots/raw").path))
    }

    @Test func aNoteAddedAfterTheScanKeepsTheCaptures() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let a = try box.file("dev/shots/a.png", bytes: 11_000_000, modified: Self.old)
        let row = try #require(LeftoverScanner.rows(apps: [], media: Self.walk(box).mediaFolders, context: Self.context(box)).rows.first)
        try box.file("dev/shots/raw/notes.md")
        let report = await Self.executor(box).run([Self.scanned(row)]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.skipped("화면·녹화가 아닌 항목이 있습니다: notes.md")
            || report.items.first?.outcome == CleanupExecutor.Outcome.failed("화면·녹화가 아닌 항목이 있습니다: notes.md"),
            "\(String(describing: report.items.first?.outcome))")
        #expect(FileManager.default.fileExists(atPath: a.path))
    }

    @Test func aCaptureChangedAfterTheScanStays() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let a = try box.file("dev/shots/a.png", bytes: 6_000_000, modified: Self.old)
        let b = try box.file("dev/shots/b.png", bytes: 6_000_000, modified: Self.old)
        let row = try #require(LeftoverScanner.rows(apps: [], media: Self.walk(box).mediaFolders, context: Self.context(box)).rows.first)
        // Changed, and dated old again so the folder still passes the age.
        try Data(repeating: 2, count: 6_000_000).write(to: b)
        try FileManager.default.setAttributes([.modificationDate: daysAgo(19)], ofItemAtPath: b.path)
        let report = await Self.executor(box).run([Self.scanned(row)]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.partial(deleted: 1, of: 2), "\(String(describing: report.items.first?.outcome))")
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
    }

    @Test func anEmptyFolderInsideDoesNotKeepTheCapturesOut() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("dev/shots/a.png", bytes: 100, modified: Self.old)
        try box.folder("dev/shots/empty")
        try box.file("dev/notes.md")
        #expect(Self.names(Self.walk(box).mediaFolders, box) == ["dev/shots"])
    }

    @Test func aDocumentInsideABuildKeepsIt() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let app = try Self.bundle(box, "dev/exports/Sim.app")
        try box.file("dev/exports/Sim.app/Review/approval.pdf", bytes: 1_000, modified: Self.old)
        let found = LeftoverScanner.rows(apps: [app], media: [], context: Self.context(box))
        #expect(found.rows.first?.verdict.reason == "앱 묶음 안에 문서가 있습니다: approval.pdf")
    }

    /// A row deleted by a run stays gone: the leftover rows are listed again after every usual scan.
    @MainActor @Test func aDeletedLeftoverDoesNotComeBackAfterTheUsualScan() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Self.bundle(box, "dev/a/_build/sim/Sim.app")
        let coordinator = ProjectDiscoveryTests.coordinator(box.root, counts: .init(), memory: BorrowerMemory(url: box.root.appending(path: "b.json")))
        await coordinator.scanEverything()
        let id = try #require(coordinator.rows(in: .leftovers).first?.id)
        coordinator.forget([id])
        await coordinator.scan()
        #expect(!coordinator.rows(in: .leftovers).contains { $0.id == id })
    }

    @Test func smallFoldersOfCapturesAreNotRows() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("dev/shots/a.png", bytes: 2_000_000, modified: Self.old)
        #expect(LeftoverScanner.rows(apps: [], media: Self.walk(box).mediaFolders, context: Self.context(box)).rows.isEmpty)
    }

    @Test func rowsInsideOrAroundAnotherRowsTargetsClash() {
        func row(_ path: String) -> CleanupCandidate {
            CleanupCandidate(id: path, name: path, detail: "", symbol: "doc", bytes: 1, evidence: Evidence(),
                             targets: [CleanupTarget(path: URL(fileURLWithPath: path), root: URL(fileURLWithPath: "/"), identity: nil, action: .removeItem)])
        }
        let outputs = ["/h/dev/app/build", "/h/dev/tool-x"]
        #expect(CleanupCoordinator.clashes(row("/h/dev/app/build/outputs/Sim.app"), outputs))
        #expect(CleanupCoordinator.clashes(row("/h/dev/app"), outputs))
        #expect(CleanupCoordinator.clashes(row("/h/dev/app/build"), outputs))
        #expect(!CleanupCoordinator.clashes(row("/h/dev/tool"), outputs), "a sibling sharing a prefix is not around it")
        #expect(!CleanupCoordinator.clashes(row("/h/dev/app/buildx/Sim.app"), outputs))
    }
}
