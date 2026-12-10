import AppKit
import Observation

/// Owns the disk clean-up candidates the window and the menu bar show. One scan at a time; every finished scan moves
/// `generation` on, and a selection made against an older generation is refused at deletion time.
/// - Note: AI tool caches stay with `AIStorage`, which the AI screens already use; this covers everything else.
@MainActor
@Observable
final class CleanupCoordinator {
    enum Area: String, CaseIterable, Sendable {
        case xcode, appCaches, devices, general, runtimes, projects, leftovers, jobs

        /// What `scan()` reads: the loop, the menu and the dashboard.
        static let regular: [Area] = [.xcode, .appCaches, .devices, .general]
        /// What only the expanded scan reads (the dashboard's `scanEverything()` and `--scan-report`): slow, or outside
        /// the usual places.
        static let expanded: [Area] = [.runtimes, .projects, .leftovers, .jobs]

        var title: String {
            switch self {
            case .xcode: "Xcode 캐시"
            case .appCaches: "앱 캐시·로그"
            case .devices: "기기 지원·시뮬레이터"
            case .general: "개발 도구·기타 캐시"
            case .runtimes: "시뮬레이터 런타임"
            case .projects: "프로젝트 안 빌드 캐시"
            case .leftovers: "작업 폴더의 앱 사본·화면 기록"
            case .jobs: "끝난 AI 작업 임시 파일"
            }
        }

        /// Whether the area means anything on a Mac used this way: Xcode's caches, device files, simulators and their
        /// runtimes only where Apple development tools are, and every area while that is not known yet. Only what is
        /// shown follows it; every area is still scanned.
        func applies(to environment: WorkEnvironment?) -> Bool {
            switch self {
            case .xcode, .devices, .runtimes: environment?.has(.apple) ?? true
            case .appCaches, .general, .projects, .leftovers, .jobs: true
            }
        }
    }

    /// What a scan reads; tests replace it to hold a scan open or to count what it calls.
    struct Scanning: Sendable {
        var area: @Sendable (Area, ScanContext) -> [CleanupCandidate] = { CleanupCoordinator.scan($0, $1) }
        var context: @MainActor @Sendable (CleanupAges) async -> ScanContext = { await CleanupCoordinator.liveContext(ages: $0) }
        /// The expanded scan's walk of the home.
        var discover: @Sendable (ScanContext) -> ProjectDiscovery.Result = { ProjectDiscovery.walk(home: $0.home) }
        /// The usual build-cache rows of the workspaces holding these caches, their package checkouts proven again.
        /// - Important: The only place that turns re-proving on; the loop and the menu never reach it.
        var reprove: @Sendable (ScanContext, Set<String>) -> [CleanupCandidate] = { XcodeCacheScanner.scan($0, only: $1, reprove: true) }
        /// How long the expanded scan may take to judge, from its start; the folders left then are counted, not judged.
        /// Measured 2026-11-23: about 196 s for the whole scan on a full home, inside the 600 s a result lives.
        var judgeBudget: Duration = .seconds(240)
    }

    /// What the expanded scan proved of a usual build-cache row: its alarm cleared by re-proving its package checkouts.
    /// Applied to the usual row only while it still has these targets, this last use and this protection, so a later
    /// usual scan that finds it open, recently used or protected otherwise wins.
    struct ReproofLift: Equatable, Sendable {
        let targets: [CleanupTarget]
        let lastUsed: Date?
        let reason: String
    }

