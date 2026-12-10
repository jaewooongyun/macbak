import SwiftUI

/// Connects the screens to the one executor and tells them whether a clean-up is running.
@MainActor
@Observable
final class CleanupRunner {
    private(set) var isRunning = false
    /// Set by `stop()` during a run; the executor asks it before each row, so the row being deleted finishes and none
    /// after it starts.
    private(set) var isStopping = false
    /// The run going is the loop's own (`runShallow`), not one a screen started while the loop waits for it; the menu
    /// footer's stop belongs to the loop's run only.
    private(set) var isLoopRun = false
    /// The run is waiting for a scan in progress and has deleted nothing yet; the run panel says so.
    private(set) var isSettling = false
    /// The clean-up a screen started, kept here rather than in the screen: leaving the screen while it runs loses neither
    /// its panel nor its result. nil once its result is dismissed.
    private(set) var screenRun: ScreenRun?
    /// Finished clean-ups of other screens that a newer one replaced, kept until their own screen closes them.
    private(set) var earlier: [Screen: ScreenRun] = [:]

    /// A clean-up a screen started.
    struct ScreenRun {
        let token = UUID()
        /// The screen that started it: the only one that shows its panel and result, and whose "완료" ends it.
        let origin: Screen
        let animated: Bool
        var panel: RunProgress?
        var report: CleanupExecutor.Report?
        /// The gain while simulators and runtimes are still being deleted in the background, and once they are gone.
        var settleText: String?
        /// Rows deleted so far.
        var deleted: Set<String> = []
        /// Between its two passes: scanning again before trying the stale rows once more.
        var isRescanning = false
        var stopRequested = false
        var isOver = false
        /// "완료" was pressed after the last step ticked but before the report came back: the panel closes once it does.
        var closeRequested = false
        /// Its background deletes are still being waited for; a newer clean-up ends that wait.
        var isWaiting = false

        mutating func record(_ result: CleanupExecutor.ItemResult) {
            if result.outcome.succeeded {
                deleted.insert(result.id)
                panel?.problems[result.id] = nil
            } else if let reason = result.outcome.reason {
                panel?.problems[result.id] = reason
            }
        }
    }

    /// A run goes, or a screen's clean-up is not over yet — it may be scanning again between its passes, deleting nothing.
    var isBusy: Bool { isRunning || screenRun.map { !$0.isOver } ?? false }
    @ObservationIgnored private let executor: CleanupExecutor
    /// The row as the screens hold it now, by id; the executor asks it just before deleting each row.
    @ObservationIgnored private let latest: @MainActor (String) -> CleanupCandidate?

    /// Waits for a scan in progress before a run starts.
    @ObservationIgnored private let settle: @MainActor () async -> Void
    /// Drops deleted rows from the lists every screen reads, once a run ends — whoever started it. Done in one place:
    /// the dashboard once only hid them in its own view, and the menu then offered them again.
    @ObservationIgnored private let forget: @MainActor (Set<String>) -> Void
    @ObservationIgnored private let background: BackgroundDeletion
    /// The wait for the latest run's background deletes; the next run cancels it, since its deletes would mix in.
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(executor: CleanupExecutor = CleanupExecutor(), latest: @escaping @MainActor (String) -> CleanupCandidate? = { _ in nil },
         settle: @escaping @MainActor () async -> Void = {}, forget: @escaping @MainActor (Set<String>) -> Void = { _ in },
         background: BackgroundDeletion = BackgroundDeletion()) {
        self.executor = executor
        self.latest = latest
        self.settle = settle
        self.forget = forget
        self.background = background
    }

    /// - Parameter shallow: the rows were not chosen one by one (the immediate clean-up, the loop), so each must still be
    ///   shallow, unchanged, just before it is deleted.
    /// - Parameter owner: the screen's clean-up this pass belongs to; any other run is refused until that one is over.
    /// - Parameter confirmed: the rows as a person confirmed them, by id. Each row goes only if the lists still hold it
    ///   judged the same way (`sameJudgement`) when its turn comes; otherwise the executor finds it no longer choosable.
    func run(_ items: [CleanupCandidate], shallow: Bool = false, byLoop: Bool = false, owner: UUID? = nil,
             confirmed: [String: CleanupCandidate]? = nil,
             progress: @escaping @MainActor @Sendable (CleanupExecutor.ItemResult) -> Void) async -> CleanupExecutor.Report {
        // Only the call that starts a run owns the flag; a second one must not clear it while the first still deletes.
        // A screen's clean-up scanning again between its passes holds the runner too: the menu or the loop deleting then
        // would mix into it.
        guard !isRunning, screenRun.map({ $0.isOver || $0.token == owner }) ?? true else {
            return CleanupExecutor.Report(refusal: "이미 정리하는 중입니다.")
        }
        isRunning = true
        // Its screen's clean-up was stopped before this pass could start: every row is skipped as stopped.
        if let owner, screenRun?.token == owner, screenRun?.stopRequested == true { isStopping = true }
        isLoopRun = byLoop
        waiting?.cancel()
        defer {
            isRunning = false
            isStopping = false
            isLoopRun = false
            isSettling = false
        }
        // Set before waiting: a scan asked for from now on waits until this run ends.
        isSettling = true
        await settle()
        isSettling = false
        let latest = latest
        let current: @MainActor (String) -> CleanupCandidate? = { id in
            let now = latest(id)
            guard let shown = confirmed?[id] else { return now }
            // Gone from the lists, or judged otherwise since the confirmation: a row with nothing to delete stands for it.
            guard let now, Self.sameJudgement(now, shown) else {
                var withdrawn = shown
                withdrawn.targets = []
                return withdrawn
            }
            return now
        }
        let report = await executor.run(items, latest: { id in await current(id) }, shallow: shallow,
                                        stop: { [weak self] in await self?.isStopping ?? true }) { result in await progress(result) }
        forget(Set(report.deleted.map(\.id)))
        return report
    }

    /// Waits until the simulators and runtimes `report` deleted are gone from the disk, telling `update` the gain in the
    /// panel's words as it grows; free space measured before that is only a part. Returns at once when there are none.
    func waitForBackground(_ report: CleanupExecutor.Report, update: @escaping @MainActor @Sendable (String) -> Void) async {
        guard !report.pending.isEmpty else { return }
        await beginWaiting(report, update: update).value
    }

