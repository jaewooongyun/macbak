import SwiftUI
import Testing
@testable import Macbak

/// A run that waits for a scan in progress says so, and only until it starts deleting.
@MainActor
@Suite struct RunSettlingTests {
    /// A settle the test lets go of.
    @MainActor final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        var waiting: Bool { continuation != nil }
        func wait() async { await withCheckedContinuation { continuation = $0 } }
        func open() {
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor final class Seen {
        var list: [String] = []
    }

    @Test func aRunWaitingForAScanSaysSoUntilItDeletes() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        try box.file("Caches/a/blob.bin")
        let row = readyRow("a", [ScanSupport.removal(box.root.appending(path: "Caches/a"), root: root)])
        let gate = Gate()
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl")), settle: { await gate.wait() })
        let seen = Seen()
        let run = Task { await runner.run([row]) { _ in seen.list.append("running \(runner.isRunning) settling \(runner.isSettling)") } }
        try await ProjectDiscoveryTests.until { gate.waiting }
        #expect(runner.isRunning && runner.isSettling)

        // Refused while the first run waits, and the flag stays the first run's.
        let refused = await runner.run([row]) { _ in }
        #expect(refused.refusal == "이미 정리하는 중입니다." && runner.isSettling)

        gate.open()
        let report = await run.value
        #expect(report.deleted.map(\.id) == ["a"] && !runner.isSettling && !runner.isRunning)
        #expect(seen.list == ["running true settling false"])
    }

    @Test func thePanelSaysItWaitsOnlyWhileItWaits() {
        #expect(CleanupBoard<EmptyView>.wording(settling: true).running == "진행 중인 검사가 끝나면 지웁니다")
        #expect(CleanupBoard<EmptyView>.wording(settling: false).running == RunWording.cleanup.running)
    }
}

/// A screen's clean-up as the runner keeps it, with no board on screen: what a person sees on coming back to the screen.
@MainActor
@Suite struct ScreenRunTests {
    @MainActor final class Rows {
        var before: [String: CleanupCandidate] = [:]
        var after: [String: CleanupCandidate] = [:]
        var refreshed = 0
        var refreshedIDs: [String] = []
        weak var runner: CleanupRunner?
        var stopAt: String?
        func latest(_ id: String) -> CleanupCandidate? {
            if id == stopAt { runner?.stop() }
            return refreshed > 0 ? after[id] : before[id]
        }
    }

    /// Simulator A, deleted by `simulatorRunner`'s executor and then waited for in the background.
    private static func simulator() -> CleanupCandidate {
        readyRow("simulator.A", [CleanupTarget(path: URL(fileURLWithPath: "/fake/A/data"), root: URL(fileURLWithPath: "/fake"), identity: nil,
                                               action: .deleteSimulator(udid: BackgroundDeletionTests.udid("A")))], trusted: false)
    }

    /// A runner whose executor deletes simulator A, leaving its delete to go on in the background, and whose wait for it
    /// checks once a minute: only cancelling ends it in a test.
    private static func simulatorRunner(_ box: Sandbox, root: URL, latest: @escaping @MainActor (String) -> CleanupCandidate?) -> CleanupRunner {
        let device = SimulatorList.Device(udid: BackgroundDeletionTests.udid("A"), name: "A", runtime: "iOS 27.1", state: "Shutdown", dataPath: "/fake/A/data",
                                          dataBytes: 1, lastUsed: nil)
        let names = BackgroundDeletionTests.Names([["Deleting-old"], ["Deleting-old", "Deleting-A"]])
        let executor = fixtureExecutor(roots: [root], audit: box.root.appending(path: "simulators-\(UUID().uuidString).jsonl")) {
            $0.simulators = { [device] }
            $0.deletingNames = { names.next() }
        }
        var waits = BackgroundDeletionTests.waiter(BackgroundDeletionTests.World(), audit: box.root.appending(path: "wait.jsonl")).dependencies
        waits.exists = { _ in true }
        waits.sleep = { try await Task.sleep(for: $0) }
        waits.interval = .seconds(60)
        return CleanupRunner(executor: executor, latest: latest, background: BackgroundDeletion(dependencies: waits))
    }

