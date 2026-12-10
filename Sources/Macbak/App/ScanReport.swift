import Foundation

/// `--scan-report`: scans the real disk with the disk screen's two scans, the usual one and then the expanded one (the
/// screen runs them at once), and prints every candidate with its verdict, then
/// exits. Read-only — it never deletes — so a scanner change can be checked against the actual Mac before any clean-up.
@MainActor
enum ScanReport {
    static func run() {
        // The ages picked in Settings, read only.
        let settings = CleanupSettings()
        let coordinator = CleanupCoordinator(settings: settings)
        // AI tool caches too, the way the app scans them: AI processes first, so unused caches can be told.
        let ai = AIMonitor(isWindowShown: { true })
        let storage = AIStorage(settings: settings)
        let started = Date.now
        var finished = false
        var expandedSeconds: Double?
        var early: [(id: String, refusal: String?)] = []
        var spaceSeconds: Double?
        Task {
            await coordinator.scan()
            let expandedStarted = Date.now
            await coordinator.scanProjects()
            expandedSeconds = Date.now.timeIntervalSince(expandedStarted)
            // The leftover rows right away, before the waits below age them past the result lifetime.
            early = await manualPreflight(coordinator.rows(in: .leftovers), executor: CleanupExecutor())
            // The space map after the expanded scan, never beside it, as the dashboard's button does.
            let spaceStarted = Date.now
            await coordinator.measureSpace()
            spaceSeconds = Date.now.timeIntervalSince(spaceStarted)
            await ai.wake()
            await storage.scan(using: ai)
            finished = true
        }
        while !finished, Date.now.timeIntervalSince(started) < 900 { RunLoop.main.run(until: .now.addingTimeInterval(0.5)) }
        print(String(format: "scan: %.1fs%@", Date.now.timeIntervalSince(started), finished ? "" : " (timed out)"))
        print("environment: " + (DiskScreen.environmentText(coordinator.environment) ?? "(찾은 작업 없음)"))

        // The on-device model looks after the scan; wait for it so its findings are part of the report.
        let exploreStarted = Date.now
        while case .exploring = coordinator.explorer.phase, Date.now.timeIntervalSince(exploreStarted) < 600 {
            RunLoop.main.run(until: .now.addingTimeInterval(0.5))
        }
        print(String(format: "explorer: %@ in %.1fs", String(describing: coordinator.explorer.phase), Date.now.timeIntervalSince(exploreStarted)))
        for row in coordinator.all where row.exploreInput != nil {
            let role = row.exploreInput?.role == .veto ? "veto" : "offer"
            print("  AI \(role)\t\(row.verdict.status.title)\t\(row.bytes.diskText)\t\(row.name)\t\(row.verdict.reason)\t\(row.aiEvidence ?? "")")
        }

        // The menu bar's immediate clean-up, from the disk areas and the AI tool caches together.
        let rows = CleanupCandidate.merged(coordinator, storage)

        // The disk summary and the five largest folders nothing could tell, as the dashboard would show them after a
        // click; nothing is approved, so no rule is saved.
        let brief = SystemReader.disk().map {
            DiskNarrator.brief(rows: rows, disk: $0, environment: coordinator.environment, discovery: coordinator.discovery)
        }
        var told = false
        Task {
            if let brief { await coordinator.narrator.narrate(brief) }
            told = true
        }
        while !told { RunLoop.main.run(until: .now.addingTimeInterval(0.2)) }
        let asked = Array(rows.filter { $0.askInput != nil }.sorted { $0.bytes > $1.bytes }.prefix(5))
        coordinator.ask(Set(asked.map(\.id)))
        let askStarted = Date.now
        while coordinator.advisor.progress != nil, Date.now.timeIntervalSince(askStarted) < 600 { RunLoop.main.run(until: .now.addingTimeInterval(0.5)) }
        print("")
        for line in generalLines(rows: rows, rules: coordinator.rules(), narration: brief.map(coordinator.narrator.narration(for:)),
                                 asked: asked.map { row in (row.name, row.askInput.flatMap { coordinator.advisor.answer(for: row.id, input: $0) }) }) {
            print(line)
        }
        let shallow = rows.filter(\.isShallow)
        print("\nAI storage rows: \(storage.report?.candidates.count ?? -1)")
        print("shallow: \(shallow.count) · \(shallow.reduce(0) { $0 + $1.bytes }.diskText)")
        for row in shallow { print("  \(row.bytes.diskText)\t\(row.id)") }
        let untrusted = rows.filter { $0.isPreselected && !$0.trusted }
        print("ticked in the dashboard only: \(untrusted.count) · \(untrusted.reduce(0) { $0 + $1.bytes }.diskText)")

        // The memory screen's reading, twice, ten seconds apart as the screen refreshes; counts only.
        let processes = processes(SystemMonitor.ProcessSources(), apps: OrphanProcesses.runningApps(),
                                  idleAge: settings.ages.seconds(.aiSessionIdle)) { RunLoop.main.run(until: .now.addingTimeInterval(10)) }
        print("")
        for line in lines(Summary(runtimes: coordinator.rows(in: .runtimes), projects: coordinator.rows(in: .projects), jobs: coordinator.rows(in: .jobs),
                                  discovery: coordinator.discovery, standardCaches: XcodeCacheScanner.standardCaches(FileManager.default.homeDirectoryForCurrentUser).count,
                                  memory: BorrowerMemory.live().load(), lifts: coordinator.lifts.count, processes: processes,
                                  readFailures: coordinator.readFailures.count, ruleRows: rows.filter(\.ruleSourced).count,
                                  expandedSeconds: expandedSeconds, leftovers: coordinator.rows(in: .leftovers))) {
            print(line)
        }
        print("")
        for line in spaceLines(coordinator.spaceMap, seconds: spaceSeconds, used: SystemReader.disk()?.used, rows: rows,
                               swap: SystemReader.memory()?.swapUsed) {
            print(line)
        }
        print(processNameLine())
        for area in CleanupCoordinator.Area.allCases {
            let found = coordinator.rows(in: area)
            print("\n== \(area.title): \(found.count)")
            for status in CleanupStatus.allCases {
                let rows = found.filter { $0.verdict.status == status }
                guard !rows.isEmpty else { continue }
                print("  [\(status.title)] \(rows.count)개 · \(rows.reduce(0) { $0 + $1.bytes }.diskText)")
                for row in rows { print(rowLine(row)) }
            }
        }
        let forbidden = CleanupRoots.forbidden(home: FileManager.default.homeDirectoryForCurrentUser).map { PathKey.fold($0.path(percentEncoded: false)) }
        let leaks = rows.flatMap(\.targets).filter { target in
            let path = PathKey.fold(target.path.path(percentEncoded: false))
            return forbidden.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        // Must be 0 among rows a person can tick. A protected row may still list them (the shared uv cache does); it can
        // never be ticked, and the path guard refuses them again at deletion.
        let selectableLeaks = rows.filter(\.isSelectable).flatMap(\.targets).filter { leaks.contains($0) }
        print("\nforbidden paths among targets of selectable rows: \(selectableLeaks.count)")
        for row in rows where !row.isSelectable && row.targets.contains(where: { leaks.contains($0) }) {
            print("  (protected, never selectable) \(row.id): \(row.targets.filter { leaks.contains($0) }.count)")
        }
        // A row a person can tick whose deletion root the executor would refuse is a broken link between screen and
        // clean-up. Computed the way the executor computes its allowed roots.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let allowed = Set((CleanupRoots.all(home: home) + CleanupRoots.ruleRoots(home: home)).compactMap(PathGuard.realPath))
        // Simulators and runtimes are deleted with `simctl`, which the path guard never sees.
        let unreachable = rows.filter(\.isSelectable).filter { row in
            row.targets.contains { target in
                switch target.action {
                case .deleteSimulator, .deleteRuntime: return false
                case .removeItem, .removeFiles: break
                }
                // A granted folder has no root: the executor checks exactly it, below the home; for a folder of captures,
                // each listed file inside it, and it refuses only when none passes.
                if let grant = target.grant {
                    if case .removeFiles(let files) = target.action {
                        return !files.contains { file in
                            PathGuard.checkInside(URL(fileURLWithPath: file.path), grant: grant.path, identity: file.identity, home: home,
                                                  forbidden: CleanupRoots.forbidden(home: home), mounts: PathGuard.mountPoints()) == nil
                        }
                    }
                    return PathGuard.checkExact(target.path, grant: grant.path, identity: target.identity, home: home,
                                                forbidden: CleanupRoots.forbidden(home: home), mounts: PathGuard.mountPoints()) != nil
                }
                return PathGuard.realPath(target.root).map { !allowed.contains($0) } ?? true
            }
        }
        print("selectable rows whose root the executor would refuse: \(unreachable.count)")
        for row in unreachable { print("  \(row.id)\t\(row.targets.first.map { $0.root.path(percentEncoded: false) } ?? "")") }

        // The executor's own checks on the shallow set, deleting nothing: a row the menu offers that a run would skip
        // is a promise the menu cannot keep (on 2026-11-04 the menu offered 101 GB and a run skipped 80 GB of it).
        let executor = CleanupExecutor()
        var verdicts: [(id: String, refusal: String?)]?
        Task { verdicts = await executor.preflight(shallow, shallow: true) }
        while verdicts == nil { RunLoop.main.run(until: .now.addingTimeInterval(0.2)) }
        let skipped = (verdicts ?? []).filter { $0.refusal != nil }
        print("shallow rows a run would skip now: \(skipped.count)")
        for row in skipped { print("  \(row.id)\t\(row.refusal ?? "")") }
        // The leftover rows, checked right after the expanded scan; too old a scan counted apart from a real refusal.
        let earlyRefused = early.filter { $0.refusal != nil && $0.refusal != CleanupExecutor.staleRefusal }
        print("leftover rows a run would skip right after the scan: \(earlyRefused.count) of \(early.count)"
              + " · expired \(early.filter { $0.refusal == CleanupExecutor.staleRefusal }.count)")
        for row in earlyRefused { print("  \(row.id)\t\(row.refusal ?? "")") }
        // Every other row a person ticks by hand, each on its own: a batch would mark rows whose paths overlap as
        // refused, which a person never ticks together.
        let checked = Set(early.map(\.id))
        var manual: [(id: String, refusal: String?)]?
        Task { manual = await manualPreflight(rows.filter { !checked.contains($0.id) }, executor: executor) }
        while manual == nil { RunLoop.main.run(until: .now.addingTimeInterval(0.2)) }
        let refused = (manual ?? []).filter { $0.refusal != nil }
        print("hand-picked rows a run would skip now: \(refused.count) of \(manual?.count ?? 0)"
              + " · expired \(refused.filter { $0.refusal == CleanupExecutor.staleRefusal }.count)")
        for row in refused { print("  \(row.id)\t\(row.refusal ?? "")") }
        exit(0)
    }

    /// The executor's own checks on each row a person may tick that the shallow clean-up does not take, one row at a
    /// time; deletes nothing.
    nonisolated static func manualPreflight(_ rows: [CleanupCandidate], executor: CleanupExecutor) async -> [(id: String, refusal: String?)] {
        await executor.preflightEach(rows.filter { $0.isSelectable && !$0.isShallow }, shallow: false)
    }

    /// What the expanded scan and the memory side found, for the report's summary.
    struct Summary {
        struct Processes: Equatable {
            var helpersSummed: Bool
            var orphans: Int
            /// nil when the sessions folder could not be read.
            var idleSessions: Int?
            /// Virtual machines and emulators running.
            var machines = 0
        }

        var runtimes: [CleanupCandidate]
        var projects: [CleanupCandidate]
        var jobs: [CleanupCandidate]
        var discovery: ProjectDiscovery.Result?
        /// The usual build cache folders the lending map read besides the ones the walk found.
        var standardCaches: Int
        var memory: BorrowerMemory.State
        var lifts: Int
        /// nil when the process list could not be read.
        var processes: Processes?
        /// Folders macOS refused the general scan's patterns, as the process running the report sees them.
        var readFailures = 0
        /// Rows a person's rule decided.
        var ruleRows = 0
        /// How long `scanProjects()` took; nil when not measured.
        var expandedSeconds: Double?
        /// Simulator builds and folders of captures, as listed.
        var leftovers: [CleanupCandidate] = []
    }

    /// A row in the per-area listing, marked when the dashboard ticks it to begin with or only a re-proof cleared it.
    nonisolated static func rowLine(_ row: CleanupCandidate) -> String {
        var line = "    \(row.lowerBound ? "≥" : "")\(row.bytes.diskText)\t\(row.name)\t\(row.reasonText)\t\(row.detail)"
        if row.isPreselected { line += "\t미리 체크" }
        if row.reproved { line += "\t다시 증명" }
        return line
    }

    /// One line per area and state: counts only, never a row's name or path.
    nonisolated static func lines(_ summary: Summary) -> [String] {
        func count(_ title: String, _ rows: [CleanupCandidate]) -> String {
            "\(title): \(rows.count)줄 · 고를 수 있음 \(rows.filter(\.isSelectable).count)"
        }
        let projects = summary.projects
        var lines = [
            count("시뮬레이터 런타임", summary.runtimes),
            count("프로젝트 · Xcode 빌드 캐시", projects.filter { $0.id.hasPrefix("project.derivedData.") }),
            count("프로젝트 · git 이 무시하는 빌드 산출물", projects.filter { $0.id.hasPrefix("project.artifact.") }),
            count("프로젝트 · node_modules", projects.filter { $0.id.hasPrefix("project.nodeModules.") }),
            count("끝난 AI 작업 임시 파일", summary.jobs),
        ]
        if let discovery = summary.discovery {
            lines.append("확장 탐색: 폴더 \(discovery.visited)개 · " + (discovery.partial ? "부분 탐색(예산 소진)" : "끝까지 탐색"))
            lines.append("검사하지 않은 곳: " + (discovery.skipped.isEmpty ? "없음" : discovery.skipped.joined(separator: " · ")))
            lines.append("차용 지도 범위: 표준 빌드 캐시 \(summary.standardCaches)곳 + 찾은 빌드 캐시 \(discovery.derivedData.count)곳")
            lines.append("git 목록: 실패 \(discovery.gitFailed)곳 · 시간이 모자라 못 봄 \(discovery.gitUnattempted)곳")
            let apps = summary.leftovers.filter { $0.kind == .appCopies }, media = summary.leftovers.filter { $0.kind == .media }
            func sized(_ rows: [CleanupCandidate]) -> String {
                "\(rows.count)줄 · 고를 수 있음 \(rows.filter(\.isSelectable).count) · \(rows.filter(\.isSelectable).reduce(0) { $0 + $1.bytes }.diskText)"
            }
            lines.append("작업 폴더 앱 사본: 찾음 \(discovery.appCopies.count) · " + sized(apps))
            lines.append("화면·녹화 폴더: 찾음 \(discovery.mediaFolders.count) · " + sized(media))
            lines.append("앱 사본·화면 기록 중 최근이라 뺌 \(discovery.leftoverRecent) · 시간이 다 돼 못 봄 \(discovery.leftoverLate)")
        } else {
            lines.append("확장 탐색: 하지 않음")
        }
        switch summary.memory {
        case .none: lines.append("차용 기억: 없음")
        case .corrupt: lines.append("차용 기억: 손상")
        case .edges(let edges): lines.append("차용 기억: 정상 · 연결 \(edges.count)개")
        }
        lines.append("다시 증명한 보통 줄: \(summary.lifts)개")
        lines.append("읽기 거부: \(summary.readFailures)곳(이 보고서를 실행한 프로그램의 권한 기준)")
        lines.append("사용자 규칙으로 정한 줄: \(summary.ruleRows)개")
        lines.append("확장 검사 시간: " + (summary.expandedSeconds.map { String(format: "%.1f초", $0) } ?? "재지 않음"))
        if let side = summary.processes {
            lines.append("메모리 쪽: 보조 프로세스 합산 " + (side.helpersSummed ? "가능" : "불가") + " · 주인 없는 개발 도구 \(side.orphans)개 · 오래 쉬는 AI 세션 "
                         + (side.idleSessions.map { "\($0)개" } ?? "읽지 못함") + " · 가상 머신·에뮬레이터 \(side.machines)개")
        } else {
            lines.append("메모리 쪽: 프로세스 목록을 읽지 못함")
        }
        return lines
    }

    /// The space map as the disk screen shows it: roots of 1 GB or more with what the list offers in each, the measured sum
    /// beside the volume's own count, and swap.
    nonisolated static func spaceLines(_ map: SpaceMap?, seconds: Double?, used: Int64?, rows: [CleanupCandidate], swap: UInt64?) -> [String] {
        var lines = ["스왑: " + (DiskScreen.swapText(swap) ?? (swap == nil ? "읽지 못함" : "1 GB 미만"))]
        guard let map else { return lines + ["공간 지도: 재지 않음"] }
        lines.append("공간 지도: " + (seconds.map { String(format: "%.1f초", $0) } ?? "") + " · " + SpaceMapCard.summary(map, used: used))
        func count(_ nodes: [SpaceMap.Node]) -> Int { nodes.reduce(0) { $0 + 1 + count($1.children) } }
        func deepest(_ nodes: [SpaceMap.Node]) -> Int { nodes.map { 1 + deepest($0.children) }.max() ?? 0 }
        lines.append("공간 지도 칸: \(count(map.roots))개 · 깊이 \(deepest(map.roots))단계")
        for node in map.roots where node.bytes >= SpaceMapCard.threshold {
            let offered = SpaceMap.offered(under: node, rows)
            lines.append("  \(node.lowerBound ? "≥" : "")\(node.bytes.diskText)\t\(node.name)" + (offered > 0 ? "\t정리 후보 \(offered.diskText)" : "")
                         + (node.onHomeVolume ? "" : "\t다른 볼륨"))
        }
        return lines
    }

    /// Whether the names `lsof` gives holders are the names the kernel lists running processes by, which the quit check
    /// compares: pids both read, and how many names differ. Counts only.
    nonisolated static func processNameLine() -> String {
        guard let output = Command.run("/usr/sbin/lsof", ["-n", "-Fpc"], timeout: .seconds(15)), output.status == 0,
              let snapshot = ProcessSnapshot.capture() else { return "프로세스 이름 대조: 읽지 못함" }
        var lsof: [Int32: String] = [:]
        var pid: Int32 = 0
        for line in String(decoding: output.stdout, as: UTF8.self).split(separator: "\n") {
            if line.first == "p" { pid = Int32(line.dropFirst()) ?? 0 } else if line.first == "c" { lsof[pid] = String(line.dropFirst()) }
        }
        let both = lsof.compactMap { pid, name in snapshot.entries[pid]?.name.map { (name, $0) } }
        return "프로세스 이름 대조: 둘 다 읽은 pid \(both.count) · 다른 이름 \(both.filter { $0.0 != $0.1 }.count) · 실행 중 이름 집합 "
            + (snapshot.names() == nil ? "믿을 수 없음" : "읽음")
    }

    /// What the 2026-11-24 work added, one line each: rows nothing could tell, the person's rules, the disk summary and
    /// the answers for the folders asked about.
    nonisolated static func generalLines(rows: [CleanupCandidate], rules: UserRuleStore.State, narration: DiskNarrator.Narration?,
                                         asked: [(name: String, answer: RuleAdvisor.Answer?)]) -> [String] {
        let unsure = rows.filter(CacheRules.isUnsure)
        var lines = ["근거 부족: \(unsure.count)줄 · \(unsure.reduce(0) { $0 + $1.bytes }.diskText) · 기기 AI에게 물을 수 있음 \(rows.filter { $0.askInput != nil }.count)줄"]
        switch rules {
        case .none: lines.append("사용자 규칙: 없음")
        case .unreadable: lines.append("사용자 규칙: 파일을 읽을 수 없음(규칙 없이 판정)")
        case .rules(let paths): lines.append("사용자 규칙: \(paths.count)개")
        }
        if let narration {
            lines.append("디스크 요약(" + (narration.byModel ? "기기 AI가 고름" : "템플릿") + "): " + narration.lines.joined(separator: " / "))
        } else {
            lines.append("디스크 요약: 디스크를 읽지 못함")
        }
        lines.append("묻기 결과(규칙은 저장하지 않음): \(asked.count)줄")
        for (name, answer) in asked {
            let said = switch answer {
            case .proposal(let evidence)?: "제안\t" + evidence
            case .kept(let evidence)?: "지킴\t" + evidence
            case .unsure(let reason)?: "판단 못 함\t" + reason
            case .unavailable(let reason)?: "모델 없음\t" + reason
            case .asking?, nil: "답 없음(시간 초과)"
            }
            lines.append("  \(name)\t" + said)
        }
        return lines
    }

    /// The memory screen's reading taken twice with `between` in the middle, since idle sessions need two; reads only.
    nonisolated static func processes(_ sources: SystemMonitor.ProcessSources, apps: [pid_t: String?], idleAge: TimeInterval, between: () -> Void) -> Summary.Processes? {
        let first = sources.read(previous: nil, apps: apps, idleAge: idleAge)
        guard first.snapshot != nil else { return nil }
        between()
        let second = sources.read(previous: first.snapshot, apps: apps, idleAge: idleAge)
        guard second.snapshot != nil else { return nil }
        return Summary.Processes(helpersSummed: second.owners != nil, orphans: second.orphans.count, idleSessions: second.sessions?.count,
                                 machines: second.machines.count)
    }
}