    /// Starts that wait and registers it in this same turn, so the next run cancels it.
    /// - Parameter cancelled: told the words for a wait the next run cut short; nil says nothing, for a panel that may
    ///   already be that run's.
    /// - Parameter ended: told the last words instead of `update`, whether the wait settled or was cut short.
    private func beginWaiting(_ report: CleanupExecutor.Report, update: @escaping @MainActor @Sendable (String) -> Void,
                              cancelled: (@MainActor @Sendable (String) -> Void)? = nil,
                              ended: (@MainActor @Sendable (String) -> Void)? = nil) -> Task<Void, Never> {
        let background = background, before = report.freeBefore
        update(BackgroundDeletion.text(.waiting, freeBefore: before, free: report.freeAfter))
        let task = Task {
            // Off the main actor: `wait` is nonisolated and only comes back here to update the panel.
            let result = await background.wait(for: report.pending, free: report.freeAfter) { free in
                await update(BackgroundDeletion.text(.waiting, freeBefore: before, free: free))
            }
            guard let result else { return }
            let text = BackgroundDeletion.text(result.state, freeBefore: before, free: result.free)
            if let ended { ended(text) } else if result.state == .cancelled { cancelled?(text) } else { update(text) }
        }
        waiting = task
        return task
    }

    /// Stops the run going, whoever started it (a screen, the menu, the loop), after the row being deleted. A screen's
    /// clean-up stopped between its passes ends at once, its stale rows left.
    func stop() {
        if isRunning { isStopping = true }
        guard var run = screenRun, !run.isOver else { return }
        run.stopRequested = true
        screenRun = run
        if run.isRescanning, let report = run.report {
            finish(run.token, Self.merged(report, CleanupExecutor.Report(), left: Self.left(report, CleanupExecutor.stopRefusal)))
            // Now, in this turn, not when the scan lands: a run starting next must find this wait to cancel.
            startSettling(run.token)
        }
    }

