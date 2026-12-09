import Charts
import SwiftUI

struct MemoryScreen: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Booted simulators; nil before the first read or when it failed.
    @State private var simulators: [BootedSimulator]?
    /// What this Mac is used for, read when the screen appears; nil before that.
    @State private var environment: WorkEnvironment?
    @State private var reading = false
    /// Simulators ticked to switch off, by UDID; the idle ones start ticked.
    @State private var picked: Set<String> = []
    /// Apps a person ticked to quit, as they were when ticked; nothing starts ticked.
    @State private var pickedApps = AppPicks()
    /// Orphaned tools a person ticked, as they were when ticked: a reused pid is a different process and is not offered.
    @State private var pickedOrphans: [pid_t: OrphanProcess] = [:]
    /// Idle sessions a person ticked, as they were when ticked: a session used since is a different one.
    @State private var pickedSessions: [pid_t: IdleSession] = [:]
    @State private var run: RunProgress?
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gutter) {
                if let memory = system.memory {
                    compositionCard(memory).riseIn(0)
                    LiquidGrid(minimumColumnWidth: 260, maximumColumns: 3) {
                        Card {
                            CardHeader("메모리 압력", symbol: "chart.xyaxis.line", info: MemoryChart.info) {
                                Text(system.pressureSpanText).font(.callout).foregroundStyle(.secondary)
                            }
                            MemoryChart().frame(minHeight: 200)
                        }
                        .riseIn(1)
                        .gridSpan(2)
                        if Self.showsSimulators(environment, simulators) {
                            simulatorCard.riseIn(4).gridSpan(2)
                        }
                        Card {
                            CardHeader("쓰지 않는 앱", symbol: "moon.zzz",
                                       info: "지금 앞에 있는 앱과 30분 안에 쓴 앱은 빼고 창 없이 떠 있는 앱부터 보여 줍니다. 즉시 정리에는 넣지 않습니다. 사용 시각은 Macbak을 켠 뒤부터 셉니다.")
                            IdleAppList(apps: system.idleApps, picked: $pickedApps, enabled: run == nil)
                        }
                        .riseIn(5)
                        .gridSpan(2)
                        if !system.orphans.isEmpty {
                            orphanCard.riseIn(5).gridSpan(2)
                        }
                        if Self.showsMachines(system.machines) {
                            machineCard.riseIn(5).gridSpan(2)
                        }
                        if !system.idleSessions.isEmpty {
                            sessionCard.riseIn(5).gridSpan(2)
                        }
                        Card {
                            CardHeader("메모리를 많이 쓰는 앱", symbol: "square.stack.3d.up", info: Self.appsInfo(system.ownership)) {
                                if let note = system.ownership.note {
                                    Text(note).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                            AppUsageList(apps: system.apps)
                        }
                        .riseIn(6)
                        .gridSpan(2)
                    }
                }
            }
            .readableColumn()
        }
        .softScrollEdges()
        .floatingBottomBar {
            // Nothing picked and nothing running: no bar with a dead button over the list.
            if hasPicks || run != nil {
                shutdownBar
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 18)
            }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming) {
            Button("정리", role: .destructive) { clean(pickedSimulators, chosenApps, chosenOrphans, chosenSessions) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        .task { await reload() }
        .onAppear {
            system.memoryScreenShown = true
            Task { await system.refreshProcesses() }
        }
        .onDisappear { system.memoryScreenShown = false }
    }

    private var pickedSimulators: [BootedSimulator] { (simulators ?? []).filter { $0.isIdle && picked.contains($0.udid) } }
    private var chosenApps: [AppMemory] { pickedApps.chosen(from: system.idleApps) }
    private var chosenOrphans: [OrphanProcess] { system.orphans.filter { pickedOrphans[$0.pid]?.isSame(as: $0) ?? false } }
    private var chosenSessions: [IdleSession] { system.idleSessions.filter { pickedSessions[$0.id]?.record == $0.record } }

    private var confirmTitle: String {
        [pickedSimulators.isEmpty ? nil : "시뮬레이터 \(pickedSimulators.count)대 끄기", chosenApps.isEmpty ? nil : "앱 \(chosenApps.count)개 종료",
         chosenOrphans.isEmpty ? nil : "개발 도구 \(chosenOrphans.count)개 종료", chosenSessions.isEmpty ? nil : "AI 세션 \(chosenSessions.count)개 끝내기"]
            .compactMap(\.self).joined(separator: " · ")
    }

    private var confirmMessage: String {
        var lines: [String] = []
        if !pickedSimulators.isEmpty {
            lines.append("끌 시뮬레이터: " + pickedSimulators.map(\.name).joined(separator: ", "))
            lines.append("기기와 데이터는 그대로이고 실행 중이던 앱만 닫힙니다. 끄기 직전에 다시 확인합니다.")
        }
        if !chosenApps.isEmpty {
            lines.append("종료할 앱: " + chosenApps.map(\.name).joined(separator: ", "))
            lines.append("저장하지 않은 문서가 있으면 각 앱이 직접 묻습니다. 강제로 종료하지 않습니다.")
        }
        if !chosenOrphans.isEmpty {
            lines.append("종료할 개발 도구: " + chosenOrphans.map(\.name).joined(separator: ", "))
            lines.append("종료 요청만 보내고 강제로 끝내지 않습니다. 보내기 직전에 같은 프로세스인지 다시 확인합니다.")
        }
        if !chosenSessions.isEmpty {
            lines.append("끝낼 AI 세션: " + chosenSessions.map(\.record.name).joined(separator: ", "))
            lines.append("세션을 끝내면 그 작업이 멈춥니다. 대화 기록은 남습니다. 끝내기 직전에 여전히 쉬는지 두 번 확인합니다.")
            lines.append("세션이 띄운 보조 프로세스도 함께 끝냅니다. 잠든 채 기다리는 긴 작업도 쉬는 것으로 보일 수 있습니다.")
        }
        return lines.joined(separator: "\n")
    }

    /// The heavy-apps card's ⓘ: what its figures count, which is not what the glance screen counts.
    static func appsInfo(_ ownership: ProcessOwnership.State) -> String {
        if case .measured = ownership {
            return "앱마다 보조 프로세스까지 더해 셉니다. 한눈에 화면은 앱의 주 프로세스만 세므로 값이 다를 수 있습니다. " + systemNote
        }
        return "앱마다 주 프로세스만 셉니다. " + systemNote
    }

    /// The list reads regular apps only, and macOS does not tell other apps what its own processes use.
    private static let systemNote = "Dock에 보이는 앱만 세므로 WindowServer 같은 시스템 프로세스는 목록에 없습니다."


    /// The machine card is there only while a virtual machine or an emulator runs.
    static func showsMachines(_ machines: [DevMachine]) -> Bool { !machines.isEmpty }

    /// Virtual machines and emulators, with how to stop each in its own tool. Shown only: nothing here stops them.
    private var machineCard: some View {
        Card {
            CardHeader("가상 머신·에뮬레이터", symbol: "shippingbox",
                       info: "가상 머신과 에뮬레이터는 끌 때까지 메모리를 돌려주지 않습니다. 안에서 도는 작업이 있을 수 있어 Macbak은 끄지 않고 끄는 곳만 알려 줍니다.")
            VStack(spacing: 10) {
                ForEach(system.machines) { machine in
                    HStack(spacing: 12) {
                        Image(systemName: machine.kind == .androidEmulator ? "iphone.gen3" : "shippingbox").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(machine.title).font(.body).lineLimit(1)
                            Text(machine.howToStop).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 12)
                        Text(machine.footprint?.memoryText ?? "–").font(.body.monospacedDigit()).frame(width: 72, alignment: .trailing)
                    }
                }
            }
        }
    }

    /// Developer tools whose terminal or parent tool is gone. Nothing starts ticked.
    private var orphanCard: some View {
        Card {
            CardHeader("혼자 남은 개발 도구", symbol: "terminal",
                       info: "띄운 터미널이나 도구가 먼저 끝나 혼자 남은 개발 도구입니다. 개발 도구 위치에 설치된 것만 보여 주고 서비스로 등록된 것과 10분 안에 시작한 것은 뺐습니다.")
            VStack(spacing: 10) {
                ForEach(system.orphans) { orphan in
                    HStack(spacing: 12) {
                        Toggle(orphan.name, isOn: Binding(
                            get: { pickedOrphans[orphan.pid]?.isSame(as: orphan) ?? false },
                            set: { pickedOrphans[orphan.pid] = $0 ? orphan : nil }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(run != nil)
                        Image(systemName: "terminal").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(orphan.name).font(.body).lineLimit(1)
                            Text("혼자 남아 " + IdleApp.duration(Date.now.timeIntervalSince(orphan.start)) + "째 실행 중").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        Text(orphan.footprint?.memoryText ?? "–").font(.body.monospacedDigit()).frame(width: 72, alignment: .trailing)
                    }
                }
            }
        }
    }

    /// Claude sessions idle past the Settings age, with what they started. Nothing starts ticked.
    private var sessionCard: some View {
        Card {
            CardHeader("오래 쉬는 AI 세션", symbol: "sparkles",
                       info: "설정한 시간보다 오래 쉬고 띄운 프로세스도 모두 쉬는 Claude Code 세션입니다. 진행 중인 작업이 있거나 마지막 활동 뒤에 시작한 프로세스가 있는 세션은 뺐습니다.")
            VStack(spacing: 10) {
                ForEach(system.idleSessions) { session in
                    HStack(spacing: 12) {
                        Toggle(session.record.name, isOn: Binding(
                            get: { pickedSessions[session.id]?.record == session.record },
                            set: { pickedSessions[session.id] = $0 ? session : nil }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(run != nil)
                        Image(systemName: "sparkles").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.record.name).font(.body).lineLimit(1)
                            Text(IdleApp.duration(Date.now.timeIntervalSince(session.record.updatedAt)) + " 동안 쉼 · 보조 프로세스 \(session.helpers.count)개")
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        Text(session.footprint.memoryText).font(.body.monospacedDigit()).frame(width: 72, alignment: .trailing)
                    }
                }
            }
        }
    }

    /// The simulator card belongs on a Mac with Apple development tools, or one where a simulator is on anyway; it is
    /// shown while that is not known yet.
    static func showsSimulators(_ environment: WorkEnvironment?, _ simulators: [BootedSimulator]?) -> Bool {
        (environment?.has(.apple) ?? true) || !(simulators ?? []).isEmpty
    }

    /// Memory held for nothing: simulators left booted that no test, debugger or recent launch is using.
    private var simulatorCard: some View {
        Card {
            CardHeader("지금 줄일 수 있는 메모리", symbol: "ipad.and.iphone",
                       info: "켜진 채 남은 시뮬레이터를 끕니다. 디버거·테스트가 쓰거나 최근 1시간 안에 쓴 시뮬레이터는 끄지 않습니다.") {
                if reading {
                    ProgressView().controlSize(.small)
                } else {
                    Button("다시 확인") { Task { await reload() } }
                        .glassAction()
                        .disabled(run != nil)
                }
            }
            if let simulators {
                if simulators.isEmpty {
                    Text("켜진 시뮬레이터가 없습니다.").font(.body).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 10) {
                        ForEach(simulators) { simulator in
                            HStack(spacing: 12) {
                                Toggle(simulator.name, isOn: Binding(
                                    get: { picked.contains(simulator.udid) },
                                    set: { if $0 { picked.insert(simulator.udid) } else { picked.remove(simulator.udid) } }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .disabled(!simulator.isIdle || run != nil)
                                .opacity(simulator.isIdle ? 1 : 0)
                                Image(systemName: "ipad.and.iphone").foregroundStyle(.secondary).frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(simulator.name).font(.body).lineLimit(1)
                                    Text(simulator.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 12)
                                Text(simulator.memory.memoryText).font(.body.monospacedDigit())
                            }
                        }
                    }
                }
            } else if !reading {
                Text("사용 여부를 확인하지 못해 아무것도 끄지 않습니다.").font(.body).foregroundStyle(.secondary)
            }
        }
    }

    private var hasPicks: Bool {
        !pickedSimulators.isEmpty || !chosenApps.isEmpty || !chosenOrphans.isEmpty || !chosenSessions.isEmpty
    }

    /// The ticked simulators and apps beside "정리…"; confirming morphs the capsule into the run panel.
    private var shutdownBar: some View {
        let simulators = pickedSimulators
        let apps = chosenApps
        let orphans = chosenOrphans
        let sessions = chosenSessions
        // Each process once, however many chosen groups hold it.
        let groups = apps.map(\.members) + orphans.map { Set([$0.pid]) } + sessions.map(\.members)
        let processBytes = system.processes.map { ProcessOwnership.union(groups, in: $0) } ?? apps.reduce(UInt64(0)) { $0 + $1.total }
        let bytes = simulators.reduce(UInt64(0)) { $0 + $1.memory } + processBytes
        let parts = [simulators.isEmpty ? nil : "시뮬레이터 \(simulators.count)대", apps.isEmpty ? nil : "앱 \(apps.count)개",
                     orphans.isEmpty ? nil : "개발 도구 \(orphans.count)개", sessions.isEmpty ? nil : "AI 세션 \(sessions.count)개"].compactMap(\.self)
        // "시뮬레이터 5대를 끄면 약 10.7 GB": the verb follows what is picked, closing when anything else is.
        let verb = simulators.isEmpty || parts.count > 1 ? "정리하면" : "끄면"
        return RunBar(
            actionTitle: "정리…",
            canRun: run == nil,
            run: run,
            wording: .memoryCleanup,
            total: { UInt64($0).memoryText },
            start: { confirming = true },
            close: {
                withAnimation(reduceMotion ? nil : Theme.morph) { run = nil }
                Task { await reload() }
            }
        ) {
            VStack(alignment: .leading, spacing: 1) {
                // The bar shows only with something picked (or a run going), so there is always a sum here.
                Text("약 " + bytes.memoryText)
                    .font(Theme.numeral(20))
                    .monospacedDigit()
                Text(parts.joined(separator: " · ") + "를 \(verb)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func reload() async {
        reading = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        let (found, kinds) = await Task.detached(priority: .utility) { (SimulatorMemory.read(), WorkEnvironment.detect(home: home)) }.value
        simulators = found
        environment = kinds
        picked = Set(found?.filter(\.isIdle).map(\.udid) ?? [])
        reading = false
    }

    /// Switches the simulators off, asks the apps and then the orphaned tools to quit, and reports the memory change
    /// measured around all of it.
    private func clean(_ simulators: [BootedSimulator], _ apps: [AppMemory], _ orphans: [OrphanProcess], _ sessions: [IdleSession]) {
        withAnimation(reduceMotion ? nil : Theme.morph) {
            run = RunProgress(steps: simulators.map(\.runStep) + apps.map(\.runStep) + orphans.map(\.runStep) + sessions.map(\.runStep))
        }
        let sessionEnding = AISessions.Ending.live(idleAge: system.sessionIdleAge)
        Task {
            let before = SystemReader.memory()?.used
            let off = await SimulatorShutdown.switchOff(simulators) { id, problem in mark(id, problem) }
            var closed = 0
            for app in apps {
                // Asked again right before: it may have come back to use while the others were closing.
                guard pickedApps.chosen(from: system.idleApps).contains(where: { $0.id == app.id }) else {
                    mark(app.runStep.id, "그사이 다시 씀")
                    continue
                }
                let outcome = await AppQuitter.quit(app, wait: .seconds(5))
                if outcome == .quit {
                    closed += 1
                    pickedApps.set(app, false)
                }
                mark(app.runStep.id, outcome.reason)
            }
            var ended = 0
            for orphan in orphans {
                let outcome = await OrphanProcesses.end(orphan, using: .live)
                if outcome == .ended {
                    ended += 1
                    pickedOrphans[orphan.pid] = nil
                }
                mark(orphan.runStep.id, outcome.reason)
            }
            var finished = 0
            for session in sessions {
                let outcome = await AISessions.end(session, using: sessionEnding)
                if outcome.rootEnded {
                    finished += 1
                    pickedSessions[session.id] = nil
                }
                mark(session.runStep.id, outcome.reason)
            }
            // Memory is handed back over a few seconds.
            try? await Task.sleep(for: .seconds(3))
            var parts: [String] = []
            if !simulators.isEmpty { parts.append("시뮬레이터 \(off)대 끔") }
            if !apps.isEmpty { parts.append("앱 \(closed)개 종료") }
            if !orphans.isEmpty { parts.append("개발 도구 \(ended)개 종료") }
            if !sessions.isEmpty { parts.append("AI 세션 \(finished)개 끝남") }
            if let before, let after = SystemReader.memory()?.used, before > after { parts.append("메모리 \((before - after).memoryText) 줄어듦") }
            withAnimation(reduceMotion ? nil : .smooth) { run?.outcome = parts.joined(separator: " · ") }
            system.refreshAll()
        }
    }

    private func mark(_ id: String, _ problem: String?) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            if let problem { run?.problems[id] = problem }
            run?.done += 1
        }
    }

    private func compositionCard(_ memory: MemoryUsage) -> some View {
        Card {
            CardHeader("메모리 구성", symbol: "memorychip", info: Self.compositionInfo) {
                if let pressure = memory.pressure { StatusTag(pressure).font(.callout) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(memory.used.memoryText)
                    .font(Theme.numeral(40))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(memory.used)))
                Text("/ \(memory.physical.memoryText) 사용 중").font(.title3).foregroundStyle(.secondary)
            }
            SegmentBar(segments: memory.segments, height: 22)
            AdaptiveGrid(minimumColumnWidth: 220, maximumColumns: 3, spacing: 12, fillsRows: false) {
                LegendRow(.blue, title: "앱 메모리", value: memory.app.memoryText)
                LegendRow(.pink, title: "고정 메모리", value: memory.wired.memoryText)
                LegendRow(.indigo, title: "압축됨", value: memory.compressed.memoryText)
                LegendRow(.gray, title: "캐시된 파일", value: memory.cached.memoryText)
                LegendRow(.quaternary, title: "여유", value: memory.free.memoryText)
                if memory.other > 0 {
                    LegendRow(.tertiary, title: "기타", value: memory.other.memoryText)
                }
            }
            // Why it looks full: what was compressed from how much, and what went to disk.
            if let why = memory.whyText {
                Text(why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let pressure = memory.pressure {
                Text(pressure.advice).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The composition card's ⓘ: what each part is, how "사용 중" adds up, and what swap is.
    static let compositionInfo = """
        앱 메모리: 실행 중인 앱이 쓰는 메모리
        고정 메모리: macOS가 늘 붙잡아 두는 메모리
        압축됨: 자리를 아끼려고 압축해 둔 메모리(압축한 뒤 크기)
        캐시된 파일: 필요하면 바로 비울 수 있는 메모리
        기타: 위 항목으로 나누지 못한 나머지

        사용 중은 앱 메모리, 고정 메모리, 압축된 메모리를 더한 값입니다. 활성 상태 보기와 같은 방식입니다.

        스왑은 메모리가 모자라 디스크로 내보낸 양입니다. 늘수록 앱이 느려질 수 있습니다.
        """
}

/// Unused apps with a checkbox each, the reason each looks unused, and its memory. Nothing starts ticked.
struct IdleAppList: View {
    let apps: [IdleApp]
    @Binding var picked: AppPicks
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if apps.isEmpty {
            Text("지금은 쓰지 않는 앱이 없습니다.").font(.body).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 10) {
                ForEach(apps) { idle in
                    let app = idle.app
                    HStack(spacing: 12) {
                        Toggle(app.name, isOn: Binding(get: { picked.isTicked(idle) }, set: { picked.set(app, $0) }))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .disabled(!enabled)
                        Group {
                            if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app") }
                        }
                        .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.body).lineLimit(1)
                            Text(idle.reason).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        Text(app.totalText)
                            .font(.body.monospacedDigit())
                            .frame(width: 72, alignment: .trailing)
                    }
                }
            }
            .animation(reduceMotion ? nil : Theme.stateChange, value: apps.map(\.id))
        }
    }
}

struct AppUsageList: View {
    let apps: [AppMemory]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if apps.isEmpty {
            Text("앱 정보를 읽지 못했습니다.").font(.body).foregroundStyle(.secondary)
        } else {
            let largest = Double(apps.map(\.total).max() ?? 1)
            VStack(spacing: 10) {
                ForEach(apps) { app in
                    HStack(spacing: 12) {
                        Group {
                            if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app") }
                        }
                        .frame(width: 24, height: 24)
                        Text(app.name).font(.body).lineLimit(1).frame(minWidth: 90, maxWidth: 170, alignment: .leading)
                        MeterBar(fraction: Double(app.total) / largest, tint: Color.secondary.opacity(0.6))
                        Text(app.totalText)
                            .font(.body.monospacedDigit())
                            .frame(width: 72, alignment: .trailing)
                    }
                }
            }
            .animation(reduceMotion ? nil : Theme.stateChange, value: apps.map(\.total))
        }
    }
}

/// Memory pressure over the last half hour, a sample every 30 seconds. Pressure rather than use: macOS fills memory
/// on purpose, so a used-memory line sits at the top; pressure says whether that costs anything.
/// - Note: Time on the x axis, so a sleep or a stalled poll shows as a gap; the line changes twice a minute.
struct MemoryChart: View {
    @Environment(SystemMonitor.self) private var system
    @State private var selectedDate: Date?

    static let info = "macOS가 메모리를 얼마나 빠듯하게 보는지를 30초마다 기록합니다. 사용량은 macOS가 일부러 채워 두어 늘 높게 보이므로, 메모리가 정말 모자란지는 압력으로 봅니다."

    var body: some View {
        // Up to now, not to the newest sample: after a long sleep the old half hour is gone, not shown as recent.
        let end = Date.now
        let start = end.addingTimeInterval(-system.pressureSpan)
        let samples = system.pressureHistory.filter { $0.date >= start }
        let segments = Self.segments(samples, gap: system.pressureSpan / Double(SystemMonitor.historyCapacity) * 2)
        let lengths = Dictionary(segments.map { ($0.segment, 1) }, uniquingKeysWith: +)
        let selected = selectedDate.flatMap { date in
            segments.map(\.sample).min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }

        Chart {
            ForEach(segments, id: \.sample.id) { point in
                LineMark(x: .value("시각", point.sample.date), y: .value("압력", point.sample.share * 100), series: .value("구간", point.segment))
                    .foregroundStyle(.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                // The newest sample as a dot, and any sample a gap left alone, which has no line to draw.
                if point.sample.id == samples.last?.id || lengths[point.segment] == 1 {
                    PointMark(x: .value("시각", point.sample.date), y: .value("압력", point.sample.share * 100))
                        .foregroundStyle(.blue)
                        .symbolSize(30)
                }
            }
            if let selected {
                RuleMark(x: .value("시각", selected.date))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        Text(Self.label(selected))
                            .font(.callout.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .floatingGlass(in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
            }
        }
        // Fixed on both axes: the last half hour, 0 to 100%.
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let percent = value.as(Double.self) { Text(percent.percentText).font(.callout) }
                }
            }
        }
        .chartXSelection(value: $selectedDate)
        .overlay {
            if samples.isEmpty { Text("재는 중").font(.callout).foregroundStyle(.secondary) }
        }
        .accessibilityLabel("메모리 압력 변화")
        .accessibilityValue(samples.last.map(Self.label) ?? "재는 중")
    }

    /// Each sample with the stretch it belongs to; a pause longer than `gap` starts a new one, so the line breaks there.
    nonisolated static func segments(_ samples: [PressureSample], gap: TimeInterval) -> [(sample: PressureSample, segment: Int)] {
        var segment = 0
        return samples.enumerated().map { index, sample in
            if index > 0, sample.date.timeIntervalSince(samples[index - 1].date) > gap { segment += 1 }
            return (sample, segment)
        }
    }

    private static func label(_ sample: PressureSample) -> String {
        [(sample.share * 100).percentText, sample.level?.shortTitle, sample.date.formatted(date: .omitted, time: .shortened)]
            .compactMap(\.self).joined(separator: " · ")
    }
}