    private(set) var candidates: [Area: [CleanupCandidate]] = [:]
    private(set) var scanning: Set<Area> = []
    private(set) var scannedAt: Date?
    /// The ages the latest finished scan judged by.
    private(set) var scannedAges: CleanupAges?
    private(set) var generation = 0
    /// What this Mac is used for, as the latest usual scan found it; nil before one.
    private(set) var environment: WorkEnvironment?
    /// When the latest expanded scan started; nil before one, or when Settings changed while it read.
    private(set) var projectsScannedAt: Date?
    /// The ages the latest finished expanded scan judged by.
    private(set) var projectsScannedAges: CleanupAges?
    /// What the latest expanded scan's walk skipped and whether it finished.
    private(set) var discovery: ProjectDiscovery.Result?
    /// Folders the general scan's patterns look into that macOS refused to list, from the last usual scan.
    private(set) var readFailures: [String] = []
    /// Why a row's last approval was refused, by row id, when a reason the person can act on is known (a git work tree).
    private(set) var approvalRefusals: [String: String] = [:]
    /// Usual rows the expanded scan proved again, by id; dropped once that scan is older than the result lifetime.
    private(set) var lifts: [String: ReproofLift] = [:]
    /// Where the disk's space went, from the last time a person asked (`measureSpace`); nil before.
    private(set) var spaceMap: SpaceMap?
    private(set) var measuringSpace = false
    /// When a clean-up last deleted rows, so the map can say it was measured before that.
    private(set) var lastCleanup: Date?
    /// No map, or one older than an hour: the disk screen measures again after its scans.
    var isSpaceStale: Bool { scansDisk && (spaceMap.map { now().timeIntervalSince($0.measuredAt) > 3_600 } ?? true) }
    /// The measurement in progress, which the expanded scan waits for and which waits for it: two walks of the home at
    /// once slowed each other until the scan's budget ran out (2026-12-09).
    @ObservationIgnored private var spaceTask: Task<Void, Never>?
    /// The expanded scan's leftover rows before other rows that overlap them are taken out (`unclash`).
    @ObservationIgnored private var leftoverRows: [CleanupCandidate] = []
    /// The programs a scan this session saw holding a person's rule folder open, by row id. Once all of them have quit,
    /// the folder may go whole though it changed recently (`GeneralCacheScanner`); kept until the app quits.
    private(set) var heldBy: [String: [String]] = [:]
    /// The ages picked in Settings; nil keeps the defaults.
    let settings: CleanupSettings?
    @ObservationIgnored private let sources: Scanning
    /// Snapshots and tests fill the candidates themselves and must never scan the real disk.
    private let scansDisk: Bool
    /// The scan in progress, which later callers wait for.
    @ObservationIgnored private var current: Task<Void, Never>?
    /// The expanded scan in progress, likewise.
    @ObservationIgnored private var projectsTask: Task<Void, Never>?
    /// Re-proven rows that landed while the usual Xcode rows were still being read; lifted against those once, when
    /// they land.
    @ObservationIgnored private var pendingReproofs: [CleanupCandidate]?
    /// Looks at the rows the rules could not tell, after each scan.
    let explorer: CacheExplorer
    /// The disk summary: `--scan-report` asks it once; the screens, the loop and the menu bar never.
    let narrator: DiskNarrator
    /// Looks at a folder nothing could tell when a person asks (`ask`), and proposes a rule.
    let advisor: RuleAdvisor
    /// Where the person's rules live; nil for fixtures, which never write one.
    @ObservationIgnored private let ruleStore: UserRuleStore?
    /// Moves on each approval or revocation, so a screen listing the rules reads them again.
    private(set) var rulesChanged = 0
    /// Whether a clean-up is deleting now. A scan waits for it to finish, so no new hold or verdict lands on rows a run
    /// was handed; together with the runner waiting for a scan in progress, scans and runs never overlap.
    @ObservationIgnored var isDeleting: @MainActor () -> Bool = { false }
    /// The clock the freshness checks read; tests move it.
    @ObservationIgnored var now: () -> Date = { .now }

    init(settings: CleanupSettings? = nil, scanning: Scanning = Scanning(), narrator: DiskNarrator = DiskNarrator(),
         advisor: RuleAdvisor = RuleAdvisor(), rules: UserRuleStore? = UserRuleStore(home: FileManager.default.homeDirectoryForCurrentUser)) {
        scansDisk = true
        explorer = CacheExplorer()
        self.narrator = narrator
        self.advisor = advisor
        ruleStore = rules
        self.settings = settings
        sources = scanning
        // A folder that became, or turned out to hold, a git work tree after the scan is not sent to the model.
        if let home = rules?.home {
            advisor.refuse = { input in
                switch GitBoundary.state(of: input.url, home: home) {
                case .clear: nil
                case .workTree: .unsure(reason: GitBoundary.workTreeReason)
                // Could not tell this time (a slow walk, a folder it could not read): asking again may work.
                case .unknown: .unavailable(reason: GitBoundary.unknownReason)
                }
            }
        }
    }