    /// Starts a clean-up a screen confirmed. Rows the executor refuses only because their scan is too old are scanned
    /// again with `refresh` and tried once more, when the new scan still judges them as the confirmation showed them.
    /// - Parameters:
    ///   - items: the confirmed rows as the lists hold them now.
    ///   - shown: the rows as the confirmation sheet showed them.
    ///   - refresh: scans again what the stale rows (their ids) came from.
    /// - Returns: the clean-up, to wait for; nil, starting nothing, while another run goes or another screen's clean-up
    ///   is not over.
    @discardableResult
    func start(_ items: [CleanupCandidate], shown: [CleanupCandidate], origin: Screen, animated: Bool,
               refresh: @escaping @MainActor ([String]) async -> Void) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        // Taken in this turn of the main actor, before anything else can start a run.
        let run = ScreenRun(origin: origin, animated: animated, panel: RunProgress(steps: items.map(\.runStep)))
        withAnimation(animated ? Theme.morph : nil) {
            if var last = screenRun, last.origin != origin {
                // The new run ends its wait for background deletes: say it was not seen through, not "still deleting".
                if last.isWaiting, let report = last.report {
                    last.settleText = BackgroundDeletion.text(.cancelled, freeBefore: report.freeBefore, free: report.freeAfter)
                    last.panel?.outcome = last.settleText
                    last.isWaiting = false
                }
                earlier[last.origin] = last
            }
            earlier[origin] = nil
            screenRun = run
        }
        return Task { await drive(run.token, items, shown: shown, refresh: refresh) }
    }

    /// The latest clean-up started from `origin`, going or kept until that screen closes it.
    func screenRun(for origin: Screen) -> ScreenRun? {
        screenRun?.origin == origin ? screenRun : earlier[origin]
    }

    /// The panel's "완료" on `origin`'s screen: the panel closes and the result stays for the board's banner.
    func closePanel(_ origin: Screen) {
        guard let run = screenRun(for: origin) else { return }
        guard run.isOver else {
            if run.panel?.finished == true { update(run.token) { $0.closeRequested = true } }
            return
        }
        withAnimation(run.animated ? Theme.morph : nil) {
            if screenRun?.token == run.token { screenRun?.panel = nil } else { earlier[origin]?.panel = nil }
        }
    }

    /// The result banner's "닫기" on `origin`'s screen.
    func dismissResult(_ origin: Screen) {
        guard let run = screenRun(for: origin), run.isOver else { return }
        withAnimation(run.animated ? .smooth : nil) {
            if screenRun?.token == run.token { screenRun = nil } else { earlier[origin] = nil }
        }
    }

    private func drive(_ token: UUID, _ items: [CleanupCandidate], shown: [CleanupCandidate],
                       refresh: @MainActor ([String]) async -> Void) async {
        let stale = CleanupExecutor.Outcome.skipped(CleanupExecutor.staleRefusal)
        let confirmed = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let first = await run(items, owner: token, confirmed: confirmed) { [weak self] result in
            self?.update(token) { run in
                if result.outcome == stale {
                    run.panel?.held.insert(result.id)
                    run.panel?.problems[result.id] = "다시 검사한 뒤 다시 지웁니다"
                } else {
                    run.record(result)
                }
                run.panel?.done += 1
            }
        }
        let held = first.items.filter { $0.outcome == stale }.map(\.id)
        if first.refusal != nil || held.isEmpty { return await finishing(token, first) }
        guard screenRun?.token == token, screenRun?.stopRequested == false else {
            return await finishing(token, Self.merged(first, CleanupExecutor.Report(), left: Self.left(first, CleanupExecutor.stopRefusal)))
        }
        update(token) {
            $0.report = first
            $0.isRescanning = true
        }
        await refresh(held)
        // A scan started elsewhere meanwhile lands first, so the rows are judged on it and the second pass, finding none
        // in progress, deletes on that same judgement.
        await settle()
        // Stopped meanwhile: `stop()` has already ended it and waits for its background deletes.
        guard let current = screenRun, current.token == token, !current.isOver else { return }
        let (retry, left) = Self.retry(held, shown: shown, overlapping: first.overlapping, latest: latest)
        // Rows left now are settled now, not once the rows tried again are done.
        update(token) { run in
            run.isRescanning = false
            for (id, reason) in left {
                run.panel?.held.remove(id)
                run.panel?.problems[id] = reason
            }
        }
        var second = CleanupExecutor.Report()
        if !retry.isEmpty {
            second = await run(retry, owner: token, confirmed: confirmed) { [weak self] result in
                self?.update(token) {
                    $0.panel?.held.remove(result.id)
                    $0.record(result)
                }
            }
        }
        await finishing(token, Self.merged(first, second, left: left))
    }

    private func finishing(_ token: UUID, _ report: CleanupExecutor.Report) async {
        finish(token, report)
        await settling(token)
    }

    /// Ends the clean-up with its final report: rows held for a second try show how it went, and the panel can close.
    private func finish(_ token: UUID, _ report: CleanupExecutor.Report) {
        update(token) { run in
            guard !run.isOver else { return }
            if let refusal = report.refusal, let steps = run.panel?.steps {
                run.panel?.problems = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, refusal) })
                run.panel?.done = steps.count
            }
            for item in report.items where run.panel?.held.contains(item.id) == true { run.record(item) }
            run.panel?.held = []
            run.panel?.outcome = report.refusal ?? report.gainText
            run.report = report
            run.isRescanning = false
            run.isOver = true
            if run.closeRequested { run.panel = nil }
        }
    }

    /// Waits for the background deletes of the clean-up's final report, telling its panel and banner as they go.
    private func settling(_ token: UUID) async {
        await startSettling(token)?.value
    }

    /// Registers that wait in this turn and returns it; nil when there is nothing to wait for. A wait another run cuts
    /// short says so on this clean-up's result, which no longer claims to be deleting.
    @discardableResult
    private func startSettling(_ token: UUID) -> Task<Void, Never>? {
        guard let run = screenRun, run.token == token, let report = run.report, !report.pending.isEmpty else { return nil }
        update(token) { $0.isWaiting = true }
        let say: @MainActor @Sendable (String) -> Void = { [weak self] text in
            self?.update(token) {
                $0.settleText = text
                $0.panel?.outcome = text
            }
        }
        // The last words and the end of the wait in one change: a clean-up started between them would keep the result
        // and overwrite words already final.
        let wait = beginWaiting(report, update: say) { [weak self] text in
            self?.update(token) {
                $0.settleText = text
                $0.panel?.outcome = text
                $0.isWaiting = false
            }
        }
        return Task { [weak self] in
            await wait.value
            self?.update(token) { $0.isWaiting = false }
        }
    }

    /// Changes the clean-up `token` started, if it is still the latest one: a late update from an earlier one, as its
    /// background deletes are measured, is dropped.
    func update(_ token: UUID, _ change: (inout ScreenRun) -> Void) {
        guard var run = screenRun, run.token == token else { return }
        withAnimation(run.animated ? .snappy(duration: 0.25) : nil) {
            change(&run)
            screenRun = run
        }
    }

    /// The stale rows to try again after scanning again: still listed, choosable, with the same targets, and judged on
    /// the same grounds as the confirmation showed them; one the new scan no longer vouches for (`trusted`, as when a
    /// document turned up inside) waits for a new confirmation. A row the first pass found overlapping another is left
    /// too: tried alone, the executor would not see the other row, and deleting the outer folder would take both.
    /// - Parameter overlapping: the first pass's own overlap set, so no path is resolved again on the main actor.
    static func retry(_ held: [String], shown: [CleanupCandidate], overlapping: Set<String>,
                      latest: @MainActor (String) -> CleanupCandidate?) -> (rows: [CleanupCandidate], left: [String: String]) {
        let seen = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [CleanupCandidate] = [], left: [String: String] = [:]
        for id in held {
            guard let before = seen[id], let now = latest(id), now.isSelectable, now.targets == before.targets else {
                left[id] = CleanupExecutor.unchoosableRefusal
                continue
            }
            if !Self.sameJudgement(now, before) {
                left[id] = "다시 검사한 결과 판정이 바뀌어 다시 확인해야 합니다"
            } else if overlapping.contains(id) {
                left[id] = CleanupExecutor.overlapRefusal
            } else {
                rows.append(now)
            }
        }
        return (rows, left)
    }

    /// The lists still offer `now` as `shown` was confirmed: choosable, the same targets, judged on the same grounds, and
    /// guarded by the same folders, apps and tools — the executor checks the confirmed row's guards, so a workspace a
    /// newer scan found again must not go unwatched.
    static func sameJudgement(_ now: CleanupCandidate, _ shown: CleanupCandidate) -> Bool {
        now.isSelectable && now.targets == shown.targets && now.evidence == shown.evidence && now.manualOnly == shown.manualOnly
            && now.reproved == shown.reproved && now.trusted == shown.trusted
            && Set(now.guards.watchPaths) == Set(shown.guards.watchPaths) && Set(now.guards.bundleIDs) == Set(shown.guards.bundleIDs)
            && Set(now.guards.toolIDs) == Set(shown.guards.toolIDs) && Set(now.guards.processNames) == Set(shown.guards.processNames)
    }

    /// The stale rows of `report`, each left with `reason`.
    static func left(_ report: CleanupExecutor.Report, _ reason: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: report.items.filter { $0.outcome == .skipped(CleanupExecutor.staleRefusal) }.map { ($0.id, reason) })
    }

    /// The two passes as one report: each row tried again, or left after the scan, has its second result; free space is
    /// measured from before the first pass to after the second; background deletes are both passes'. A second pass
    /// refused as a whole leaves every row it would have tried with that reason.
    static func merged(_ first: CleanupExecutor.Report, _ second: CleanupExecutor.Report, left: [String: String]) -> CleanupExecutor.Report {
        let again = Dictionary(second.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var report = first
        report.items = first.items.map { item in
            if let result = again[item.id] { return result }
            let reason = left[item.id] ?? (item.outcome == .skipped(CleanupExecutor.staleRefusal) ? second.refusal : nil)
            return reason.map { CleanupExecutor.ItemResult(id: item.id, name: item.name, bytes: item.bytes, outcome: .skipped($0)) } ?? item
        }
        if !second.items.isEmpty { report.freeAfter = second.freeAfter }
        report.pending += second.pending
        return report
    }

    /// The shallow clean-up the loop runs: only rows a source vouches for, through the same checks as any run. Returns
    /// what was deleted, or nil when it failed: the run was refused (another run going, no audit record), or there were
    /// rows and not one could be deleted (open-file list unreadable, stopped before the first). Neither is "nothing".
    func runShallow(_ rows: [CleanupCandidate]) async -> [CleanupExecutor.ItemResult]? {
        let shallow = rows.filter(\.isShallow)
        guard !shallow.isEmpty else { return [] }
        let report = await run(shallow, shallow: true, byLoop: true) { _ in }
        guard report.refusal == nil, !report.deleted.isEmpty else { return nil }
        return report.deleted
    }
}