    private static func stale(_ row: CleanupCandidate) -> CleanupCandidate {
        var row = row
        row.scannedAt = Date.now.addingTimeInterval(-(CleanupCandidate.resultLifetime + 60))
        return row
    }

    @Test func theRunPanelOutlivesTheScreen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        try box.file("Caches/a/blob.bin")
        try box.file("Caches/b/blob.bin")
        let a = readyRow("a", [ScanSupport.removal(box.root.appending(path: "Caches/a"), root: root)])
        let b = readyRow("b", [ScanSupport.removal(box.root.appending(path: "Caches/b"), root: root)])
        let gate = RunSettlingTests.Gate()
        let listed = Rows()
        listed.before = ["a": a, "b": b, Self.simulator().id: Self.simulator()]
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl"),
                                                             open: [box.root.appending(path: "Caches/b/blob.bin").path]),
                                   latest: { listed.latest($0) }, settle: { await gate.wait() })
        let task = runner.start([a, b], shown: [a, b], origin: .disk, animated: false) { _ in }
        try await ProjectDiscoveryTests.until { gate.waiting }

        // Running: the panel is the runner's and the disk screen's, and nothing else may start.
        #expect(task != nil && runner.isBusy && runner.screenRun?.origin == .disk && runner.screenRun?.panel?.steps.count == 2)
        #expect(runner.start([a], shown: [a], origin: .aiStorage, animated: false) { _ in } == nil)
        #expect(await runner.run([a]) { _ in }.refusal == "이미 정리하는 중입니다.")

        gate.open()
        await task?.value
        let run = try #require(runner.screenRun)
        let reasonB = try #require(run.report?.items.first { $0.id == "b" }?.outcome.reason)
        #expect(run.isOver && !runner.isBusy && run.deleted == ["a"])
        #expect(run.panel?.finished == true && run.panel?.problems == ["b": reasonB] && run.panel?.outcome == run.report?.gainText)

        // A late word from the background wait reaches this clean-up even with its panel closed; closing keeps the result.
        runner.closePanel(.disk)
        runner.update(run.token) { $0.settleText = "남은 삭제 끝" }
        #expect(runner.screenRun?.panel == nil && runner.screenRun?.report != nil && runner.screenRun?.settleText == "남은 삭제 끝")

        // Another screen's clean-up becomes the latest; the earlier one's late word no longer lands, and its result stays
        // for its own screen until that screen closes it.
        try box.file("Caches/c/blob.bin")
        let c = readyRow("c", [ScanSupport.removal(box.root.appending(path: "Caches/c"), root: root)])
        listed.before["c"] = c
        gate.open()
        let next = runner.start([c], shown: [c], origin: .aiStorage, animated: false) { _ in }
        runner.update(run.token) { $0.settleText = "늦은 말" }
        #expect(runner.screenRun?.origin == .aiStorage && runner.screenRun?.settleText == nil)
        let kept = try #require(runner.screenRun(for: .disk))
        #expect(kept.token == run.token && kept.deleted == ["a"] && kept.report != nil && kept.settleText == "남은 삭제 끝")
        try await ProjectDiscoveryTests.until { gate.waiting }
        gate.open()
        await next?.value
        runner.dismissResult(.aiStorage)
        #expect(runner.screenRun == nil && runner.screenRun(for: .disk)?.token == run.token)
        runner.dismissResult(.disk)
        #expect(runner.screenRun(for: .disk) == nil)

        // Simulator deletes going on in the background: the panel hears the wait through the real callback, and a newer
        // clean-up on another screen ends that wait, so the result kept for the disk screen stops saying it still deletes.
        let simulator = Self.simulator()
        let waiting = Self.simulatorRunner(box, root: root) { listed.latest($0) }
        let deleting = waiting.start([simulator], shown: [simulator], origin: .disk, animated: false) { _ in }
        try await ProjectDiscoveryTests.until { waiting.screenRun?.isWaiting == true }
        let heard = try #require(waiting.screenRun?.settleText)
        #expect(heard.hasPrefix("백그라운드에서 지우는 중") && waiting.screenRun?.panel?.outcome == heard)
        try box.file("Caches/d/blob.bin")
        let d = readyRow("d", [ScanSupport.removal(box.root.appending(path: "Caches/d"), root: root)])
        listed.before["d"] = d
        await waiting.start([d], shown: [d], origin: .aiStorage, animated: false) { _ in }?.value
        await deleting?.value
        let ended = try #require(waiting.screenRun(for: .disk))
        #expect(!ended.isWaiting && ended.settleText?.hasPrefix("삭제가 끝났는지 확인하지 못했습니다") == true && ended.panel?.outcome == ended.settleText)

        // The menu's or the loop's run ends the wait instead: the same result, still the latest, says so too.
        let cut = Self.simulatorRunner(box, root: root) { listed.latest($0) }
        let cutting = cut.start([simulator], shown: [simulator], origin: .disk, animated: false) { _ in }
        try await ProjectDiscoveryTests.until { cut.screenRun?.isWaiting == true }
        _ = await cut.run([]) { _ in }
        await cutting?.value
        #expect(cut.screenRun?.isWaiting == false && cut.screenRun?.settleText?.hasPrefix("삭제가 끝났는지 확인하지 못했습니다") == true)

        // A run refused as a whole (no audit record) says so on every step and as its result.
        try box.file("blocked/x")
        let blocked = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "blocked/x/audit.jsonl")))
        await blocked.start([a, b], shown: [a, b], origin: .disk, animated: false) { _ in }?.value
        let refused = try #require(blocked.screenRun)
        let refusal = try #require(refused.report?.refusal)
        #expect(refused.panel?.problems == ["a": refusal, "b": refusal] && refused.panel?.outcome == refusal && refused.panel?.finished == true)
    }

    @Test func aStaleRefusalIsRescannedAndRetriedOnce() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        func row(_ name: String) throws -> CleanupCandidate {
            try box.file("Caches/\(name)/blob.bin")
            return readyRow(name, [ScanSupport.removal(box.root.appending(path: "Caches/\(name)"), root: root)])
        }
        let rows = Rows()
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl"),
                                                             open: [box.root.appending(path: "Caches/e/blob.bin").path]),
                                   latest: { rows.latest($0) })
        // a: same after the scan · b: now a review row · r: reproved since · c: gone · t: other targets · d: the scan did
        // not reach it · o: holds i, which the first pass refused for the overlap · e: refused for an open file ·
        // g: judged by other ages · u: no longer vouched for (a document turned up inside) · n: now to be picked by hand.
        let fresh = try ["a", "b", "r", "c", "t", "d", "e", "u", "n"].map(row)
        let outer = try row("o")
        try box.file("Caches/o/i/blob.bin")
        let inner = readyRow("i", [ScanSupport.removal(box.root.appending(path: "Caches/o/i"), root: root)])
        var aged = try row("g")
        aged.ages.buildCache = 3
        let shown = fresh.map { $0.id == "e" ? $0 : Self.stale($0) } + [Self.stale(outer), inner, aged]
        rows.before = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) })
        rows.after = rows.before
        rows.after["a"] = fresh[0]
        var worse = fresh[1]
        worse = CleanupCandidate(id: worse.id, name: worse.name, detail: "", symbol: "doc", bytes: 1,
                                 evidence: Evidence(verified: true, inUse: false, regenerable: true, userData: true),
                                 targets: worse.targets, scannedAt: .now)
        rows.after["b"] = worse
        var reproved = fresh[2]
        reproved.reproved = true
        rows.after["r"] = reproved
        rows.after["c"] = nil
        rows.after["t"] = readyRow("t", [ScanSupport.removal(box.root.appending(path: "Caches/a"), root: root)])
        rows.after["o"] = outer
        rows.after["u"] = readyRow("u", fresh[7].targets, trusted: false)
        var handPicked = fresh[8]
        handPicked.manualOnly = true
        rows.after["n"] = handPicked

        // Before this change a screen ran its rows through `run` alone: a stale row stayed, its file kept.
        let plain = await runner.run([shown[0]]) { _ in }
        #expect(plain.items.map(\.outcome) == [.skipped(CleanupExecutor.staleRefusal)] && box.exists("Caches/a/blob.bin"))

        await runner.start(shown, shown: shown, origin: .disk, animated: false) { ids in
            rows.refreshed += 1
            rows.refreshedIDs = ids
        }?.value
        let report = try #require(runner.screenRun?.report)
        let outcomes = Dictionary(uniqueKeysWithValues: report.items.map { ($0.id, $0.outcome) })
        // Only the rows refused for their old scan are scanned for again: not e (open file), g (ages) or i (overlap).
        #expect(rows.refreshed == 1 && Set(rows.refreshedIDs) == ["a", "b", "r", "c", "t", "d", "u", "n", "o"])
        #expect(outcomes["a"] == .deleted && !box.exists("Caches/a/blob.bin"))
        #expect(outcomes["b"] == .skipped("다시 검사한 결과 판정이 바뀌어 다시 확인해야 합니다"))
        #expect(outcomes["r"] == .skipped("다시 검사한 결과 판정이 바뀌어 다시 확인해야 합니다"))
        #expect(outcomes["u"] == .skipped("다시 검사한 결과 판정이 바뀌어 다시 확인해야 합니다"))
        #expect(outcomes["n"] == .skipped("다시 검사한 결과 판정이 바뀌어 다시 확인해야 합니다"))
        #expect(outcomes["c"] == .skipped(CleanupExecutor.unchoosableRefusal) && outcomes["t"] == .skipped(CleanupExecutor.unchoosableRefusal))
        #expect(outcomes["d"] == .skipped(CleanupExecutor.staleRefusal))
        #expect(outcomes["o"] == .skipped(CleanupExecutor.overlapRefusal) && outcomes["i"] == .skipped(CleanupExecutor.overlapRefusal))
        #expect(outcomes["e"]?.reason != nil && outcomes["e"] != .skipped(CleanupExecutor.staleRefusal))
        #expect(outcomes["g"] == .skipped(CleanupExecutor.agesRefusal))
        for name in ["b", "r", "c", "t", "d", "o", "o/i", "e", "g", "u", "n"] { #expect(box.exists("Caches/\(name)/blob.bin"), "\(name)") }
        let panel = try #require(runner.screenRun?.panel)
        #expect(panel.finished && panel.held.isEmpty && panel.problems["a"] == nil && panel.problems["d"] == CleanupExecutor.staleRefusal)

        // The second pass refused as a whole (its audit record can no longer be written): the row held for it says so.
        let held = Self.stale(try row("h"))
        let again = Rows()
        again.before = ["h": held]
        again.after = ["h": readyRow("h", held.targets)]
        try box.folder("second")
        let second = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "second/audit.jsonl")),
                                   latest: { again.latest($0) })
        await second.start([held], shown: [held], origin: .disk, animated: false) { _ in
            again.refreshed += 1
            try? FileManager.default.removeItem(at: box.root.appending(path: "second"))
            _ = try? box.file("second")
        }?.value
        let refusal = try #require(second.screenRun?.report?.items.first?.outcome.reason)
        #expect(refusal.hasPrefix("정리 기록을 남길 수 없어") && box.exists("Caches/h/blob.bin") && second.screenRun?.panel?.problems["h"] == refusal)
    }

    @Test func aStaleRefusalRetryHonoursStopAndTheLock() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        func row(_ name: String) throws -> CleanupCandidate {
            try box.file("Caches/\(name)/blob.bin")
            return readyRow(name, [ScanSupport.removal(box.root.appending(path: "Caches/\(name)"), root: root)])
        }
        let rows = Rows()
        let a = Self.stale(try row("a")), other = try row("z")
        rows.before = ["a": a, "z": other]
        rows.after = ["a": readyRow("a", a.targets)]
        let gate = RunSettlingTests.Gate()
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl")),
                                   latest: { rows.latest($0) })
        rows.runner = runner

        // Scanning again between the passes: nothing runs, yet the menu cannot start deleting.
        let task = runner.start([a], shown: [a], origin: .disk, animated: false) { _ in
            await gate.wait()
            rows.refreshed += 1
        }
        try await ProjectDiscoveryTests.until { gate.waiting }
        #expect(runner.isBusy && !runner.isRunning && runner.screenRun?.isRescanning == true)
        #expect(await runner.run([other]) { _ in }.refusal == "이미 정리하는 중입니다." && box.exists("Caches/z/blob.bin"))

        // Stopped then: it ends at once, and the scan landing later deletes nothing.
        runner.stop()
        #expect(runner.screenRun?.isOver == true && runner.screenRun?.panel?.problems["a"] == CleanupExecutor.stopRefusal)
        gate.open()
        await task?.value
        #expect(runner.screenRun?.report?.items.map(\.outcome) == [.skipped(CleanupExecutor.stopRefusal)] && box.exists("Caches/a/blob.bin"))

        // Stopped during the first pass, after the stale row was put aside: no scan, no second try.
        runner.dismissResult(.disk)
        rows.refreshed = 0
        rows.stopAt = "a"
        await runner.start([a, other], shown: [a, other], origin: .disk, animated: false) { _ in rows.refreshed += 1 }?.value
        #expect(rows.refreshed == 0)
        #expect(runner.screenRun?.report?.items.map(\.outcome) == [.skipped(CleanupExecutor.stopRefusal), .skipped(CleanupExecutor.stopRefusal)])
        #expect(box.exists("Caches/a/blob.bin") && box.exists("Caches/z/blob.bin") && runner.screenRun?.panel?.finished == true)

        // Stopped before the first pass could start (its task not yet run): nothing goes, every row says so.
        runner.dismissResult(.disk)
        rows.stopAt = nil
        let early = runner.start([other], shown: [other], origin: .disk, animated: false) { _ in }
        runner.stop()
        await early?.value
        #expect(runner.screenRun?.report?.items.map(\.outcome) == [.skipped(CleanupExecutor.stopRefusal)] && box.exists("Caches/z/blob.bin"))
        #expect(runner.screenRun?.panel?.problems == ["z": CleanupExecutor.stopRefusal])

        // Stopped while scanning again after a pass that left simulator deletes going: the wait is registered at once, so
        // a run starting right after cancels it and the result says the deletes were not seen through.
        let simulator = Self.simulator(), s = Self.stale(try row("s"))
        let more = Rows()
        more.before = [simulator.id: simulator, "s": s]
        let scan = RunSettlingTests.Gate()
        let cutShort = Self.simulatorRunner(box, root: root) { more.latest($0) }
        let going = cutShort.start([simulator, s], shown: [simulator, s], origin: .disk, animated: false) { _ in await scan.wait() }
        try await ProjectDiscoveryTests.until { scan.waiting }
        cutShort.stop()
        _ = await cutShort.run([]) { _ in }
        try await ProjectDiscoveryTests.until { cutShort.screenRun?.settleText?.hasPrefix("삭제가 끝났는지 확인하지 못했습니다") == true }
        scan.open()
        await going?.value
        #expect(cutShort.screenRun?.isWaiting == false && box.exists("Caches/s/blob.bin"))
    }

    /// A row confirmed in the sheet goes only if, when its turn comes, the lists still hold it judged as the sheet showed it.
    @Test func aConfirmedRowJudgedOtherwiseWhenItsTurnComesIsKept() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        func row(_ name: String) throws -> CleanupCandidate {
            try box.file("Caches/\(name)/blob.bin")
            return readyRow(name, [ScanSupport.removal(box.root.appending(path: "Caches/\(name)"), root: root)])
        }
        let a = try row("a"), b = try row("b"), k = try row("k"), w = try row("w")
        let rows = Rows()
        // a: the latest scan found user data (still a choice, not ready) · b: gone from the lists · k: unchanged ·
        // w: its workspace is back, so a folder of it now guards the row.
        var watched = w
        watched.guards.watchPaths = [box.root.appending(path: "Workspace")]
        rows.before = ["a": CleanupCandidate(id: "a", name: "a", detail: "", symbol: "doc", bytes: 1,
                                             evidence: Evidence(verified: true, inUse: false, regenerable: true, userData: true),
                                             targets: a.targets, scannedAt: .now), "k": k, "w": watched]
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl")),
                                   latest: { rows.latest($0) })
        await runner.start([a, b, k, w], shown: [a, b, k, w], origin: .disk, animated: false) { _ in }?.value
        let outcomes = Dictionary(uniqueKeysWithValues: (runner.screenRun?.report?.items ?? []).map { ($0.id, $0.outcome) })
        #expect(outcomes["a"] == .skipped(CleanupExecutor.unchoosableRefusal) && outcomes["b"] == .skipped(CleanupExecutor.unchoosableRefusal))
        #expect(outcomes["k"] == .deleted && box.exists("Caches/a/blob.bin") && box.exists("Caches/b/blob.bin") && !box.exists("Caches/k/blob.bin"))
        #expect(outcomes["w"] == .skipped(CleanupExecutor.unchoosableRefusal) && box.exists("Caches/w/blob.bin"))
    }

    /// "완료" lights up once every step ticked, a moment before the report is back: pressed then, the panel closes when
    /// the report lands. Pressed while steps remain (the button is off), it does nothing.
    @Test func doneBeforeTheReportClosesThePanelOnceItLands() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        try box.file("Caches/a/blob.bin")
        let a = readyRow("a", [ScanSupport.removal(box.root.appending(path: "Caches/a"), root: root)])
        let gate = RunSettlingTests.Gate()
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl")),
                                   latest: { $0 == "a" ? a : nil }, settle: { await gate.wait() })
        let task = runner.start([a], shown: [a], origin: .disk, animated: false) { _ in }
        try await ProjectDiscoveryTests.until { gate.waiting }
        let token = try #require(runner.screenRun?.token)
        runner.closePanel(.disk)
        #expect(runner.screenRun?.panel != nil && runner.screenRun?.closeRequested == false)
        runner.update(token) { $0.panel?.done = 1 }
        runner.closePanel(.disk)
        #expect(runner.screenRun?.panel != nil && runner.screenRun?.closeRequested == true)
        gate.open()
        await task?.value
        #expect(runner.screenRun?.isOver == true && runner.screenRun?.panel == nil && runner.screenRun?.report != nil)
    }

    @Test func retryJudgesRowsOnAScanThatLandsAfterTheRescan() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let root = try box.folder("Caches")
        try box.file("Caches/a/blob.bin")
        let a = Self.stale(readyRow("a", [ScanSupport.removal(box.root.appending(path: "Caches/a"), root: root)]))
        let rows = Rows()
        rows.before = ["a": a]
        rows.after = ["a": readyRow("a", a.targets)]
        var settles = 0
        // Another scan in progress when the rescan returns lands now and makes the row one to look at again.
        let runner = CleanupRunner(executor: fixtureExecutor(roots: [root], audit: box.root.appending(path: "audit.jsonl")),
                                   latest: { rows.latest($0) }, settle: {
                                       settles += 1
                                       if settles == 2 {
                                           rows.after["a"] = CleanupCandidate(id: "a", name: "a", detail: "", symbol: "doc", bytes: 1,
                                                                              evidence: Evidence(verified: true, inUse: false, regenerable: true, userData: true),
                                                                              targets: a.targets, scannedAt: .now)
                                       }
                                   })
        await runner.start([a], shown: [a], origin: .disk, animated: false) { _ in rows.refreshed += 1 }?.value
        #expect(runner.screenRun?.report?.items.map(\.outcome) == [.skipped("다시 검사한 결과 판정이 바뀌어 다시 확인해야 합니다")])
        #expect(box.exists("Caches/a/blob.bin"))
    }
}

private extension Sandbox {
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }
}

/// A run too long to show row by row still says why rows were skipped: each reason with its count, the commonest first.
@Test func skippedRowsAreCountedByReason() {
    let tally = RunProgress.tally(["오래됨", "열린 파일", "오래됨", "겹침", "오래됨", "열린 파일"])
    #expect(tally.map { "\($0.reason) \($0.count)" } == ["오래됨 3", "열린 파일 2", "겹침 1"])
    #expect(RunProgress.tally([]).isEmpty)
}