    init(fixture: [Area: [CleanupCandidate]], explorer: CacheExplorer = CacheExplorer(), narrator: DiskNarrator = DiskNarrator(),
         advisor: RuleAdvisor = RuleAdvisor(), spaceMap: SpaceMap? = nil) {
        candidates = fixture
        self.spaceMap = spaceMap
        scannedAt = .now
        scansDisk = false
        self.explorer = explorer
        self.narrator = narrator
        self.advisor = advisor
        ruleStore = nil
        settings = nil
        sources = Scanning()
    }

    var ages: CleanupAges { settings?.ages ?? CleanupAges() }
    var all: [CleanupCandidate] { Area.allCases.flatMap(rows(in:)) }

    /// An area's rows as screens and runs see them: a usual build-cache row the expanded scan proved again, while that
    /// scan is fresh and the row is unchanged, is a choice only (`manualOnly`, `reproved`) instead of protected.
    func rows(in area: Area) -> [CleanupCandidate] {
        let rows = candidates[area] ?? []
        guard area == .xcode, !lifts.isEmpty, !isProjectsStale else { return rows }
        return rows.map { row in
            guard let lift = lifts[row.id], lift.targets == row.targets, lift.lastUsed == row.lastUsed,
                  row.evidence.protectedReason == lift.reason else { return row }
            var evidence = row.evidence
            evidence.protectedReason = nil
            var lifted = row.with(evidence: evidence, aiEvidence: row.aiEvidence)
            lifted.manualOnly = true
            lifted.reproved = true
            lifted.trusted = false
            return lifted
        }
    }
    /// No scan yet, the last one is older than the result lifetime, or it judged by ages Settings no longer hold.
    var isStale: Bool {
        scansDisk && (scannedAt.map { now().timeIntervalSince($0) > CleanupCandidate.resultLifetime } ?? true || scannedAges != ages)
    }
    /// The same for the expanded scan.
    var isProjectsStale: Bool {
        scansDisk && (projectsScannedAt.map { now().timeIntervalSince($0) > CleanupCandidate.resultLifetime } ?? true
            || projectsScannedAges != ages)
    }