/// Candidates grouped by status, with selection, a floating selection bar, a confirmation listing exactly what goes, and
/// the real run ticking off each item as it is deleted or skipped.
/// - Note: When rows come or go, or their verdicts change, the ticks the person left stay and only new or newly ready
///   rows start ticked; see `kept` and `reselect`.
/// What a board's head reads of its ticks, and the one way it may change them: through the board's own rules.
struct BoardSelection {
    let selectedBytes: Int64
    let selected: Set<String>
    /// Ticks may change now: no clean-up panel on this screen and the runner idle.
    let enabled: Bool
    /// Ticks (`true`) or unticks rows; answers why a row was not ticked, by id.
    let choose: @MainActor ([CleanupCandidate], Bool) -> [String: String]
}

struct CleanupBoard<Header: View>: View {
    let candidates: [CleanupCandidate]
    let title: String
    /// A scan is running: while no row has arrived yet, the list's place shows that instead of standing empty.
    var scanning = false
    /// The screen showing the board: a clean-up started here shows its panel and result only here.
    let origin: Screen
    /// Scans again what the rows with these ids came from, for a clean-up's second try at rows its scan was too old for.
    let refresh: @MainActor ([String]) async -> Void
    /// Called after a run, so the owner can scan again and show what is left.
    var onFinished: () -> Void = {}
    let header: (_ selection: BoardSelection) -> Header

    private struct Pending: Identifiable {
        let id = UUID()
        let items: [CleanupCandidate]
    }

    @Environment(CleanupRunner.self) private var runner
    @Environment(CleanupCoordinator.self) private var cleanup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: Set<String>
    @State private var pending: Pending?
    /// Long protected groups start folded: hundreds of rows nobody can tick would bury the ones that matter.
    @State private var unfolded: Set<CleanupStatus> = []
    /// The kinds opened inside each group ("<status>-<kind>"); every kind starts folded. Folding never changes the ticks.
    @State private var expanded: Set<String> = []
    /// The kinds listing all their rows, past the first `pageSize`.
    @State private var showingAll: Set<String> = []
    /// What each row a person ticked would delete, as it was when ticked: a later scan that changed it unticks it.
    @State private var tickedTargets: [String: [CleanupTarget]] = [:]
    /// Why some ticks were taken back when "정리…" was pressed.
    @State private var untickedNotice: String?

    /// A group longer than this starts folded when nothing in it can be ticked.
    private static var foldAbove: Int { 6 }
    /// The rows a kind lists before "N개 더 보기".
    private static var pageSize: Int { 10 }

    init(candidates: [CleanupCandidate], title: String, origin: Screen, scanning: Bool = false,
         refresh: @escaping @MainActor ([String]) async -> Void, onFinished: @escaping () -> Void = {},
         @ViewBuilder header: @escaping (_ selection: BoardSelection) -> Header) {
        self.candidates = candidates
        self.title = title
        self.origin = origin
        self.scanning = scanning
        self.refresh = refresh
        self.onFinished = onFinished
        self.header = header
        _selected = State(initialValue: Self.preselected(candidates).subtracting(Self.shared(candidates)))
    }

    nonisolated static func preselected(_ candidates: [CleanupCandidate]) -> Set<String> {
        Set(candidates.filter(\.isPreselected).map(\.id))
    }

    /// Ids two rows share (two paths differing only in case on a case-sensitive volume): a tick could not tell them
    /// apart, so neither is ever ticked by itself. Taken off the ticks, not off `preselected`, so a row a person
    /// unticked is not ticked again when the other row goes.
    nonisolated static func shared(_ rows: [CleanupCandidate]) -> Set<String> {
        Set(Dictionary(rows.map { ($0.id, 1) }, uniquingKeysWith: +).filter { $0.value > 1 }.keys)
    }

    /// The clean-up started from this screen, which the runner keeps while the person is on other screens.
    private var mine: CleanupRunner.ScreenRun? { runner.screenRun(for: origin) }
    private var panel: RunProgress? { mine?.panel }
    /// Rows deleted while the panel is open; once it closes they are gone from the lists, and a row scanned back under
    /// the same id shows again.
    private var cleaned: Set<String> { panel == nil ? [] : mine?.deleted ?? [] }
    private var remaining: [CleanupCandidate] { candidates.filter { !cleaned.contains($0.id) } }
    /// Never a row whose id another row shares, however it came to be ticked: a tick cannot tell the two apart.
    private var selectedItems: [CleanupCandidate] {
        let current = remaining
        let shared = Self.shared(current)
        return current.filter { selected.contains($0.id) && $0.isSelectable && !shared.contains($0.id) }
    }
    private var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    private var selection: BoardSelection {
        BoardSelection(selectedBytes: selectedBytes, selected: selected, enabled: panel == nil && !runner.isBusy) { rows, on in
            choose(rows, on)
        }
    }

    /// The one change a board's head may make to the ticks, checked when it is made: nothing while a clean-up runs or
    /// shows here, only rows that may be ticked now, and none whose paths cross a row already ticked (a run would refuse
    /// both).
    private func choose(_ rows: [CleanupCandidate], _ on: Bool) -> [String: String] {
        guard panel == nil, !runner.isBusy else { return Dictionary(rows.map { ($0.id, "정리하는 중이라 바꿀 수 없습니다") }, uniquingKeysWith: { a, _ in a }) }
        let before = selected
        let current = remaining
        let (next, refused) = Self.chosen(rows, on: on, selected: selected, current: current)
        withAnimation(reduceMotion ? nil : .smooth) { selected = next }
        let byID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for row in rows {
            // Only a tick made now records what it would delete: an earlier tick keeps what the person saw then.
            if on, !before.contains(row.id), next.contains(row.id), let now = byID[row.id] {
                tickedTargets[row.id] = now.targets
            }
            if !on { tickedTargets[row.id] = nil }
        }
        return refused
    }

    /// The ticks after a head asked to tick or untick `rows`, and why any was not ticked. A row is ticked only as it was
    /// shown: one a later scan changed, or one whose id two rows share, is refused rather than ticked unseen.
    nonisolated static func chosen(_ rows: [CleanupCandidate], on: Bool, selected: Set<String>,
                       current: [CleanupCandidate]) -> (selected: Set<String>, refused: [String: String]) {
        guard on else { return (selected.subtracting(rows.map(\.id)), [:]) }
        let byID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let count = Dictionary(current.map { ($0.id, 1) }, uniquingKeysWith: +)
        var next = selected, refused: [String: String] = [:]
        // The ticked rows' paths, kept as rows are ticked rather than gathered again for each one.
        var others = current.filter { next.contains($0.id) }.flatMap { $0.targets.map { ProjectDiscovery.key($0.path) } }
        for row in rows {
            if next.contains(row.id) { continue }
            guard let now = byID[row.id], now.isSelectable else { refused[row.id] = "지금은 고를 수 없습니다"; continue }
            if count[row.id, default: 0] > 1 { refused[row.id] = "같은 이름의 다른 항목이 있어 고를 수 없습니다"; continue }
            if now.targets != row.targets { refused[row.id] = "다시 검사해 바뀌었습니다. 바뀐 내용을 보고 다시 고르세요"; continue }
            if CleanupCoordinator.clashes(now, others) { refused[row.id] = "고른 다른 항목과 경로가 겹칩니다"; continue }
            next.insert(now.id)
            others += now.targets.map { ProjectDiscovery.key($0.path) }
        }
        return (next, refused)
    }

