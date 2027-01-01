import AppKit
import SwiftUI

/// The menu bar item's picture and what VoiceOver reads for it, replaced only when they change.
///
/// Read straight from the monitors in the label's body, they came anew every 2 seconds, and the menu bar laid the item out and
/// drew it again on every display though it looked the same: about 1.2% of a core, of which drawing the picture was 0.1
/// (measured 2026-12-31).
@MainActor
@Observable
final class MenuBarPicture {
    /// The usual item's symbol until the first drawing.
    private(set) var image = NSImage(systemSymbolName: "memorychip", accessibilityDescription: nil) ?? NSImage()
    private(set) var text = "Macbak"

    let source: MenuBarHint.Source
    @ObservationIgnored private var drawing: MenuBarGlyph.Drawing?
    @ObservationIgnored private var isStarted = false

    init(_ source: MenuBarHint.Source) { self.source = source }

    /// Called again whenever the label appears; only the first one starts anything.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        refresh()
    }

    /// Looks at what the item shows and waits for the next change of it. Each look registers once and is told once, so there
    /// is never more than one waiting.
    private func refresh() {
        let system = source.system, settings = source.settings, usage = source.usage
        let seen = withObservationTracking {
            // Out of the menu bar: only its return matters.
            guard settings.isShown else { return nil as (drawing: MenuBarGlyph.Drawing, text: String)? }
            // Every memory reading, though its value may not show: the time left to a reset and the displays' sharpness tell
            // of no change themselves.
            _ = system.history
            return (MenuBarGlyph.Drawing(settings.content, system: system, usage: usage),
                    MenuBarGlyph.accessibilityText(for: settings.content, system: system, usage: usage))
        } onChange: { [weak self] in
            // Told before the value is in place.
            Task { @MainActor in self?.refresh() }
        }
        guard let seen else { return }
        if drawing != seen.drawing {
            drawing = seen.drawing
            image = MenuBarGlyph.image(of: seen.drawing)
        }
        if text != seen.text { text = seen.text }
    }
}

/// Menu bar title, drawn from the user's menu bar settings.
struct MenuBarLabel: View {
    let picture: MenuBarPicture
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: picture.image)
            .accessibilityLabel(picture.text)
            .onAppear {
                if MainWindow.open == nil { MainWindow.open = openWindow }
                picture.start()
                MenuBarHint.shared.start(picture.source)
            }
    }
}

/// The panel's height on its screen. The modules scroll inside what is left under the menu bar once the footer, the
/// padding and a margin at the bottom are taken, so the footer always shows. The live panel and its snapshots share it.
enum PanelLayout {
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 10
    /// Kept free under the panel.
    static let margin: CGFloat = 16
    /// The least the modules get, on a screen too short for anything else.
    static let minimum: CGFloat = 160

    static func modulesHeight(content: CGFloat, visible: CGFloat, footer: CGFloat) -> CGFloat {
        min(content, max(minimum, visible - margin - footer - padding * 2 - spacing))
    }

    /// `MACBAK_PANEL_VISIBLE_HEIGHT` stands in for the screen's height so a check can make the panel scroll on any
    /// display; with it set the panel also prints a `panel-window` line with its measured heights.
    /// A height a screen could have; anything else (`inf`, a negative, a huge number) is ignored rather than crash the log.
    static let override = ProcessInfo.processInfo.environment["MACBAK_PANEL_VISIBLE_HEIGHT"].flatMap(Double.init)
        .flatMap { $0.isFinite && $0 > 0 && $0 < 100_000 ? CGFloat($0) : nil }

    /// What the panel may fill on a screen: below the menu bar, above the Dock.
    @MainActor static func visibleHeight(of screen: NSScreen?) -> CGFloat {
        override ?? (screen ?? NSScreen.main)?.visibleFrame.height ?? 800
    }
}

extension EnvironmentValues {
    /// Snapshots read the panel's heights here: modules content, their viewport, the footer's frame and the whole panel.
    @Entry var panelFit: ((_ content: CGFloat, _ viewport: CGFloat, _ footer: CGRect, _ total: CGFloat) -> Void)? = nil
}

