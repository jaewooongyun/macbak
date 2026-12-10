import Foundation
import Testing
@testable import Macbak

@MainActor
private func eventually(_ what: String, _ condition: () async -> Bool) async {
    let until = ContinuousClock.now + .seconds(10)
    while await !condition() {
        guard ContinuousClock.now < until else {
            Issue.record("never happened: \(what)")
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// A person's rule may name any folder, so what it names is checked: its shape when stored, its path each time it acts,
/// and whether the folder is or holds a git work tree — at listing, asking, approving and before every deletion.
@Suite(.timeLimit(.minutes(1))) struct RuleListingTests {
    /// Below no pattern: only a rule lists it.
    static let deep = "Projects2/tool/blob"

    static func home(_ relative: String = deep) throws -> Sandbox {
        let box = try Sandbox()
        try box.file(relative + "/a1b2c3", bytes: 1_500_000, modified: daysAgo(10))
        try box.file(relative + "/d4e5f6", bytes: 1_500_000, modified: daysAgo(10))
        return box
    }

    static func rows(_ box: Sandbox, rules: Set<String>) -> [String: CleanupCandidate] {
        var context = ScanContext(home: box.root, now: .now, openFiles: OpenFiles.parse(lsofOutput([])), runningBundleIDs: [], installedBundleIDs: [])
        context.userRules = rules
        return Dictionary(uniqueKeysWithValues: GeneralCacheScanner.scan(context).map { ($0.id, $0) })
    }

    static func listed(_ box: Sandbox, _ rules: Set<String>) -> Set<String> {
        Set(GeneralCacheScanner.classify(home: box.root, userRules: rules).map(\.relative))
    }

    static func roots(_ box: Sandbox) -> Set<String> {
        Set(CleanupRoots.ruleRoots(home: box.root).map(GeneralizationRulesTests.folder))
    }

    static func folder(_ box: Sandbox, _ relative: String) -> String {
        GeneralizationRulesTests.folder(box.root.appending(path: relative))
    }

    @Test func aRuleBeyondThePatternsIsListedForManualChoice() throws {
        let box = try Self.home()
        defer { box.remove() }
        #expect(!Self.listed(box, []).contains(Self.deep), "no pattern reaches it")
        let row = try #require(Self.rows(box, rules: [Self.deep])[UserRulesTests.id(Self.deep)])
        #expect(row.verdict.status == .review && row.isSelectable && !row.targets.isEmpty)
        #expect(row.ruleSourced && row.manualOnly && !row.trusted)
        #expect(!row.isPreselected && !row.isShallow)
        #expect(!Self.roots(box).contains(Self.folder(box, Self.deep)), "no rule stored yet")
        #expect(UserRuleStore(home: box.root).approve(Self.deep))
        #expect(Self.roots(box).contains(Self.folder(box, Self.deep)), "the executor accepts the folder the rule lists")
    }

    @Test func aMalformedRuleIsNotStored() throws {
        let box = try Self.home()
        defer { box.remove() }
        let store = UserRuleStore(home: box.root)
        for bad in ["", "/abs/path", "../escape", "a/../b", "a/./b", "a//b", "a/b/", "."] {
            #expect(!store.approve(bad), "\(bad)")
            #expect(!RulePath.isWellFormed(bad), "\(bad)")
        }
        #expect(store.load().paths.isEmpty)
        #expect(store.approve("not/yet/there"), "a well-formed path is stored without existing")
    }

    @Test func aRuleThroughALinkOrOutsideHomeIsInactive() throws {
        let box = try Self.home("Real/blob")
        let outside = try Self.home("blob")
        defer { box.remove(); outside.remove() }
        try box.folder("Links")
        _ = try box.link("Links/in", to: box.root.appending(path: "Real/blob"))
        _ = try box.link("Links/out", to: outside.root.appending(path: "blob"))
        #expect(RulePath.isActive("Real/blob", home: box.root))
        for rule in ["Links/in", "Links/out", "Links/in/a1b2c3", "Missing/folder", "Real/blob/a1b2c3"] {
            #expect(!RulePath.isActive(rule, home: box.root), "\(rule)")
            #expect(!Self.listed(box, [rule]).contains(rule), "\(rule)")
        }
        let store = UserRuleStore(home: box.root)
        #expect(store.approve("Links/in") && store.approve("Links/out"))
        #expect(!Self.roots(box).contains { $0.hasPrefix(GeneralizationRulesTests.folder(outside.root)) })
        #expect(!Self.roots(box).contains(Self.folder(box, "Real/blob")), "the link's target is not its rule")
    }

    @Test func aRuleNeverReachesIntoOrAroundAWorkTree() throws {
        let holding = try Self.home()
        defer { holding.remove() }
        try holding.file(Self.deep + "/inner/.git/HEAD", bytes: 20)
        #expect(GitBoundary.state(of: holding.root.appending(path: Self.deep), home: holding.root) == .workTree)
        #expect(!Self.listed(holding, [Self.deep]).contains(Self.deep), "it holds a repository")
        #expect(UserRuleStore(home: holding.root).approve(Self.deep))
        #expect(!Self.roots(holding).contains(Self.folder(holding, Self.deep)))

        let inside = try Self.home("Projects3/tool/blob")
        defer { inside.remove() }
        try inside.file("Projects3/.git", bytes: 30)
        #expect(GitBoundary.state(of: inside.root.appending(path: "Projects3/tool/blob"), home: inside.root) == .workTree)
        #expect(!Self.listed(inside, ["Projects3/tool/blob"]).contains("Projects3/tool/blob"), "it sits in a worktree")

        // The home's own repository (dotfiles) does not make everything a work tree.
        let dotfiles = try Self.home()
        defer { dotfiles.remove() }
        try dotfiles.file(".git/HEAD", bytes: 20)
        #expect(GitBoundary.state(of: dotfiles.root.appending(path: Self.deep), home: dotfiles.root) == .clear)
        #expect(Self.listed(dotfiles, [Self.deep]).contains(Self.deep))
    }

    @Test func anUnknownGitBoundaryBlocksTheRule() throws {
        let box = try Self.home()
        let locked = box.root.appending(path: Self.deep + "/locked")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false))
            box.remove()
        }
        try box.file(Self.deep + "/locked/x", bytes: 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: locked.path(percentEncoded: false))) == nil, "the fixture really denies listing")
        #expect(GitBoundary.state(of: box.root.appending(path: Self.deep), home: box.root) == .unknown)
        #expect(!Self.listed(box, [Self.deep]).contains(Self.deep))
    }

    @Test func aRuleReachedChromiumCacheIsNotTrusted() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let cache = "Apps2/Browser/Default/Cache"
        try box.file(cache + "/data_0", bytes: 1_500_000, modified: daysAgo(10))
        try box.file(cache + "/data_1", bytes: 1_500_000, modified: daysAgo(10))
        try box.file("Apps2/Browser/Default/Cookies", bytes: 10, modified: daysAgo(10))
        try box.file("Apps2/Browser/Default/Preferences", bytes: 10, modified: daysAgo(10))
        let found = try #require(GeneralCacheScanner.classify(home: box.root, userRules: [cache]).first { $0.relative == cache })
        #expect(found.rules.why == "chromium cache" && found.ruleOnly, "the rules alone would vouch for it")
        let row = try #require(Self.rows(box, rules: [cache])[UserRulesTests.id(cache)])
        #expect(row.ruleSourced && row.manualOnly && !row.trusted)
        #expect(!row.isPreselected && !row.isShallow)
    }

    @Test func aRuleFolderShowingStateNamesStaysUnsure() throws {
        let box = try Self.home()
        defer { box.remove() }
        try box.file(Self.deep + "/sessions/one.jsonl", bytes: 100, modified: daysAgo(10))
        let row = try #require(Self.rows(box, rules: [Self.deep])[UserRulesTests.id(Self.deep)])
        #expect(row.verdict.status == .protected && row.targets.isEmpty)
    }

    @Test func theExecutorRefusesARuleRowThatBecameAWorkTree() async throws {
        for repository in ["inner/.git", "../.git"] {
            let box = try Self.home()
            defer { box.remove() }
            let folder = box.root.appending(path: Self.deep)
            var scanned = try #require(Self.rows(box, rules: [Self.deep])[UserRulesTests.id(Self.deep)])
            scanned.scannedAt = .now
            let row = scanned
            let ages = row.ages
            let executor = fixtureExecutor(roots: [URL(fileURLWithPath: Self.folder(box, Self.deep))], audit: box.root.appending(path: "audit.log")) {
                $0.home = box.root
                $0.currentAges = { ages }
            }
            let before = await executor.preflight([row], shallow: false)
            #expect(before.first?.refusal == nil, "clear before the repository appears: \(before)")
            try box.folder(Self.deep + "/" + repository)
            let after = await executor.preflight([row], shallow: false)
            #expect(after.first?.refusal == "git 작업 트리 안에 있거나 품고 있어 지우지 않습니다", "\(repository): \(after)")
            let report = await executor.run([row]) { _ in }
            #expect(report.items.first?.outcome != CleanupExecutor.Outcome.deleted)
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: "a1b2c3").path(percentEncoded: false)), "nothing deleted")
        }
    }

    @MainActor @Test func approvingOrAskingInsideAWorkTreeIsRefused() async throws {
        let box = try Self.home(UserRulesTests.unknown)
        defer { box.remove() }
        var scanning = CleanupCoordinator.Scanning()
        scanning.context = { ages in
            var context = ProjectDiscoveryTests.context(box.root, ages: ages)
            context.userRules = UserRuleStore(home: box.root).load().paths
            return context
        }
        scanning.area = { area, context in area == .general ? GeneralCacheScanner.scan(context) : [] }
        let advisor = RuleAdvisor(slot: ModelSlot(), look: { _ in .init(offered: true, decision: "regenerable", evidence: "e") }, unavailable: { nil })
        let store = UserRuleStore(home: box.root)
        let coordinator = CleanupCoordinator(scanning: scanning, advisor: advisor, rules: store)
        let id = UserRulesTests.id(UserRulesTests.unknown)
        await coordinator.scan()
        let input = try #require(coordinator.all.first { $0.id == id }?.askInput)
        coordinator.ask([id])
        await eventually("proposed") { advisor.answer(for: id, input: input) == .proposal(evidence: "e") }

        // A repository appears after the model looked: approving is refused, nothing is stored.
        try box.folder(UserRulesTests.unknown + "/checkout/.git")
        #expect(!(await coordinator.approve(id)))
        #expect(store.load().paths.isEmpty)

        // Asked anew with the repository there: the model is not asked.
        await coordinator.scan()
        let again = try #require(coordinator.all.first { $0.id == id }?.askInput)
        coordinator.ask([id])
        await eventually("refused") {
            if case .unsure(let reason)? = advisor.answer(for: id, input: again) { return reason.contains("git") }
            return false
        }
    }

    /// Another scanner's folder keeps its own rules (logs go by file age): a rule naming its root is not listed.
    @Test func aRuleCannotNameAnotherScannersRoot() throws {
        let box = try Self.home("Library/Logs")
        defer { box.remove() }
        for rule in ["Library/Logs", "Library/Caches", ".Trash"] {
            try box.folder(rule)
            #expect(!Self.listed(box, [rule]).contains(rule), "\(rule)")
        }
    }

    /// A rule hands over the whole folder, so one holding a folder this scan keeps is not offered.
    @Test func aRuleHoldingAKeptFolderIsNotListed() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let rule = "Library/Application Support/Foo"
        // Two levels down: the rule folder's own listing does not see it, the folder's own row does. Nothing else in
        // the folder is offered, so only this check keeps the rule's row from taking `data` along.
        try box.file(rule + "/data/x/report.pdf", bytes: 1_500_000, modified: daysAgo(10))
        try box.file(rule + "/data/x/blob.bin", bytes: 1_500_000, modified: daysAgo(10))
        let found = GeneralCacheScanner.classify(home: box.root, userRules: [rule])
        #expect(found.contains { $0.relative == rule + "/data" && $0.rules.tier == .keep }, "the kept folder is a row of its own")
        #expect(!found.contains { $0.relative == rule && $0.rules.tier != .keep }, "the rule's folder would take it along")
        let rows = Self.rows(box, rules: [rule])
        #expect(rows[UserRulesTests.id(rule)].map { $0.targets.isEmpty } ?? true)
    }

    /// Past the row's up-front check, each target is asked again: a repository that appears around the files between
    /// that check and the deletion keeps them.
    @Test func theExecutorChecksEachTargetAgain() async throws {
        let box = try Self.home()
        defer { box.remove() }
        var scanned = try #require(Self.rows(box, rules: [Self.deep])[UserRulesTests.id(Self.deep)])
        scanned.scannedAt = .now
        let row = scanned
        let ages = row.ages
        let folder = box.root.appending(path: Self.deep)
        let snapshot = OpenFiles.parse(lsofOutput([]))
        let executor = fixtureExecutor(roots: [URL(fileURLWithPath: Self.folder(box, Self.deep))], audit: box.root.appending(path: "audit.log")) {
            $0.home = box.root
            $0.currentAges = { ages }
            // The first open-file reading comes right after the up-front git check: the repository appears then.
            $0.openFiles = {
                try? FileManager.default.createDirectory(at: folder.appending(path: ".git"), withIntermediateDirectories: true)
                return snapshot
            }
        }
        let report = await executor.run([row]) { _ in }
        #expect(report.items.first?.outcome != CleanupExecutor.Outcome.deleted, "\(String(describing: report.items.first?.outcome))")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "a1b2c3").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "d4e5f6").path(percentEncoded: false)))
    }

    /// A rule row with nothing git about it is deleted: files as well as folders pass the work-tree check.
    @Test func aClearRuleRowIsDeleted() async throws {
        let box = try Self.home()
        defer { box.remove() }
        try box.file(Self.deep + "/sub/c7d8e9", bytes: 1_500_000, modified: daysAgo(10))
        var scanned = try #require(Self.rows(box, rules: [Self.deep])[UserRulesTests.id(Self.deep)])
        scanned.scannedAt = .now
        let row = scanned
        #expect(row.targets.count == 3)
        let ages = row.ages
        let executor = fixtureExecutor(roots: [URL(fileURLWithPath: Self.folder(box, Self.deep))], audit: box.root.appending(path: "audit.log")) {
            $0.home = box.root
            $0.currentAges = { ages }
        }
        let report = await executor.run([row]) { _ in }
        #expect(report.items.first?.outcome == CleanupExecutor.Outcome.deleted, "\(String(describing: report.items.first?.outcome))")
        let left = try FileManager.default.contentsOfDirectory(atPath: box.root.appending(path: Self.deep).path(percentEncoded: false))
        #expect(left.isEmpty, "\(left)")
    }

    @Test func anInactiveOldRuleCanStillBeRevoked() throws {
        let box = try Self.home()
        defer { box.remove() }
        let store = UserRuleStore(home: box.root)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"schemaVersion":1,"folders":["../evil","Projects2/tool/blob"]}"#.utf8).write(to: store.url)
        #expect(store.load().paths == ["../evil", Self.deep])
        #expect(!Self.listed(box, store.load().paths).contains("../evil"))
        #expect(Self.listed(box, store.load().paths).contains(Self.deep))
        #expect(store.revoke("../evil"))
        #expect(store.load().paths == [Self.deep])
    }
}