    /// Ticked rows whose targets a later scan changed: what the person saw when ticking is not what would go now.
    nonisolated static func changedSinceTicked(_ items: [CleanupCandidate], ticked: [String: [CleanupTarget]]) -> [CleanupCandidate] {
        items.filter { item in ticked[item.id].map { $0 != item.targets } ?? false }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(selection).riseIn(0)
                intro.riseIn(1)
                if let untickedNotice {
                    Text(untickedNotice).font(.callout).foregroundStyle(.secondary)
                }
                if let mine, let report = mine.report, mine.panel == nil {
                    resultBanner(report, settleText: mine.settleText).transition(.move(edge: .top).combined(with: .opacity))
                }
                if remaining.isEmpty && scanning {
                    ProgressView("검사하는 중…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
                ForEach(Array(CleanupStatus.allCases.enumerated()), id: \.element) { index, status in
                    let items = Self.listed(status, remaining.filter { $0.verdict.status == status })
                    if !items.isEmpty { section(status, items).riseIn(2 + index) }
                }
                // Rows with nothing to delete, outside every group: nobody decides on them.
                let sizeOnly = remaining.filter { $0.verdict.status.isChoosable && $0.targets.isEmpty }
                if !sizeOnly.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("크기만 보여 주는 것").font(.headline).foregroundStyle(.secondary)
                        rows(sizeOnly, key: "sizeOnly", showsIcon: true, showsReason: false)
                            .padding(4)
                            .background(CardBackground())
                    }
                    .riseIn(2 + CleanupStatus.allCases.count)
                }
            }
            .readableColumn()
        }
        .softScrollEdges()
        // Floats over the list: rows scroll underneath, which is what the glass is for.
        .floatingBottomBar {
            selectionBar
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 18)
        }
        .sheet(item: $pending) { pending in
            ConfirmCleanupSheet(items: pending.items, busy: runner.isBusy) {
                runner.start(CleanupCandidate.stillCurrent(pending.items, in: candidates), shown: pending.items, origin: origin,
                             animated: !reduceMotion, refresh: refresh) != nil
            }
        }
        // Rows came or went, as when the expanded scan adds its rows minutes after the usual ones.
        .onChange(of: candidates.map(\.id)) { before, _ in
            guard panel == nil else { return }
            selected = Self.kept(selected, idsBefore: before, rows: candidates)
        }
        // A row deleted is no longer ticked.
        .onChange(of: mine?.deleted ?? []) { _, deleted in
            selected.subtract(deleted)
        }
        // The same rows with new verdicts, as when the on-device model has looked: the ids stay, the ticks follow.
        .onChange(of: Self.preselected(candidates)) { before, _ in
            selected = Self.reselect(selected, preselectedBefore: before, rows: candidates)
        }
    }

    /// The ticks after verdicts changed on the same rows: a row that has just become ready is ticked, a row that can no
    /// longer be chosen or that now waits for a hand pick is unticked, and a tick the person removed stays removed.
    nonisolated static func reselect(_ selected: Set<String>, preselectedBefore: Set<String>, rows: [CleanupCandidate]) -> Set<String> {
        let selectable = Set(rows.filter(\.isSelectable).map(\.id))
        let now = preselected(rows)
        return selected.subtracting(preselectedBefore.subtracting(now)).union(now.subtracting(preselectedBefore)).intersection(selectable)
            .subtracting(shared(rows))
    }

    /// The run panel's words: while the run waits for a scan in progress it says it will delete once that ends, and
    /// while it scans again for rows whose scan was too old, that it deletes them after.
    static func wording(settling: Bool, rescanning: Bool = false) -> RunWording {
        let cleanup = RunWording.cleanup
        if rescanning { return RunWording(running: "다시 검사한 뒤 지웁니다", finished: cleanup.finished, note: cleanup.note, symbol: cleanup.symbol) }
        return settling ? RunWording(running: "진행 중인 검사가 끝나면 지웁니다", finished: cleanup.finished, note: cleanup.note,
                                     symbol: cleanup.symbol) : cleanup
    }

    /// The ticks after rows came or went: ticks on rows still listed stay as the person left them, a new row ticked to
    /// begin with is ticked, and a row that can no longer be chosen is unticked.
    nonisolated static func kept(_ selected: Set<String>, idsBefore: [String], rows: [CleanupCandidate]) -> Set<String> {
        let selectable = Set(rows.filter(\.isSelectable).map(\.id))
        return selected.union(preselected(rows).subtracting(idsBefore)).intersection(selectable).subtracting(shared(rows))
    }

    private var intro: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title2.weight(.semibold))
            InfoButton(text: Self.info)
        }
    }

    /// The board's ⓘ: what each group holds, what "≥" means, and that the on-device model's rows start unticked.
    static var info: String {
        (CleanupStatus.allCases.map { "\($0.title): \($0.groupNote)" }
            + ["≥는 크기를 끝까지 재지 못해 실제로는 그보다 크다는 뜻입니다.",
               "기기 AI가 더한 항목은 미리 체크하지 않습니다."]).joined(separator: "\n\n")
    }

    /// The rows a group lists and counts in its head: in the groups a person picks from, only rows with something to
    /// delete; rows shown for information only go below every group, so its total is what ticking could free. The other
    /// groups list every row, a running AI job included.
    static func listed(_ status: CleanupStatus, _ rows: [CleanupCandidate]) -> [CleanupCandidate] {
        status.isChoosable ? rows.filter { !$0.targets.isEmpty } : rows
    }

    private func resultBanner(_ report: CleanupExecutor.Report, settleText: String?) -> some View {
        let deleted = report.deleted
        let skipped = report.items.count - deleted.count
        return HStack(spacing: 14) {
            Image(systemName: report.refusal == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(report.refusal == nil ? .green : .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(report.refusal ?? "\(deleted.count)개 지움" + (skipped > 0 ? " · \(skipped)개 건너뜀" : ""))
                    .font(.headline)
                if report.refusal == nil {
                    Text(settleText ?? report.gainText).font(.callout).foregroundStyle(.secondary)
                    ReasonTally(reasons: report.items.filter { !$0.outcome.succeeded }.compactMap(\.outcome.reason))
                }
            }
            Spacer()
            Button("닫기") { runner.dismissResult(origin) }
                .glassAction()
        }
        .padding(16)
        .background(CardBackground())
    }

    /// A group's head and its rows, `listed` already narrowed to what the group counts.
    private func section(_ status: CleanupStatus, _ listed: [CleanupCandidate]) -> some View {
        let foldable = listed.count > Self.foldAbove && !listed.contains(where: \.isSelectable)
        let folded = foldable && !unfolded.contains(status)
        let added = status == .review ? listed.filter { $0.aiEvidence != nil }.count : 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                StatusTag(status).font(.headline)
                Text("\(listed.count)개 · \(listed.reduce(0) { $0 + $1.bytes }.diskText)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                if added > 0 {
                    Text("기기 AI가 더한 \(added)개 포함").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if foldable {
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth) {
                            if folded { unfolded.insert(status) } else { unfolded.remove(status) }
                        }
                    } label: {
                        Label(folded ? "모두 보기" : "접기", systemImage: folded ? "chevron.down" : "chevron.up")
                            .labelStyle(.titleAndIcon)
                            .font(.callout)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if status == .protected { askAll(listed) }
            if folded {
                foldedSummary(listed)
            } else {
                kinds(status, listed)
            }
        }
    }

    /// A group's rows folded by kind; a group holding one kind lists its rows straight away.
    @ViewBuilder
    private func kinds(_ status: CleanupStatus, _ items: [CleanupCandidate]) -> some View {
        let groups = CleanupKind.grouped(items)
        if groups.count <= 1 {
            rows(groups.first?.rows ?? items, key: "\(status)", showsIcon: true)
                .padding(4)
                .background(CardBackground())
        } else {
            VStack(spacing: 0) {
                ForEach(groups, id: \.kind) { group in
                    let key = "\(status)-\(group.kind)"
                    kindRow(status, group.kind, group.rows, open: expanded.contains(key)) {
                        withAnimation(reduceMotion ? nil : .smooth) {
                            if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
                        }
                    }
                    if expanded.contains(key) {
                        rows(group.rows, key: key, showsIcon: false).padding(.leading, 28)
                    }
                    if group.kind != groups.last?.kind { Divider().padding(.leading, 14) }
                }
            }
            .padding(4)
            .background(CardBackground())
        }
    }

    /// One kind inside a group: a tick for its rows that may go without a look (mixed when some are ticked), then its
    /// name, count and size; a click elsewhere opens or folds its rows. Rows to check or to pick by hand keep their own
    /// tick: one tick here must not queue a deletion whose row stayed folded.
    private func kindRow(_ status: CleanupStatus, _ kind: CleanupKind, _ items: [CleanupCandidate], open: Bool,
                         toggle: @escaping () -> Void) -> some View {
        let choosable = panel == nil ? items.filter(\.isPreselected) : []
        let manual = status == .ready ? items.filter { $0.manualOnly && $0.isSelectable }.count : 0
        return HStack(spacing: 14) {
            if choosable.isEmpty {
                Color.clear.frame(width: 14, height: 1)
            } else {
                Toggle(sources: choosable.map { binding(for: $0.id) }, isOn: \.self) { Text(kind.title) }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
            }
            Button(action: toggle) {
                HStack(spacing: 14) {
                    Image(systemName: kind.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 28)
                    Text(kind.title).font(.body.weight(.medium))
                    if manual > 0 {
                        Text("직접 고를 것 \(manual)개").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 16)
                    Text("\(items.count)개 · \(items.contains(where: \.lowerBound) ? "≥ " : "")\(items.reduce(0) { $0 + $1.bytes }.diskText)")
                        .font(.body.monospacedDigit())
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(kind.title) \(items.count)개")
            .accessibilityValue(open ? "펼침" : "접힘")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    /// The rows themselves, the first `pageSize` until "N개 더 보기", laid out lazily: a real scan lists a few hundred,
    /// and laying them all out on every scroll or hover pinned the main thread.
    private func rows(_ items: [CleanupCandidate], key: String, showsIcon: Bool, showsReason: Bool = true) -> some View {
        let shown = showingAll.contains(key) ? items : Array(items.prefix(Self.pageSize))
        let inset: CGFloat = showsIcon ? 82 : 42
        return LazyVStack(spacing: 0) {
            ForEach(shown) { item in
                CandidateRow(item: item, isOn: binding(for: item.id), selectable: item.isSelectable && panel == nil,
                             showsIcon: showsIcon, showsReason: showsReason)
                    .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .trailing).combined(with: .opacity)))
                if item.id != shown.last?.id || shown.count < items.count { Divider().padding(.leading, inset) }
            }
            if shown.count < items.count {
                Button("\(items.count - shown.count)개 더 보기") {
                    withAnimation(reduceMotion ? nil : .smooth) { _ = showingAll.insert(key) }
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, inset)
                .padding(.vertical, 10)
            }
        }
    }

    /// The protected group's folders nothing could tell, and the button handing the largest to the on-device model; the
    /// rows may sit folded, so why the last asking got no answer shows here too.
    @ViewBuilder
    private func askAll(_ items: [CleanupCandidate]) -> some View {
        let ids = Set(items.map(\.id))
        let askable = cleanup.askable.filter { ids.contains($0.id) }
        let unsure = items.filter(CacheRules.isUnsure)
        // The advisor reads the disk's folders: a board holding none of them (AI storage) does not show its progress.
        let progress = unsure.isEmpty && askable.isEmpty ? nil : cleanup.advisor.progress
        if !unsure.isEmpty || progress != nil {
            HStack(spacing: 10) {
                if !unsure.isEmpty {
                    Text("무엇인지 모르는 폴더 \(unsure.count)개 · \(unsure.reduce(0) { $0 + $1.bytes }.diskText)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let progress {
                    ProgressView().controlSize(.small)
                    Text("무엇인지 모르는 폴더를 기기 AI가 보는 중 \(progress.done)/\(progress.total)")
                        .font(.callout).foregroundStyle(.secondary)
                } else if !askable.isEmpty {
                    Button("기기 AI에게 묻기(큰 것부터 \(min(askable.count, RuleAdvisor.batchLimit))개)") {
                        cleanup.ask(Set(askable.map(\.id)))
                    }
                    .glassAction()
                }
            }
            if progress == nil, let reason = askable.lazy.compactMap({ row -> String? in
                guard let input = row.askInput, case .unavailable(let reason)? = cleanup.advisor.answer(for: row.id, input: input) else { return nil }
                return reason
            }).first {
                Text(reason).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// A folded group: its three largest rows by name and size, so what is kept is visible without the full list.
    private func foldedSummary(_ items: [CleanupCandidate]) -> some View {
        let largest = Array(items.sorted { $0.bytes > $1.bytes }.prefix(3))
        return compactRows(largest, more: items.count - largest.count)
    }

    /// A folded group's largest rows as single quiet lines with no tick.
    private func compactRows(_ items: [CleanupCandidate], more: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    // The list rows' columns: the checkbox's room, then the 28pt icon, so the icons line up with the rows above.
                    HStack(spacing: 14) {
                        Color.clear.frame(width: 14, height: 1)
                        Image(systemName: item.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 28)
                        Text(item.name).font(.callout.weight(.medium)).lineLimit(1)
                        Text(item.reasonText).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 8)
                        Text((item.lowerBound ? "≥ " : "") + item.bytes.diskText).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    // A row kept here can still be cleaned by its own tool; the way to do it stays visible when folded.
                    if let command = item.toolCommand {
                        CommandChip(command: command).padding(.leading, 14 + 14 + 28 + 14)
                    }
                }
            }
            if more > 0 {
                Text("그 밖에 \(more)개").font(.callout).foregroundStyle(.tertiary)
                    .padding(.leading, 14 + 14 + 28 + 14)
            }
        }
        // The list's card inset (4) plus the row's own (14).
        .padding(.vertical, 14)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground())
    }

    /// The selection total in a glass capsule beside the action; confirming morphs the capsule into the run panel.
    private var selectionBar: some View {
        let reviewCount = selectedItems.filter { $0.verdict.status == .review }.count
        return RunBar(
            actionTitle: "정리…",
            canRun: !selectedItems.isEmpty && !runner.isBusy,
            run: panel,
            wording: Self.wording(settling: runner.isSettling, rescanning: mine?.isRescanning == true),
            total: { Int64($0).diskText },
            start: {
                // A tick whose row a scan changed since is taken back, to be looked at again.
                let changed = Self.changedSinceTicked(selectedItems, ticked: tickedTargets)
                if !changed.isEmpty {
                    selected.subtract(changed.map(\.id))
                    for row in changed { tickedTargets[row.id] = nil }
                    untickedNotice = "다시 검사해 지울 대상이 바뀐 \(changed.count)개는 체크를 풀었습니다. 확인하고 다시 고르세요."
                    return
                }
                untickedNotice = nil
                pending = Pending(items: selectedItems)
            },
            close: {
                runner.closePanel(origin)
                onFinished()
            },
            stop: { runner.stop() },
            stopping: runner.isStopping
        ) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(selectedBytes.diskText)
                        .font(Theme.numeral(20))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(selectedBytes)))
                    Text("\(selectedItems.count)개 선택").font(.callout).foregroundStyle(.secondary)
                }
                if reviewCount > 0 {
                    Divider().frame(height: 28)
                    StatusTag(title: "\(CleanupStatus.review.title) \(reviewCount)개 포함", symbol: CleanupStatus.review.symbol, tint: CleanupStatus.review.tint)
                        .font(.callout)
                        .transition(.opacity)
                }
                // Another screen's clean-up, the menu's or the loop's holds the runner: say why "정리…" is off.
                if runner.isBusy && panel == nil {
                    Divider().frame(height: 28)
                    Text("다른 곳에서 정리하는 중입니다").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: reviewCount > 0)
        .animation(reduceMotion ? nil : .smooth, value: selectedBytes)
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { isOn in
                // The list's ticks go through the same checks as the map's: a row crossing one already ticked is not.
                guard let row = remaining.first(where: { $0.id == id }) else { return }
                let refused = choose([row], isOn)
                if let reason = refused[id] { untickedNotice = "\(row.name): \(reason)" }
            }
        )
    }
}