/// The panel under the menu bar item: a small "한눈에" in rounded modules — activity, memory and disk, AI use and
/// quick clean-ups for memory, disk and AI caches — over the app's actions. It sits on the system's menu bar panel
/// material (Liquid Glass on macOS 26).
/// - Important: The panel window is created hidden at launch and only hidden again on close, so `onAppear` comes once.
///   Opening is read from the window itself; that is when AI sampling resumes and a stale storage scan reruns.
struct MenuBarPanel: View {
    /// Whether the panel is open. The monitors keep sampling while it is; the menu bar has no API to ask.
    @MainActor static var isOpen = false

    @Environment(SystemMonitor.self) private var system
    @Environment(LoopScheduler.self) private var loop
    @Environment(AIMonitor.self) private var ai
    @Environment(AIUsage.self) private var usage
    @Environment(AIStorage.self) private var storage
    @Environment(CleanupCoordinator.self) private var coordinator
    @Environment(CleanupRunner.self) private var runner
    @Environment(AppNavigation.self) private var navigation
    @Environment(AppUpdater.self) private var updater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelFit) private var panelFit
    /// Booted simulators, read when the panel opens; nil until then or when the read failed.
    @State private var simulators: [BootedSimulator]?
    /// The idle simulators waiting for a last look before switching off.
    @State private var confirmingSimulators: [BootedSimulator]?
    @State private var confirmingTrash = false
    @State private var run: RunProgress?
    /// What `run` is doing, for its wording and units.
    @State private var runKind = RunKind.cleanup
    /// The AI row opened in place: `activityRow`, the only one that folds.
    @State private var openAIRow: String?
    private static let activityRow = "activity"
    /// Read from the geometry closures, which run off the main actor.
    nonisolated private static let space = "panel"
    /// Heights for `PanelLayout`: the modules as laid out, the footer, the whole panel, and the screen's visible height.
    @State private var contentHeight: CGFloat = 0
    @State private var footerFrame = CGRect.zero
    @State private var totalHeight: CGFloat = 0
    @State private var visible: CGFloat
    @State private var window: NSWindow?
    private let fixedVisible: CGFloat?

    /// - Parameters:
    ///   - openAIRow: the AI row open at first, for snapshots.
    ///   - visibleHeight: a screen height to lay out for instead of the panel's screen, for snapshots.
    init(openAIRow: String? = nil, visibleHeight: CGFloat? = nil) {
        _openAIRow = State(initialValue: openAIRow)
        fixedVisible = visibleHeight
        _visible = State(initialValue: visibleHeight ?? PanelLayout.visibleHeight(of: nil))
    }

    private var viewport: CGFloat {
        max(1, PanelLayout.modulesHeight(content: contentHeight, visible: visible, footer: footerFrame.height))
    }

    private enum RunKind { case cleanup, simulators, trash }

    private var popupShown: Bool { confirmingSimulators != nil || confirmingTrash || run != nil }

    /// Only a disk clean-up stops part way; switching simulators off and emptying the Trash are one step each.
    private var stopRun: (() -> Void)? {
        guard runKind == .cleanup else { return nil }
        return { runner.stop() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PanelLayout.spacing) {
            // The modules scroll on a short screen; the footer stays below them, always in view.
            ScrollView {
                modules.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: viewport)
            footer.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { footerFrame = $0 }
        }
        .padding(PanelLayout.padding)
        .coordinateSpace(.named(Self.space))
        .frame(width: 340)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { totalHeight = $0 }
        .background(HostWindowReader { window = $0 })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
            if let window, note.object as? NSWindow === window { readScreen() }
        }
        .onChange(of: [contentHeight, footerFrame.maxY, totalHeight, visible]) {
            panelFit?(contentHeight, viewport, footerFrame, totalHeight)
            logWindow()
        }
        // Popups float over the content, so the menu window keeps its size.
        .overlay {
            if popupShown { Rectangle().fill(.black.opacity(0.18)).transition(.opacity) }
        }
        .overlay { popup }
        .animatesOnlyWhenShown(onChange: panelShown)
    }

    @ViewBuilder
    private var popup: some View {
        Group {
            if let run {
                RunPanel(run: run, wording: runWording, total: runTotal, done: closeRun, stop: stopRun, stopping: runner.isStopping,
                         width: nil, visibleSteps: 4)
            } else if let confirmingSimulators {
                PanelConfirm(title: "시뮬레이터 \(confirmingSimulators.count)대를 끕니다", note: "실행 중이던 앱만 닫히고 기기와 데이터는 그대로입니다.",
                             info: "끄기 직전에 시뮬레이터마다 아직 쓰지 않는지 다시 확인합니다.",
                             rows: confirmingSimulators.map { ($0.udid, $0.name, $0.memory.memoryText) },
                             total: "약 \(confirmingSimulators.reduce(UInt64(0)) { $0 + $1.memory }.memoryText)", action: "끄기", cancel: dismissPopup) {
                    switchOff(confirmingSimulators)
                }
            } else if confirmingTrash {
                PanelConfirm(title: "휴지통을 비웁니다", note: "휴지통의 파일이 모두 지워지고 되돌릴 수 없습니다.",
                             info: "Finder에 비우기를 요청합니다. 처음 한 번은 macOS가 Macbak의 Finder 제어를 허락할지 묻습니다.",
                             rows: [], total: "늘어난 공간은 비운 뒤 잽니다", action: "비우기", cancel: dismissPopup) {
                    emptyTrash()
                }
            }
        }
        .floatingGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(10)
        .transition(.scale(scale: 0.92).combined(with: .opacity))
        .opacity(popupShown ? 1 : 0)
    }

    // MARK: Modules

    private var modules: some View {
        VStack(alignment: .leading, spacing: PanelLayout.spacing) {
            if let github = updater.github, github.hasNews {
                PanelModule {
                    VStack(alignment: .leading, spacing: 8) {
                        ModuleTitle("업데이트", symbol: "arrow.down.circle")
                        GitHubUpdateRow(update: github).font(.callout)
                    }
                }
            }
            PanelModule { vitals }
            HStack(alignment: .top, spacing: 10) {
                if let memory = system.memory { PanelModule { memoryModule(memory) } }
                if let disk = system.disk { PanelModule { diskModule(disk) } }
            }
            .fixedSize(horizontal: false, vertical: true)
            PanelModule {
                if usage.shown.isEmpty { aiModule } else { aiUsageModule }
            }
            PanelModule { cleanupModule }
        }
    }

    private var vitals: some View {
        let pressure = system.memory?.pressure
        return VStack(alignment: .leading, spacing: 10) {
            ModuleTitle("활동", symbol: "gauge.with.dots.needle.50percent")
            HStack(alignment: .center, spacing: 12) {
                ConcentricVitalRings(sample: system.vitals, pressure: pressure)
                VitalReadouts(sample: system.vitals, pressure: pressure)
            }
        }
    }

    private func memoryModule(_ memory: MemoryUsage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ModuleTitle("메모리", symbol: "memorychip")
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                RollingText(text: memory.used.memoryText, value: Double(memory.used), size: 20)
                // One line even when a legacy scroll bar narrows the module.
                Text("/ \(memory.physical.memoryText)").font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            SegmentBar(segments: memory.segments, height: 6, revealOnAppear: false)
            Text("스왑 " + memory.swapText).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func diskModule(_ disk: DiskUsage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ModuleTitle("디스크", symbol: "internaldrive")
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                RollingText(text: disk.available.diskText, value: Double(disk.available), size: 20)
                Text("남음").font(.callout).foregroundStyle(.secondary)
            }
            SegmentBar(segments: [
                BarSegment("used", Double(disk.used), .blue),
                BarSegment("free", Double(disk.available), .fillQuaternary),
            ], height: 6, revealOnAppear: false)
            Text("전체 \(disk.total.diskText)").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var aiModule: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                ModuleTitle("AI 활동", symbol: Screen.aiActivity.symbol)
                Spacer(minLength: 8)
                if ai.processSampledAt != nil {
                    Text("세션 \(ai.totalSessions)개 · 도구 \(ai.tools.count)개").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if ai.processSampledAt == nil {
                Text("읽는 중…").font(.callout).foregroundStyle(.secondary)
            } else if ai.tools.isEmpty {
                Text("실행 중인 AI 도구가 없습니다").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(ai.tools.prefix(3)) { usage in
                        HStack(spacing: 8) {
                            Circle().fill(usage.tool.vendor.tint).frame(width: 8, height: 8)
                            Text(usage.tool.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(usage.cpu.coreText).foregroundStyle(.secondary)
                            Text(usage.memory.memoryText).frame(width: 64, alignment: .trailing)
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
            }
            if let conversations { Text(conversations).font(.callout).foregroundStyle(.secondary) }
            if !usage.offered.isEmpty {
                Divider()
                usageOffer
            }
        }
    }

    /// Every account still off and its program installed: where the numbers would be, and the way to Settings.
    private var usageOffer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("사용량").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                UsageSettingsButton().controlSize(.small)
            }
            ForEach(usage.offered) { account in UsageOffRow(account: account) }
        }
        .font(.callout)
    }

    /// With usage turned on: each account with every window as a bar, 5시간 first, then the tools on one line, which
    /// opens in place for the details.
    private var aiUsageModule: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                ModuleTitle("AI 활동", symbol: Screen.aiActivity.symbol)
                Spacer(minLength: 8)
                UsageRefresh()
            }
            ForEach(usage.shown) { account in usageRow(account) }
            Divider()
            activityRow
        }
    }

    /// An account, a line for each window, 5시간 first: name, bar and number. A window from 80% adds its reset below.
    private func usageRow(_ account: UsageAccount) -> some View {
        let vendor = account.tool.vendor
        let label = HStack(spacing: 8) {
            Circle().fill(vendor.tint).frame(width: 8, height: 8)
            Text(account.name).frame(width: 52, alignment: .leading)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if account.windows.isEmpty {
                HStack(spacing: 8) {
                    label
                    Spacer(minLength: 8)
                    Text(account.statusText ?? "").foregroundStyle(.secondary)
                }
                .help(account.needsSignIn ? "\(account.tool.name)에 로그인하면 다음 확인 때 보입니다." : "")
            } else {
                // By place: two windows of unknown length are both "한도".
                ForEach(Array(account.windows.enumerated()), id: \.offset) { index, window in
                    HStack(spacing: 8) {
                        label.opacity(index == 0 ? 1 : 0)
                        Text(window.name).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                        MeterBar(fraction: window.fraction, tint: window.tint(vendor))
                        UsagePercent(window: window, font: .callout.monospacedDigit()).frame(minWidth: 46, alignment: .trailing)
                    }
                    if window.isNearLimit { ResetText(window: window).padding(.leading, 120) }  // under its bar
                }
                .opacity(account.isFaded ? 0.45 : 1)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name) \(account.spokenSummary)")
    }

    /// The tools on one line; opened, the tools themselves and the recent conversations.
    private var activityRow: some View {
        let open = openAIRow == Self.activityRow
        return VStack(alignment: .leading, spacing: 6) {
            Button { toggleAIRow(Self.activityRow) } label: {
                HStack(spacing: 8) {
                    Text(ai.processSampledAt == nil ? "읽는 중…"
                         : ai.tools.isEmpty ? "실행 중인 AI 도구가 없습니다"
                         : "도구 \(ai.tools.count)개 · 세션 \(ai.totalSessions)개 · \(ai.tools.reduce(0) { $0 + $1.memory }.memoryText)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer(minLength: 8)
                    FoldChevron(open: open)
                }
                .font(.callout)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "펼침" : "접힘")
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ai.tools.prefix(3)) { usage in
                        HStack(spacing: 8) {
                            Circle().fill(usage.tool.vendor.tint).frame(width: 8, height: 8)
                            Text(usage.tool.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(usage.cpu.coreText).foregroundStyle(.secondary)
                            Text(usage.memory.memoryText).frame(width: 64, alignment: .trailing)
                        }
                        .font(.callout.monospacedDigit())
                    }
                    if let conversations { Text(conversations).font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func toggleAIRow(_ id: String) {
        withAnimation(reduceMotion ? nil : Theme.stateChange) { openAIRow = openAIRow == id ? nil : id }
    }

    /// Conversations touched lately, from log file modification times only; nil before the first read.
    private var conversations: String? {
        guard let sessions = ai.activity?.sessions.values else { return nil }
        return "최근 대화 · 1시간 \(sessions.reduce(0) { $0 + $1.within1h })개 · 24시간 \(sessions.reduce(0) { $0 + $1.within24h })개"
    }

    private var cleanupModule: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModuleTitle("정리", symbol: "eraser")
            shallowSection
            Divider()
            deepRow
            Divider()
            reliefRow
            Divider()
            trashRow
        }
    }

    /// Every row a curated source vouches for, from each scan whose result is still fresh enough to act on. The two are
    /// judged apart: the AI storage scan the panel reruns on opening must not empty the disk rows while it reads.
    private var shallow: [CleanupCandidate] {
        ((coordinator.isStale ? [] : coordinator.all) + (storage.isStale ? [] : storage.report?.candidates ?? [])).filter(\.isShallow)
    }

    /// The immediate clean-up: one button and no list to confirm, because only caches the rules know come back by
    /// themselves are in it; the executor still checks each one just before deleting. The panel never starts a scan by
    /// itself (a full one takes a minute or two), so an old or missing result asks for one.
    private var shallowSection: some View {
        let items = shallow
        let bytes = items.reduce(Int64(0)) { $0 + $1.bytes }
        // Only the disk scan holds the section up: it is what the button waits for. The AI storage scan the panel starts
        // on opening runs beside it and adds its rows when done; it once replaced the button for a minute or more.
        let scanning = !coordinator.scanning.isEmpty
        let stale = coordinator.isStale
        let status = if scanning {
            "검사하는 중…"
        } else if coordinator.scannedAt == nil {
            "아직 검사하지 않음"
        } else if stale {
            "검사한 지 10분 넘음"
        } else {
            "\(items.count)개 · 검사 " + (coordinator.scannedAt?.formatted(.relative(presentation: .named)) ?? "")
                + (storage.scanning ? " · AI 확인 중" : "")
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("즉시 정리", systemImage: "bolt").font(.body.weight(.medium))
                InfoButton(text: Self.shallowInfo(coordinator.ages))
                Spacer(minLength: 8)
                Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Group {
                if scanning {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if stale {
                    Button { Task { await coordinator.scan() }; Task { await scanIfStale() } } label: {
                        Label(coordinator.scannedAt == nil ? "검사" : "다시 검사", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .glassAction()
                } else {
                    Button { performCleanup(items) } label: {
                        // The label says it deletes at once: there is no list to confirm.
                        Text(items.isEmpty ? "바로 지울 것 없음" : "바로 지우기 · \(bytes.diskText)").frame(maxWidth: .infinity)
                    }
                    .prominentAction()
                    .disabled(items.isEmpty || runner.isBusy || popupShown)
                }
            }
            .controlSize(.large)
        }
    }

    /// The immediate clean-up's ⓘ: what it takes, in the ages picked in Settings.
    static func shallowInfo(_ ages: CleanupAges) -> String {
        """
        다시 만들어지는 파일과 오래된 로그만 확인 없이 지웁니다.
        · \(ages.appCache)일 넘게 안 쓴 앱 캐시 중 규칙이 알아보는 것(앱 · 컨테이너 · Chromium 앱)
        · \(ages.buildCache)일 넘게 안 쓴 Xcode 빌드 캐시
        · \(ages.deviceSupportShallow)일 넘게 안 쓴 기기 지원 파일
        · \(ages.logs)일 넘은 로그
        · AI 도구가 다시 만드는 캐시
        · 내려받기 없이 다시 만들어지는 개발 도구 캐시

        시뮬레이터는 지우지 않습니다. 정기 정리도 같은 범위입니다. 기간은 설정 > 정리 기준에서 바꿉니다.
        """
    }

    /// What only the dashboard offers — rows that need a choice or that no curated source vouches for — and what the
    /// on-device model is doing with them.
    private var deepRow: some View {
        let more = CleanupCandidate.merged(coordinator, storage).filter { $0.isSelectable && !$0.isShallow }
        let bytes = more.reduce(Int64(0)) { $0 + $1.bytes }
        let suggested = more.filter { $0.aiEvidence != nil }.count
        let detail: String = switch coordinator.explorer.phase {
        case .exploring(let done, let total, _): "기기 AI가 살펴보는 중 \(done)/\(total)"
        default:
            if coordinator.scannedAt == nil {
                "디스크 화면에서 하나씩 보고 고릅니다"
            } else if more.isEmpty {
                "더 고를 것 없음"
            } else {
                "\(more.count)개 · \(bytes.diskText)" + (suggested > 0 ? " · 기기 AI 제안 \(suggested)개" : "")
            }
        }
        return ActionRow(symbol: "square.stack.3d.up", title: "골라서 정리", detail: detail) {
            Button("디스크 화면 열기") { openDashboard(.disk) }
                .disabled(popupShown)
        }
    }

    /// Opens the main window on a screen, whether it was open or not.
    private func openDashboard(_ screen: Screen) {
        navigation.requested = screen
        MainWindow.show(using: openWindow)
    }

    /// The Trash, emptied by Finder on request. Its size stays unknown beforehand: macOS keeps the Trash private.
    private var trashRow: some View {
        ActionRow(symbol: "trash", title: "휴지통") {
            Button("비우기…") { withAnimation(reduceMotion ? nil : Theme.morph) { confirmingTrash = true } }
                .disabled(popupShown)
        }
    }

    private var runWording: RunWording {
        switch runKind {
        case .cleanup: .cleanup
        case .simulators: .shutdownSimulators
        case .trash: .emptyTrash
        }
    }

    private func runTotal(_ amount: Double) -> String {
        switch runKind {
        case .cleanup: Int64(amount).diskText
        case .simulators: UInt64(amount).memoryText
        case .trash: "–"
        }
    }

    /// Simulators left booted that nothing uses; the apps you work in are never offered.
    private var reliefRow: some View {
        let idle = (simulators ?? []).filter(\.isIdle)
        let bytes = idle.reduce(UInt64(0)) { $0 + $1.memory }
        let detail = simulators == nil ? "확인하는 중…" : idle.isEmpty ? "쓰지 않는 시뮬레이터 없음" : "쓰지 않는 시뮬레이터 \(idle.count)대 · 약 \(bytes.memoryText)"
        return ActionRow(symbol: "memorychip", title: "메모리", detail: detail) {
            Button("끄기…") { withAnimation(reduceMotion ? nil : Theme.morph) { confirmingSimulators = idle } }
                .disabled(idle.isEmpty || popupShown)
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            // The same hairline as the sheets' footers; it also marks where the modules scroll under.
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .symbolEffect(.bounce, value: loop.lastRun?.id)
                Text(nextRunText).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if loop.isChecking {
                    // While the loop deletes (not while it scans, nor while it waits for a screen's run), its run can be
                    // stopped like one started here.
                    if runner.isRunning, runner.isLoopRun {
                        Button(runner.isStopping ? "멈추는 중…" : "중단") { runner.stop() }
                            .glassAction()
                            .controlSize(.small)
                            .disabled(runner.isStopping)
                    }
                    ProgressView().controlSize(.small)
                }
            }
            .font(.callout)
            HStack(spacing: 8) {
                Button("Macbak 열기") { MainWindow.show(using: openWindow) }
                .glassAction()
                // The panel does not activate the app, so Settings would otherwise open behind other windows.
                Button("설정…") {
                    NSApp.activate()
                    openSettings()
                }
                .glassAction()
                Spacer()
                // The only quit that ends the app while it is in the menu bar; the Dock's and ⌘Q only close windows.
                Button("종료") { QuitPolicy.quit() }
                    .glassAction()
                    .keyboardShortcut("q")
            }
        }
        .padding(.horizontal, 4)
    }

    private var nextRunText: String {
        if loop.isChecking { return "정기 정리 중…" }
        guard let next = loop.nextRun else { return "정기 정리 꺼짐" }
        return "다음 정기 정리 \(next.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
    }

    // MARK: Actions

    private func panelShown(_ shown: Bool) {
        Self.isOpen = shown
        if shown { MenuBarHint.shared.update() }
        guard shown else {
            // A confirmation or picker left open must not wait for the next opening.
            confirmingSimulators = nil
            confirmingTrash = false
            if run?.finished == true { run = nil }
            return
        }
        readScreen()
        system.refreshAll()
        usage.viewAppeared()
        Task { await scanIfStale() }
        Task { await readSimulators() }
    }

    /// The visible height of the screen the panel opened on.
    private func readScreen() {
        guard fixedVisible == nil else { return }
        visible = PanelLayout.visibleHeight(of: window?.screen)
        logWindow()
    }

    /// With `MACBAK_PANEL_VISIBLE_HEIGHT` set: the window's height once it has followed the content, and what made it.
    private func logWindow() {
        guard PanelLayout.override != nil, fixedVisible == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [window, contentHeight, viewport, footerFrame, visible] in
            let line = "panel-window window=\(Int(window?.frame.height ?? -1)) content=\(Int(contentHeight)) viewport=\(Int(viewport))"
                + " footer=\(Int(footerFrame.height)) visible=\(Int(visible)) screen=\(Int(window?.screen?.visibleFrame.height ?? -1))\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    /// Samples AI processes first: a scan without them cannot tell which caches are unused and would mark none ready.
    private func scanIfStale() async {
        await ai.wake()
        if ai.runningToolIDs != nil, storage.isStale { await storage.scan(using: ai) }
    }

    private func dismissPopup() {
        withAnimation(reduceMotion ? nil : Theme.morph) {
            confirmingSimulators = nil
            confirmingTrash = false
        }
    }

    /// Deletes for real through the same executor as the window; the runner drops deleted rows from both lists.
    private func performCleanup(_ items: [CleanupCandidate]) {
        withAnimation(reduceMotion ? nil : Theme.morph) {
            runKind = .cleanup
            run = RunProgress(steps: items.map(\.runStep))
        }
        Task {
            let report = await runner.run(items, shallow: true) { result in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    if !result.outcome.succeeded, let reason = result.outcome.reason { run?.problems[result.id] = reason }
                    run?.done += 1
                }
            }
            withAnimation(reduceMotion ? nil : .smooth) {
                if let refusal = report.refusal {
                    run?.problems = Dictionary(uniqueKeysWithValues: items.map { ($0.id, refusal) })
                    run?.done = items.count
                }
                run?.outcome = report.refusal ?? report.gainText
            }
            system.refreshAll()
        }
    }

    private func readSimulators() async {
        simulators = await Task.detached(priority: .utility) { SimulatorMemory.read() }.value
    }

    private func switchOff(_ chosen: [BootedSimulator]) {
        guard !chosen.isEmpty else { return }
        withAnimation(reduceMotion ? nil : Theme.morph) {
            confirmingSimulators = nil
            runKind = .simulators
            run = RunProgress(steps: chosen.map(\.runStep))
        }
        Task {
            let outcome = await SimulatorShutdown.run(chosen) { id, problem in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    if let problem { run?.problems[id] = problem }
                    run?.done += 1
                }
            }
            withAnimation(reduceMotion ? nil : .smooth) { run?.outcome = outcome }
            system.refreshAll()
            await readSimulators()
        }
    }

    private func emptyTrash() {
        withAnimation(reduceMotion ? nil : Theme.morph) {
            confirmingTrash = false
            runKind = .trash
            run = RunProgress(steps: [RunStep(id: "trash", name: "휴지통", icon: .symbol("trash"), amount: 0, amountText: "–")])
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { TrashEmptier.live().run() }.value
            withAnimation(reduceMotion ? nil : .smooth) {
                if !result.emptied { run?.problems["trash"] = result.message }
                run?.done = 1
                run?.outcome = result.message
            }
            system.refreshAll()
        }
    }

    private func closeRun() {
        withAnimation(reduceMotion ? nil : Theme.morph) { run = nil }
    }
}

/// The last look before acting from the panel: what goes and how much, and what it means.
private struct PanelConfirm: View {
    let title: String
    let note: String
    let info: String
    let rows: [(id: String, name: String, amount: String)]
    let total: String
    let action: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Label(title, systemImage: "checkmark.shield").font(.headline)
                InfoButton(text: info)
            }
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.prefix(5), id: \.id) { row in
                    HStack {
                        Text(row.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(row.amount).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if rows.count > 5 { Text("외 \(rows.count - 5)개").foregroundStyle(.secondary) }
            }
            .font(.callout)
            HStack {
                Text(total).font(.callout.weight(.semibold))
                Spacer()
                Button("취소", action: cancel)
                    .glassAction()
                    .keyboardShortcut(.cancelAction)
                Button(action, role: .destructive, action: confirm)
                    .prominentAction()
                    .tint(.red)
            }
        }
        .padding(18)
    }
}

/// One rounded group on the panel, like a Control Center module.
private struct PanelModule<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.fillQuaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ModuleTitle: View {
    let title: String
    let symbol: String

    init(_ title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// A clean-up on one line: what it is, how much, and the button that plays it.
private struct ActionRow<Action: View>: View {
    let symbol: String
    let title: String
    var detail: String?
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium))
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            action
                .glassAction()
                .controlSize(.small)
        }
    }
}
