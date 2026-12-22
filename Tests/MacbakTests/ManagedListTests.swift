import Foundation
import os
import Testing
@testable import Macbak

/// The names an edition adds to the built-in list of security and management software. The company and product names here
/// are made up.
@Suite(.timeLimit(.minutes(1))) struct ManagedListTests {
    /// What a build with this file in its resources reads.
    static func load(_ json: String, in box: Sandbox) throws -> ManagedList {
        ManagedList.load(info: try info(json, in: box), resources: box.root)
    }

    static func info(_ json: String, in box: Sandbox) throws -> [String: Any] {
        try Data(json.utf8).write(to: box.root.appending(path: "managed.json"))
        return [ManagedList.infoKey: "managed.json"]
    }

    static let json = #"{"contains": ["Initech Agent", "globex"], "exact": ["acme", "com.example.agent"]}"#

    static func context(_ box: Sandbox, rules: Set<String> = [], managed: ManagedList? = nil) -> ScanContext {
        var context = ScanContext(home: box.root, now: .now, openFiles: OpenFiles.parse(lsofOutput([])), runningBundleIDs: [], installedBundleIDs: [])
        context.userRules = rules
        if let managed { context.managed = managed }
        return context
    }

    /// The rows that hand something to delete, and what they hand.
    static func offered(_ context: ScanContext) -> [String: [String]] {
        GeneralCacheScanner.scan(context).filter { !$0.targets.isEmpty }.reduce(into: [:]) { $0[$1.id] = $1.targets.map(\.path.path).sorted() }
    }

    @Test func managedListMatchesContainersGroupContainersAndBundleIDs() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let list = try Self.load(Self.json, in: box)
        for name in ["Library/Containers/com.initech.agent/Data/Library/Caches/x", "Library/Group Containers/AB12CD34EF.com.globex.shared/Library/Caches",
                     "com.Globex.Helper", "/Applications/Initech-Agent.app/Contents/MacOS/daemon", "Library/Containers/com.example.agent/Data",
                     "/Library/Application Support/Acme/tool", "ACME", "Acme.app"] {
            #expect(CleanupRoots.isManagedSoftware(name, extra: list), "\(name)")
            #expect(!CleanupRoots.isManagedSoftware(name), "\(name): the public build keeps its own list only")
        }
        for name in ["Library/Containers/com.initech.reader/Data", "com.example.editor", "/Applications/MacMenu.app", "Library/Caches/com.apple.Safari"] {
            #expect(!CleanupRoots.isManagedSoftware(name, extra: list), "\(name)")
        }
        // The built-in names stay protected beside the added ones.
        #expect(CleanupRoots.isManagedSoftware("Library/Logs/Netskope", extra: list))
        #expect(ManagedList.problems(info: [ManagedList.infoKey: "managed.json"], resources: box.root).isEmpty)
    }

    @Test func exactNamesMatchWholeNamesOnly() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let list = try Self.load(#"{"contains": [], "exact": ["helper", "com.example.agent", "Macro.app", "보안 도구"]}"#, in: box)
        for name in ["helper", "HELPER", "Helper.app", "Helper.APP", "com.Example.Agent", "macro", "보안 도구".decomposedStringWithCanonicalMapping] {
            #expect(list.matches(name), "\(name)")
        }
        for name in ["helper-extra", "sample.helper", "helper.log", "helpers", "com.example.agent.debug", "com.example", "macros", "보안", ""] {
            #expect(!list.matches(name), "\(name)")
        }
    }

    @Test func unreadableManagedListProtectsEverything() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file(".cache/tool/blob", bytes: 2_000_000, modified: daysAgo(10))
        #expect(!Self.offered(Self.context(box)).isEmpty, "the folder goes when nothing protects it")
        for json in ["not json", "{}", #"{"contains": ["initech"]}"#, #"{"contains": "initech", "exact": []}"#, #"{"contains": [], "exact": []}"#,
                     #"{"contains": ["initech", ""], "exact": []}"#, #"{"contains": ["보안"], "exact": []}"#, #"{"contains": [], "exact": [".app"]}"#,
                     #"{"contains": [], "exact": ["Library/Application Support/Acme"]}"#, #"{"contains": ["Logs/initech"], "exact": []}"#] {
            let info = try Self.info(json, in: box)
            let list = ManagedList.load(info: info, resources: box.root)
            #expect(list == .unreadable, "\(json)")
            #expect(!ManagedList.problems(info: info, resources: box.root).isEmpty, "\(json)")
        }
        #expect(ManagedList.load(info: [ManagedList.infoKey: "gone.json"], resources: box.root) == .unreadable)
        #expect(ManagedList.load(info: [ManagedList.infoKey: true], resources: box.root) == .unreadable)
        #expect(ManagedList.load(info: [ManagedList.infoKey: "managed.json"], resources: nil) == .unreadable)
        #expect(CleanupRoots.isManagedSoftware("Library/Caches/anything", extra: .unreadable))
        #expect(Self.offered(Self.context(box, managed: .unreadable)).isEmpty)
        #expect(CleanupRoots.ruleRoots(home: box.root, managed: .unreadable).isEmpty)
        // No key at all is the public build: nothing added, and the build's own check says so.
        #expect(ManagedList.load(info: [:], resources: box.root) == .none)
        #expect(!ManagedList.problems(info: [:], resources: box.root).isEmpty)
        // A list that would cover the system's own folders keeps every clean-up from working; the build refuses it.
        #expect(!ManagedList.problems(info: try Self.info(#"{"contains": ["cache"], "exact": []}"#, in: box), resources: box.root).isEmpty)
    }

    /// A person's rule may name a parent of a protected folder. The listing shows only the first names of a folder, so the
    /// walk has to find it, however many siblings it has and however deep it sits.
    @Test func aRuleOnAParentNeverOffersAProtectedFolder() throws {
        for place in ["ZZ12CD34EF.com.globex.shared", "a5/deep/er/Initech Agent", "a9/Acme"] { try Self.checkParentRule(place) }
    }

    static func checkParentRule(_ place: String) throws {
        let box = try Sandbox()
        defer { box.remove() }
        let rule = "Library/Group Containers"
        for index in 1...12 { try box.file("\(rule)/a\(index)/blob", bytes: 500_000, modified: daysAgo(10)) }
        try box.file("\(rule)/\(place)/state", bytes: 500_000, modified: daysAgo(10))
        let store = UserRuleStore(home: box.root)
        #expect(store.approve(rule))
        let list = try Self.load(Self.json, in: box)

        let before = Self.offered(Self.context(box, rules: [rule], managed: ManagedList.none))
        #expect(before[UserRulesTests.id(rule)]?.isEmpty == false, "\(place): the rule offers the folder when nothing is added")
        #expect(Self.offered(Self.context(box, rules: [rule])) == before, "a build with no list offers what it did")
        #expect(CleanupRoots.ruleRoots(home: box.root) == CleanupRoots.ruleRoots(home: box.root, managed: .none))

        let row = try #require(GeneralCacheScanner.scan(Self.context(box, rules: [rule], managed: list)).first { $0.id == UserRulesTests.id(rule) })
        #expect(row.targets.isEmpty, "\(place)")
        #expect(row.verdict.status == .protected, "\(place)")
    }

    @Test func aRootInsideAProtectedContainerIsNeverAllowed() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let pattern = "Library/Containers/com.globex.agent/Data/Library/Caches/store"
        let ruled = "Library/Containers/com.example.agent/Data/state/a"
        let other = "Library/Containers/com.example.editor/Data/Library/Caches/store"
        for folder in [pattern, ruled, other] { try box.file(folder + "/blob", bytes: 2_000_000, modified: daysAgo(10)) }
        #expect(UserRuleStore(home: box.root).approve(ruled))
        let list = try Self.load(Self.json, in: box)
        let roots = { (managed: ManagedList) in
            Set(CleanupRoots.ruleRoots(home: box.root, managed: managed).map { String($0.path(percentEncoded: false).dropFirst(box.root.path.count + 1)) })
        }
        let trim = { (paths: Set<String>) in Set(paths.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }) }
        #expect(trim(roots(.none)) == [pattern, ruled, other])
        #expect(trim(roots(list)) == [other])
    }

    /// Another scanner's root can be a protected folder itself (an AI tool's cache): the path guard reads only the names
    /// below a root. And simulators go by `simctl`, past every check of a path.
    @Test func aProtectedRootAndAnUnreadableListStopEveryKindOfTarget() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let list = try Self.load(Self.json, in: box)
        let root = try box.folder("Caches/com.globex.agent")
        func outcome(_ managed: ManagedList, _ target: CleanupTarget, home: URL? = nil) async -> CleanupExecutor.Outcome? {
            let executor = fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit/log.jsonl")) {
                $0.managed = managed
                if let home { $0.home = home }
                $0.simulators = { [SimulatorList.Device(udid: Self.udid, name: "A", runtime: "iOS 27.1", state: "Shutdown", dataPath: "/fake/A/data", dataBytes: 1, lastUsed: nil)] }
            }
            return await executor.run([readyRow("row", [target])]) { _ in }.items.first?.outcome
        }
        let refused = CleanupExecutor.Outcome.skipped("조직이 보호하는 프로그램의 폴더라 지우지 않습니다")
        try box.file("Caches/com.globex.agent/store/blob")
        let store = ScanSupport.removal(root.appending(path: "store"), root: root)
        #expect(await outcome(list, store) == refused)
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "store/blob").path))
        // An account that shares a protected product's name: only what is below the home counts.
        #expect(await outcome(list, store, home: root) == .deleted)
        try box.file("Caches/com.globex.agent/store/blob")
        #expect(await outcome(.none, ScanSupport.removal(root.appending(path: "store"), root: root)) == .deleted)

        let simulator = CleanupTarget(path: box.root.appending(path: "Devices/A"), root: box.root, identity: nil, action: .deleteSimulator(udid: Self.udid))
        #expect(await outcome(.unreadable, simulator) == refused)
        #expect(await outcome(list, simulator) == .deleted)
    }
    private static let udid = "9E3C2D4A-1B5F-4C6D-8E7F-0A1B2C3D4E5F"

    /// Every target is looked into before the first one goes, so a row is kept whole.
    @Test func aProtectedFolderInALaterTargetKeepsTheWholeRow() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let list = try Self.load(Self.json, in: box)
        let root = try box.folder("Caches")
        try box.file("Caches/one/blob")
        try box.file("Caches/two/deep/Acme/state")
        let row = readyRow("row", ["one", "two"].map { ScanSupport.removal(root.appending(path: $0), root: root) })
        let executor = fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit/log.jsonl")) { $0.managed = list }
        #expect(await executor.run([row]) { _ in }.items.first?.outcome == .skipped("지우기 직전에 안에서 Acme 폴더가 보여 건너뜁니다"))
        #expect(FileManager.default.fileExists(atPath: box.root.appending(path: "Caches/one/blob").path))
    }

    /// The person picked the row, then a protected folder appeared deep inside: the folder's own record does not change
    /// with it, so the walk right before the delete has to see it.
    @Test func aProtectedFolderThatAppearsBeforeTheDeleteStopsIt() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let list = try Self.load(Self.json, in: box)
        let root = try box.folder("Caches")
        func outcome(_ name: String, _ managed: ManagedList, adding late: String?) async throws -> CleanupExecutor.Outcome? {
            try box.file("Caches/\(name)/deep/blob")
            let row = readyRow(name, [ScanSupport.removal(root.appending(path: name), root: root)])
            let calls = OSAllocatedUnfairLock(initialState: 0)
            let executor = fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit/log.jsonl")) {
                $0.managed = managed
                // The ages are asked for once before the row's own checks, and again after them.
                $0.currentAges = {
                    if let late, calls.withLock({ $0 += 1; return $0 }) == 2 { _ = try? box.file("Caches/\(name)/deep/\(late)/state") }
                    return CleanupAges()
                }
            }
            return await executor.run([row]) { _ in }.items.first?.outcome
        }
        #expect(try await outcome("plain", list, adding: nil) == .deleted)
        #expect(try await outcome("other", list, adding: "Editor") == .deleted)
        #expect(try await outcome("public", .none, adding: "Initech Agent") == .deleted)
        for (name, late) in [("kept1", "Initech Agent"), ("kept2", "Acme")] {
            let result = try await outcome(name, list, adding: late)
            guard case .failed(let reason) = result else { Issue.record("\(late): \(String(describing: result))"); continue }
            #expect(reason.contains(late))
            #expect(FileManager.default.fileExists(atPath: box.root.appending(path: "Caches/\(name)/deep/\(late)/state").path))
        }
        // And before a retry: an immutable file makes the first removal fail, then the folder appears (the ages are asked for
        // the fourth time right before the retry). A build with no list retries, and fails on the file again.
        for (name, managed) in [("retry", list), ("retry-public", ManagedList.none)] {
            let stuck = try box.file("Caches/\(name)/deep/stuck")
            let row = readyRow(name, [ScanSupport.removal(root.appending(path: name), root: root)])
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stuck.path)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: stuck.path) }
            let calls = OSAllocatedUnfairLock(initialState: 0)
            let executor = fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit/log.jsonl")) {
                $0.managed = managed
                $0.currentAges = {
                    if calls.withLock({ $0 += 1; return $0 }) == 4 { _ = try? box.file("Caches/\(name)/deep/Acme/state") }
                    return CleanupAges()
                }
            }
            let result = await executor.run([row]) { _ in }.items.first?.outcome
            #expect(FileManager.default.fileExists(atPath: box.root.appending(path: "Caches/\(name)/deep").path))
            #expect((result == .failed("다시 시도하기 전에 바뀌어서 그만둠")) == !managed.isEmpty, "\(name): \(String(describing: result))")
        }
        // A folder inside that cannot be read: nobody can say what it holds, so the row stays.
        try box.file("Caches/locked/deep/blob")
        let locked = box.root.appending(path: "Caches/locked/deep").path
        let row = readyRow("locked", [ScanSupport.removal(root.appending(path: "locked"), root: root)])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
        let executor = fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit/log.jsonl")) { $0.managed = list }
        #expect(await executor.run([row]) { _ in }.items.first?.outcome == .skipped("지우기 직전에 다시 훑지 못해 건너뜁니다"))
    }
}