/// The last look before deleting: every item with where it is and how big, a warning when choices are included, and
/// a destructive button that is not the default, so Return cannot delete by accident.
struct ConfirmCleanupSheet: View {
    let items: [CleanupCandidate]
    /// Another clean-up (another screen's, the menu's or the loop's) started while this was open: nothing can start now.
    var busy = false
    /// Starts the clean-up; false when another one took the runner first, and the sheet stays to say so.
    let confirm: () -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        // Rows never ticked to begin with: ones to look at, and ones only a person picks (app copies, recordings).
        let review = items.filter { !$0.isPreselected }.count
        VStack(alignment: .leading, spacing: 16) {
            Label("\(items.count)개를 지웁니다", systemImage: "trash")
                .font(.title2.weight(.semibold))
            Text("휴지통을 거치지 않고 바로 지우며 되돌릴 수 없습니다. 그사이 다시 쓰기 시작한 항목은 건너뜁니다.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if review > 0 {
                StatusTag(title: "직접 확인할 항목 \(review)개 포함. 내용을 확인했는지 다시 봐 주세요", symbol: CleanupStatus.review.symbol, tint: CleanupStatus.review.tint)
                    .font(.callout)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.symbol).foregroundStyle(.secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                                Text(location(of: item)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                // What goes with it, said again here: its row may have stayed folded inside its kind.
                                if let loss = item.evidence.dataLoss {
                                    Text(loss).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(item.bytes.diskText).font(.body.monospacedDigit())
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 280)
            HStack {
                Text(busy ? "다른 곳에서 정리하는 중이라 지금은 지울 수 없습니다" : "합계 \(total.diskText) · 실제로 늘어나는 공간은 더 작을 수 있음")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("\(items.count)개 지우기", role: .destructive) {
                    if confirm() { dismiss() }
                }
                .disabled(busy)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private func location(of item: CleanupCandidate) -> String {
        guard let first = item.targets.first else { return item.detail }
        let path = ScanSupport.display(first.path.path(percentEncoded: false), home: FileManager.default.homeDirectoryForCurrentUser)
        return item.targets.count > 1 ? "\(path) 외 \(item.targets.count - 1)곳" : path
    }
}

/// Asking the on-device model about a folder nothing could tell, and approving the rule it proposes. Approving only
/// makes the folder a choice: it is never ticked, and the run still checks it again.
/// A person's cache folder kept because a program holds it open: an app among the holders can be quit from here, and
/// the disk is scanned again after it closes, when the folder may go whole. Other programs are named, to quit by hand.
private struct HolderQuit: View {
    let item: CleanupCandidate
    @Environment(CleanupCoordinator.self) private var cleanup
    @State private var app: AppMemory?
    @State private var confirming = false
    @State private var quitting = false
    @State private var result: String?

    static func applies(to item: CleanupCandidate) -> Bool {
        item.ruleSourced && item.verdict.reason == Evidence.inUseReason && !item.holders.isEmpty
    }

    /// The first holder that is an app this one may quit, as it is now: pid, bundle and launch, which the quit checks again.
    /// Only the launch the scan saw holding it: the same pid, started when that one did, with a bundle id and an executable
    /// named as a holder was. A pid may belong to another launch, or another app, by now.
    static func quittable(_ pids: [Int32], holders: [String], starts: [Int32: Date]) -> AppMemory? {
        for pid in pids {
            guard let seen = starts[pid], let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated,
                  let bundleID = running.bundleIdentifier, let launched = running.launchDate, abs(launched.timeIntervalSince(seen)) < 2,
                  let executable = running.executableURL?.lastPathComponent,
                  holders.contains(where: { executable == $0 || ($0.count >= 15 && executable.hasPrefix($0)) }) else { continue }
            let app = AppMemory(id: pid, name: running.localizedName ?? bundleID, icon: nil, footprint: 0, bundleID: bundleID, launched: launched)
            if app.isQuittable { return app }
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 8) {
            if let app {
                Button("\(app.name) 끄고 다시 검사") { confirming = true }
                    .glassAction()
                    .disabled(quitting)
                if quitting { ProgressView().controlSize(.small) }
            } else {
                Text(item.holders.joined(separator: "·") + "을(를) 끈 뒤 다시 검사하면 통째로 고를 수 있습니다")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let result { Text(result).font(.callout).foregroundStyle(.secondary) }
        }
        .task(id: item.holderPIDs) { app = Self.quittable(item.holderPIDs, holders: item.holders, starts: item.holderStarts) }
        .confirmationDialog("\(app?.name ?? "앱")을(를) 끌까요?", isPresented: $confirming) {
            Button("끄기") { quit() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("저장하지 않은 내용이 있으면 앱이 물어봅니다. 꺼지면 디스크를 다시 검사해 이 폴더를 통째로 고를 수 있는지 봅니다.")
        }
    }

    private func quit() {
        guard let app else { return }
        quitting = true
        result = nil
        Task {
            let outcome = await AppQuitter.quit(app)
            if outcome == .quit || outcome == .gone { await cleanup.rescan() }
            result = outcome.reason
            quitting = false
        }
    }
}

private struct RuleAsk: View {
    let item: CleanupCandidate
    let input: ExploreInput
    @Environment(CleanupCoordinator.self) private var cleanup
    @State private var approving = false
    @State private var refused = false

    var body: some View {
        switch cleanup.advisor.answer(for: item.id, input: input) {
        case nil:
            Button("기기 AI에게 묻기") { cleanup.ask([item.id]) }
                .glassAction()
        case .asking?:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("기기 AI가 살펴보는 중…")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        case .proposal(let evidence)?:
            // The model's own words, in English, behind the ⓘ as on the explorer's rows.
            HStack(spacing: 6) {
                Text("기기 AI 판단: 앱이 다시 만드는 폴더").font(.callout).foregroundStyle(.secondary)
                InfoButton(text: CandidateRow.modelInfo(evidence))
            }
            // What a rule would hand to a tick, so the person judges the names themselves.
            Text("안에 든 것: \(input.inside)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(spacing: 8) {
                Button("골라서 지울 것으로 바꾸기", action: approve)
                    .glassAction()
                    .disabled(approving)
                if refused {
                    Text(cleanup.approvalRefusals[item.id] ?? "정리하는 중이거나 규칙 파일을 쓸 수 없어 바꾸지 못했습니다.").font(.callout).foregroundStyle(.secondary)
                }
            }
        case .kept(let evidence)?:
            HStack(spacing: 6) {
                Text("기기 AI 판단: 사용자 데이터나 설정").font(.callout).foregroundStyle(.secondary)
                InfoButton(text: CandidateRow.modelInfo(evidence))
            }
        case .unsure(let reason)?:
            Text(reason).font(.callout).foregroundStyle(.secondary)
        case .unavailable(let reason)?:
            HStack(spacing: 8) {
                Text(reason).font(.callout).foregroundStyle(.secondary)
                Button("다시 묻기") { cleanup.ask([item.id]) }
                    .glassAction()
            }
        }
    }

    private func approve() {
        approving = true
        Task {
            refused = !(await cleanup.approve(item.id))
            approving = false
        }
    }
}

struct CandidateRow: View {
    let item: CleanupCandidate
    @Binding var isOn: Bool
    let selectable: Bool
    /// Off inside a kind, whose own line already carries the icon.
    var showsIcon = true
    /// Off for rows shown for their size only, which nobody decides on.
    var showsReason = true

    /// The ⓘ of a row the on-device model judged: how it judged, and its own words in English, the language its rules
    /// were measured in.
    static func modelInfo(_ evidence: String) -> String {
        "기기 AI가 폴더 경로와 안팎의 파일 이름, 크기, 날짜를 보고 판단한 항목이라 미리 체크하지 않습니다.\n\n기기 AI가 본 근거(영어): \(evidence)"
    }

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            // The label stays for VoiceOver; labelsHidden only removes it visually.
            Toggle(item.name, isOn: $isOn)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .opacity(selectable ? 1 : 0)
                .disabled(!selectable)
                .accessibilityHidden(!selectable)
            if showsIcon {
                Image(systemName: item.symbol)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name).font(.body.weight(.medium))
                    if let seen = item.aiEvidence {
                        AIBadge()
                        InfoButton(text: Self.modelInfo(seen))
                    }
                }
                DetailWithPath(detail: item.detail, location: item.location, opensFolder: item.kind == .media)
                // Every ready row shares one reason, which the board's ⓘ states.
                if showsReason && item.verdict.status != .ready {
                    Text(item.reasonText).font(.callout).foregroundStyle(.secondary)
                }
                if let command = item.toolCommand { CommandChip(command: command) }
                if let input = item.askInput { RuleAsk(item: item, input: input) }
                if HolderQuit.applies(to: item) { HolderQuit(item: item) }
            }
            Spacer(minLength: 16)
            Text((item.lowerBound ? "≥ " : "") + item.bytes.diskText).font(.body.monospacedDigit())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.rowShape.fill(.quaternary.opacity(hovering && selectable ? 0.8 : 0)))
        .contentShape(Rectangle())
        .help(item.reasonText)
        .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .onTapGesture { if selectable { isOn.toggle() } }
    }
}