    /// Scans every area. A call while a scan runs waits for that scan rather than returning at once, so the caller
    /// never reads half-filled results.
    func scan() async {
        while isDeleting() {
            // A cancelled sleep throws at once; ignoring it would spin the main actor. The caller no longer wants the scan.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        guard scansDisk else { return }
        await (current ?? startScan()).value
    }

    /// The dashboard's scan: the usual and the expanded one together, unless both results are still fresh. A call while
    /// an expanded scan runs joins it and then looks again, so ages Settings changed meanwhile still get a scan by them.
    /// - Parameter force: scans even when both results are fresh, as the dashboard's "다시 검사" does.
    func scanEverything(force: Bool = false) async {
        guard scansDisk else { return }
        if let projectsTask {
            await projectsTask.value
            // A usual scan still running reads as stale until it lands; looking before then would walk again.
            await current?.value
            if Task.isCancelled || (!isStale && !isProjectsStale) { return }
        } else if !force, let current, !isProjectsStale {
            // The walk is fresh and only the usual scan runs: its result decides, or starting now would walk again.
            await current.value
            if Task.isCancelled || !isStale { return }
        } else if !(force || isStale || isProjectsStale) {
            return
        }
        while isDeleting() {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        // Both registered in this one turn of the main actor: a run starting now waits for both, never for one alone.
        let usual = current ?? startScan()
        let expanded = projectsTask ?? startProjects()
        await usual.value
        await expanded.value
    }

    /// Starts the usual scan. Synchronous, so a caller can register it with the expanded one before anything else runs.
    private func startScan() -> Task<Void, Never> {
        let task = Task { [self] in
            await scanAll()
            current = nil
        }
        current = task
        return task
    }

    /// Starts the expanded scan, likewise.
    private func startProjects() -> Task<Void, Never> {
        // Taken now: each of the two waits only for the other one already running when it started, never in a circle.
        let measuring = spaceTask
        let task = Task { [self] in
            // Shown before the open-files snapshot the context takes, which takes seconds.
            scanning.formUnion(Area.expanded)
            await measuring?.value
            await scanExpanded(context: await sources.context(ages))
            projectsTask = nil
        }
        projectsTask = task
        return task
    }

    /// Measures where the space went, after any expanded scan in progress; a second request joins the one running. The
    /// dashboard's button and `--scan-report` only.
    func measureSpace(budget: Duration = .seconds(180)) async {
        guard scansDisk else { return }
        if let spaceTask { await spaceTask.value; return }
        let scanning = projectsTask
        let task = Task { [self] in
            measuringSpace = true
            await scanning?.value
            let home = FileManager.default.homeDirectoryForCurrentUser
            let deadline = ContinuousClock.now.advanced(by: budget)
            spaceMap = await Task.detached(priority: .utility) { SpaceMap.measure(home: home, until: deadline) }.value
            measuringSpace = false
            spaceTask = nil
        }
        spaceTask = task
        await task.value
    }

    /// The expanded scan, for the dashboard's `scanEverything()` and `--scan-report` only — never the loop or the menu.
    /// Its rows stay until the next expanded scan; each carries its own scan time, which the executor ages like any row.
    func scanProjects() async {
        while isDeleting() {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        guard scansDisk else { return }
        await (projectsTask ?? startProjects()).value
    }

    private func scanAll() async {
        explorer.cancel()
        scanning.formUnion(Area.regular)
        var context = await sources.context(ages)
        context.heldBefore = heldBy
        environment = context.environment
        await scanAreas(Area.regular, context: context)
        heldBy = Self.held(candidates[.general] ?? [], before: heldBy)
        unclash()
        if scansDisk {
            let home = context.home
            readFailures = await Task.detached(priority: .utility) { GeneralCacheScanner.denied(home: home) }.value
        }
        generation += 1
        // Settings changed while it read: its rows were judged by other ages, so the result stays stale and the
        // executor refuses its rows. A later scan, not this one, makes it current.
        guard context.ages == ages else {
            scannedAt = nil
            scannedAges = nil
            return
        }
        // The start, as on each row: the panel's "too old" and the executor's must agree.
        scannedAt = context.now
        scannedAges = context.ages
        startExploring()
    }

    /// Fills `areas` with what they hold now, each row stamped with the scan's start and ages.
    private func scanAreas(_ areas: [Area], context: ScanContext) async {
        let scan = sources.area
        await withTaskGroup(of: (Area, [CleanupCandidate]).self) { group in
            for area in areas {
                group.addTask(priority: .utility) { (area, scan(area, context)) }
            }
            for await (area, found) in group {
                candidates[area] = Self.stamped(found, context)
                scanning.remove(area)
                if area == .xcode, let pending = pendingReproofs {
                    lifts = Self.lifts(pending, usual: candidates[.xcode] ?? [])
                    pendingReproofs = nil
                }
            }
        }
    }

    /// Runtimes; then the walk, the build caches it found judged with the usual ones' borrowers, and the usual ones whose
    /// package checkouts only a re-proof can clear. Off the main actor in task-group children, as `scanAreas`.
    private func scanExpanded(context: ScanContext) async {
        enum Part: Sendable {
            case runtimes([CleanupCandidate])
            case jobs([CleanupCandidate])
            case projects([CleanupCandidate], ProjectDiscovery.Result, reproved: [CleanupCandidate], leftovers: [CleanupCandidate])
        }
        let sources = sources
        let deadline = ContinuousClock.now.advanced(by: sources.judgeBudget)
        var bounded = context
        bounded.deadline = deadline
        let context = bounded
        await withTaskGroup(of: Part.self) { group in
            group.addTask(priority: .utility) { .runtimes(sources.area(.runtimes, context)) }
            group.addTask(priority: .utility) { .jobs(sources.area(.jobs, context)) }
            group.addTask(priority: .utility) {
                let discovery = sources.discover(context)
                let standard = XcodeCacheScanner.standardCaches(context.home)
                let lending = XcodeCacheScanner.lendingMap(caches: standard + discovery.derivedData, memory: context.borrowerMemory)
                let judged = ProjectOutputScanner.rows(discovery.derivedData, context: context, lending: lending, reprove: true)
                    + ProjectOutputScanner.artifactRows(discovery.artifacts, context: context)
                    + ProjectOutputScanner.nodeModulesRows(discovery.nodeModules, context: context)
                // Reached after the deadline: unknown, like what the walk did not reach, so counted rather than listed.
                let rows = judged.filter { $0.evidence.protectedReason != ProjectOutputScanner.outOfTime }
                var found = discovery
                if rows.count < judged.count {
                    found.partial = true
                    found.skipped.append("시간이 다 돼 확인하지 못한 폴더 \(judged.count - rows.count)곳")
                }
                // Both sides resolved: listed folders end in "/", resolved ones do not.
                let key = { (url: URL) in PathKey.fold(PathGuard.realPath(url) ?? url.path(percentEncoded: false)) }
                let usual = Set(standard.map(key))
                let broken = lending.broken.filter { usual.contains(key(URL(fileURLWithPath: $0))) }
                let late = ContinuousClock.now >= deadline
                let reproved = broken.isEmpty || late ? [] : sources.reprove(context, broken)
                // Simulator builds and folders of captures, after the build outputs and in what is left of the same budget.
                let left = LeftoverScanner.rows(apps: discovery.appCopies, media: discovery.mediaFolders, context: context)
                found.leftoverRecent = left.recent
                found.leftoverLate = left.late
                if left.late > 0 {
                    found.partial = true
                    found.skipped.append("시간이 다 돼 확인하지 못한 앱 사본·화면 기록 \(left.late)곳")
                }
                // Inside or around a build output of this scan: that row speaks for it.
                let outputs = rows.flatMap { $0.targets.map { ProjectDiscovery.key($0.path) } }
                let leftovers = left.rows.filter { !Self.clashes($0, outputs) }
                return .projects(rows, found, reproved: reproved, leftovers: leftovers)
            }
            for await part in group {
                switch part {
                case .runtimes(let rows):
                    candidates[.runtimes] = Self.stamped(rows, context)
                    scanning.remove(.runtimes)
                case .jobs(let rows):
                    candidates[.jobs] = Self.stamped(rows, context)
                    scanning.remove(.jobs)
                case .projects(let rows, let found, let reproved, let leftovers):
                    candidates[.projects] = Self.stamped(rows, context)
                    leftoverRows = Self.stamped(leftovers, context)
                    unclash()
                    scanning.remove(.leftovers)
                    discovery = found
                    // The dashboard reads both at once: the usual Xcode rows may not be in yet.
                    if scanning.contains(.xcode) {
                        // The lifts of the scan before must not stand under this scan's time meanwhile.
                        pendingReproofs = reproved
                        lifts = [:]
                    } else {
                        lifts = Self.lifts(reproved, usual: candidates[.xcode] ?? [])
                    }
                    scanning.remove(.projects)
                }
            }
        }
        // Settings changed while it read: as for the usual scan, its rows stay stale and its lifts are not applied.
        guard context.ages == ages else {
            projectsScannedAt = nil
            projectsScannedAges = nil
            lifts = [:]
            return
        }
        projectsScannedAt = context.now
        projectsScannedAges = context.ages
    }

    /// The leftover rows without those inside or around a target of the latest usual rows (a person's rule folder can hold
    /// a simulator build): two rows over the same files would count them twice, and a run refuses both.
    private func unclash() {
        let others = (candidates[.general] ?? []).flatMap { row in row.targets.map { ProjectDiscovery.key($0.path) } + [row.place].compactMap { $0.map(ProjectDiscovery.key) } }
        candidates[.leftovers] = leftoverRows.filter { !Self.clashes($0, others) }
    }

    /// Whether a row's targets sit inside, around or on any of `paths` (folded keys).
    nonisolated static func clashes(_ row: CleanupCandidate, _ paths: [String]) -> Bool {
        let sorted = paths.sorted(), listed = Set(paths)
        return row.targets.contains { target in
            let path = ProjectDiscovery.key(target.path)
            if listed.contains(path) { return true }
            // Around: the first listed path not before `path/` is below it when it starts with that.
            let below = path + "/"
            var low = 0, high = sorted.count
            while low < high {
                let mid = (low + high) / 2
                if sorted[mid] < below { low = mid + 1 } else { high = mid }
            }
            if low < sorted.count, sorted[low].hasPrefix(below) { return true }
            // Inside: one of its folders is listed.
            var folder = (path as NSString).deletingLastPathComponent
            while folder.count > 1 {
                if listed.contains(folder) { return true }
                folder = (folder as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    /// `before` with the programs each rule row is held by now added, each name once.
    nonisolated static func held(_ rows: [CleanupCandidate], before: [String: [String]]) -> [String: [String]] {
        var held = before
        for row in rows where row.ruleSourced && !row.holders.isEmpty {
            held[row.id] = Array(Set(held[row.id, default: []] + row.holders)).sorted()
        }
        return held
    }

    /// A re-proven row that a person may pick where the usual row with the same targets and last use is protected.
    nonisolated static func lifts(_ reproved: [CleanupCandidate], usual: [CleanupCandidate]) -> [String: ReproofLift] {
        var lifts: [String: ReproofLift] = [:]
        for row in reproved where row.isSelectable {
            guard let before = usual.first(where: { $0.id == row.id }), !before.isSelectable, before.targets == row.targets,
                  before.lastUsed == row.lastUsed, let reason = before.evidence.protectedReason else { continue }
            lifts[row.id] = ReproofLift(targets: before.targets, lastUsed: before.lastUsed, reason: reason)
        }
        return lifts
    }

    nonisolated static func stamped(_ rows: [CleanupCandidate], _ context: ScanContext) -> [CleanupCandidate] {
        rows.map { row in
            var row = row
            row.scannedAt = context.now
            row.ages = context.ages
            return row
        }.sorted(by: oldestFirst)
    }

    /// Hands the rows the rules could not tell to the on-device model, in this scan's generation.
    func startExploring() {
        // Rows held for a veto first: they are waiting to be ticked.
        let pending = all.compactMap { row in row.exploreInput.map { (id: row.id, input: $0) } }
            .sorted { $0.input.role == .veto && $1.input.role == .offer }
        let scanGeneration = generation
        explorer.explore(pending) { [weak self] id, finding in
            guard let self, self.generation == scanGeneration else { return }
            self.apply(finding, to: id)
        }
        // No model on this Mac: nothing will object, so the person's rules decide alone.
        if case .unavailable = explorer.phase { releaseHolds() }
    }

    /// Waits, at most five minutes, until the on-device model has looked at this scan's rows, so app caches held for its
    /// veto are decided before the loop cleans; a row still held then stays out. Well inside the 10-minute result life.
    func explored() async {
        let deadline = Date.now.addingTimeInterval(300)
        while case .exploring = explorer.phase, Date.now < deadline {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
    }

    /// The rows the advisor may still be asked about: nothing could tell them, and they have no answer for the names
    /// their folders show now, or the model could not run when they were asked.
    var askable: [CleanupCandidate] {
        all.filter { row in row.askInput.map { advisor.mayAsk(row.id, input: $0) } ?? false }
    }

    /// Asks the advisor about the rows nothing could tell outside the cache areas: those in `ids`, or the largest when
    /// nil, at most a batch.
    func ask(_ ids: Set<String>? = nil) {
        let rows = all.filter { $0.askInput != nil && ids?.contains($0.id) != false }.sorted { $0.bytes > $1.bytes }
        advisor.ask(rows.compactMap { row in row.askInput.map { (id: row.id, input: $0) } })
    }

    /// Makes the folder of a row a choice, when the advisor proposed it with the names the folder shows now, then scans
    /// again. Refused while a clean-up deletes, and when the rules file cannot be written.
    func approve(_ id: String) async -> Bool {
        approvalRefusals[id] = nil
        guard !isDeleting(), let ruleStore, let input = all.first(where: { $0.id == id })?.askInput,
              case .proposal? = advisor.answer(for: id, input: input) else { return false }
        // Asked again now: a repository may have been cloned into the folder, or around it, since the model looked.
        let home = ruleStore.home
        if let refusal = await Task.detached(operation: { GitBoundary.refusal(input.url, home: home) }).value {
            approvalRefusals[id] = refusal
            return false
        }
        // A scan may have finished while git was asked: the proposal must still stand for the names shown now.
        guard !isDeleting(), let current = all.first(where: { $0.id == id })?.askInput, current == input,
              case .proposal? = advisor.answer(for: id, input: current), ruleStore.approve(input.relative) else { return false }
        rulesChanged += 1
        await rescan()
        return true
    }

    /// Takes a rule away, then scans again. Refused while a clean-up deletes.
    func revoke(_ folder: String) async -> Bool {
        guard !isDeleting(), let ruleStore, ruleStore.revoke(folder) else { return false }
        rulesChanged += 1
        await rescan()
        return true
    }

    /// The person's rules as the file holds them now.
    func rules() -> UserRuleStore.State { ruleStore?.load() ?? .none }

    /// A scan that starts after any in progress, which read the disk before: after the rules changed, or an app holding a
    /// folder was quit. It is waited for, not joined.
    func rescan() async {
        if let current { await current.value }
        await scan()
    }

    /// Waits for a scan in progress, so a run starts on settled verdicts.
    func settled() async {
        if let current { await current.value }
        if let projectsTask { await projectsTask.value }
    }

    /// Puts what the on-device model saw on its row, in whichever area it is.
    func apply(_ finding: CacheExplorer.Finding, to id: String) {
        for area in Area.allCases {
            guard let index = candidates[area]?.firstIndex(where: { $0.id == id }), let row = candidates[area]?[index] else { continue }
            candidates[area]?[index] = Self.applying(finding, to: row)
            return
        }
    }

    /// An offer only makes a row the rules could not tell a choice; a veto only protects an app cache the 3-day rule
    /// ticked. Either way the row's own checks (in use, changed recently, could not be read) still apply, and the model
    /// never ticks anything.
    nonisolated static func applying(_ finding: CacheExplorer.Finding, to row: CleanupCandidate) -> CleanupCandidate {
        var evidence = row.evidence
        switch row.exploreInput?.role ?? .offer {
        case .offer:
            if finding.offered {
                evidence.protectedReason = nil
                evidence.downloadCost = true
                evidence.costReason = "기기 AI가 다시 만들어지는 캐시로 봤습니다. 내용을 확인하고 고르세요."
            } else {
                evidence.protectedReason = finding.decision == "userData"
                    ? "기기 AI가 사용자 데이터로 봤습니다." : CacheRules.modelUnsureReason
            }
        case .veto:
            evidence.awaitingModel = false
            guard finding.vetoes else { return row.with(evidence: evidence, aiEvidence: row.aiEvidence) }
            evidence.protectedReason = "기기 AI가 사용자 데이터나 설정으로 봤습니다."
        }
        return row.with(evidence: evidence, aiEvidence: finding.evidence.isEmpty ? nil : finding.evidence)
    }

    /// Lets go of every row held for the model's veto, as when the model cannot run here.
    private func releaseHolds() {
        for area in Area.allCases {
            candidates[area] = candidates[area]?.map { row in
                guard row.evidence.awaitingModel else { return row }
                var evidence = row.evidence
                evidence.awaitingModel = false
                return row.with(evidence: evidence, aiEvidence: row.aiEvidence)
            }
        }
    }

    /// Drops rows a clean-up deleted, so lists are right without a full rescan.
    func forget(_ ids: Set<String>) {
        if !ids.isEmpty { lastCleanup = now() }
        for area in Area.allCases { candidates[area]?.removeAll { ids.contains($0.id) } }
        // The leftover rows are listed again from here after each usual scan (`unclash`).
        leftoverRows.removeAll { ids.contains($0.id) }
        for id in ids { lifts.removeValue(forKey: id) }
    }

    nonisolated static func scan(_ area: Area, _ context: ScanContext) -> [CleanupCandidate] {
        switch area {
        case .xcode: XcodeCacheScanner.scan(context)
        case .appCaches: AppCacheScanner.scan(context)
        case .devices: DeveloperDeviceScanner.scan(context)
        case .general: GeneralCacheScanner.scan(context)
        case .runtimes: RuntimeScanner.scan(context)
        // Made by `scanProjects()` from its walk, which also feeds the borrower map; never scanned on its own.
        case .projects, .leftovers: []
        case .jobs: JobScratchScanner.scan(context)
        }
    }

    /// Oldest use first, unknown last; size never decides the order.
    nonisolated static func oldestFirst(_ a: CleanupCandidate, _ b: CleanupCandidate) -> Bool {
        switch (a.lastUsed, b.lastUsed) {
        case let (x?, y?): x < y
        case (_?, nil): true
        default: false
        }
    }

    static func liveContext(ages: CleanupAges) async -> ScanContext {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.appending(path: "Library/Caches").path(percentEncoded: false))) ?? []
        let installed = Set(names.filter { $0.contains(".") && NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
        let openFiles = await Task.detached(priority: .utility) { OpenFiles.capture() }.value
        let snapshot = ProcessSnapshot.capture()
        let starts = Dictionary(uniqueKeysWithValues: (snapshot?.entries ?? [:]).compactMap { pid, entry in entry.start.map { (pid, $0) } })
        return ScanContext(home: home, now: .now, openFiles: openFiles, runningBundleIDs: running, installedBundleIDs: installed, ages: ages,
                           borrowerMemory: .live(), environment: WorkEnvironment.detect(home: home), userRules: UserRuleStore(home: home).load().paths,
                           runningNames: snapshot?.names(), processStarts: starts)
    }
}
