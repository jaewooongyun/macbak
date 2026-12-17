import AppKit
import SwiftUI

/// Renders each screen offscreen in light and dark so layout and legibility can be checked without a display.
/// - Note: High-contrast appearances render identically to light offscreen, so Increase Contrast is not covered here.
@MainActor
enum SnapshotRunner {
    static func run(outputDirectory: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        // A fast cadence fills the charts with real samples before the first render: a pressure sample on every poll,
        // so the pressure graph spans 12 seconds instead of 30 minutes.
        let system = SystemMonitor(interval: .milliseconds(200), pressureEvery: 1)
        system.start()
        spin(4)
        system.stop()  // freeze values so numbers are not caught mid-transition
        print("pressure samples:", system.pressureHistory.count)

        // In-memory loop with two example runs; the user's real settings and history are not read or written.
        let loop = LoopScheduler(system: system, defaults: nil, cleans: true, scan: { (3, 1_850_000_000) })
        loop.enabled = true
        loop.run(.scheduled, at: Date.now.addingTimeInterval(-86_400))
        spin(0.2)  // one check at a time: the first records before the second starts
        loop.run(.manual)

        // Real AI data: sample processes for a few seconds, then scan storage once and wait for it (read-only).
        let ai = AIMonitor(interval: .milliseconds(300))
        ai.start()
        spin(4)
        let aiStorage = AIStorage()
        let scanStarted = Date.now
        Task { await aiStorage.scan(using: ai) }
        while aiStorage.report == nil, Date.now.timeIntervalSince(scanStarted) < 90 { spin(0.5) }
        ai.stop()
        print("ai storage scan:", aiStorage.report.map { String(format: "%.1fs, %d candidates", $0.duration, $0.candidates.count) } ?? "timed out")
        for candidate in aiStorage.report?.candidates ?? [] {
            print("  \(candidate.verdict.status)\t\(candidate.bytes.diskText)\t\(candidate.id)")
        }
        print("  tools:", ai.tools.map { "\($0.tool.name) p\($0.processes) s\($0.sessions)" }.joined(separator: ", "))

        // Fixture usage: two accounts with fixed numbers, and every account off as on a first start. No program runs.
        // Claude's 5시간 near its limit, its 주간 not; GPT with a seat's one 한도, as measured on 2026-12-08.
        let usage = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 82, resetsAt: .now + 3_150),
                                                       UsageWindow(minutes: 10_080, used: 41, resetsAt: .now + 266_000)])],
                                    codex: [.windows([UsageWindow(minutes: nil, used: 24, resetsAt: .now + 1_900_000)])])
        // At the limit and behind (the last read failed), and signed out.
        let limited = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 100, resetsAt: .now + 6_000),
                                                         UsageWindow(minutes: 10_080, used: 62, resetsAt: .now + 266_000)]),
                                               .unreadable],
                                      codex: [.signedOut])
        let off = AIUsage.fixture(claude: [], codex: [])

        // Fixture candidates: rendering must never scan or touch the real clean-up targets.
        let cleanup = CleanupCoordinator(fixture: [.xcode: CleanupCandidate.samples, .general: CleanupCandidate.generalSamples,
                                                   .leftovers: CleanupCandidate.leftoverSamples],
                                         explorer: CacheExplorer(fixture: .exploring(done: 2, total: 4, current: ".cache/codex-runtimes")),
                                         spaceMap: .sample)

        // No update card: these pictures show the screens as they are on any day.
        let news = ReleaseNews(fixture: nil, showsCard: false)
        let looks: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
        // Default size plus the window's minimum and a wide window, to check how layouts respond to width.
        let sizes: [(String, NSSize)] = [("", NSSize(width: 1180, height: 800)), ("-min", NSSize(width: 760, height: 560)), ("-wide", NSSize(width: 1680, height: 1000))]
        var failures = 0
        for (name, look) in looks {
            for screen in Screen.allCases {
                for (suffix, size) in sizes where suffix.isEmpty || name == "light" {
                    let view = ContentView(selection: screen).environment(system).environment(loop).environment(ai).environment(usage).environment(aiStorage)
                        .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news)
                    failures += render(view, size: size, look: look, to: outputDirectory.appendingPathComponent("\(screen.rawValue)-\(name)\(suffix).png"))
                }
                // The clean-up groups sit below the fold; a tall render shows all of them at once.
                if screen == .disk {
                    let view = ContentView(selection: screen).environment(system).environment(loop).environment(ai).environment(usage).environment(aiStorage)
                        .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news)
                    failures += render(view, size: NSSize(width: 1180, height: 3600), look: look, to: outputDirectory.appendingPathComponent("disk-\(name)-tall.png"))
                    // The narrowest window too, where the folded group's icons must still sit on the list rows' column.
                    if name == "light" {
                        failures += render(view, size: NSSize(width: 760, height: 3600), look: look, to: outputDirectory.appendingPathComponent("disk-light-min-tall.png"))
                    }
                }
            }
            // Every account off, as on a first start: the usage places stay, each with its bar empty and a way to Settings.
            for (screen, suffix, size) in [(Screen.glance, "", NSSize(width: 1180, height: 800)), (.glance, "-min-tall", NSSize(width: 760, height: 1700)),
                                           (.aiActivity, "", NSSize(width: 1180, height: 800))] where suffix.isEmpty || name == "light" {
                let view = ContentView(selection: screen).environment(system).environment(loop).environment(ai).environment(off).environment(aiStorage)
                    .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news)
                failures += render(view, size: size, look: look, to: outputDirectory.appendingPathComponent("\(screen.rawValue)-off-\(name)\(suffix).png"))
            }
            // .zero = size to fit, the way the real menu bar panel sizes itself (a fixed height hid a truncation bug).
            func panel(_ usage: AIUsage, open: String? = nil) -> some View {
                MenuBarPanel(openAIRow: open).environment(system).environment(loop).environment(ai).environment(usage).environment(aiStorage)
                    .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news)
            }
            failures += render(panel(off), size: .zero, look: look, to: outputDirectory.appendingPathComponent("menubar-\(name).png"))
            // Usage on: the AI module turns into a line per window; then the tools row open, and the limit, behind and signed out.
            failures += render(panel(usage), size: .zero, look: look, to: outputDirectory.appendingPathComponent("menubar-usage-\(name).png"))
            if name == "light" {
                failures += render(panel(usage, open: "activity"), size: .zero, look: look,
                                   to: outputDirectory.appendingPathComponent("menubar-usage-open-light.png"))
                failures += render(panel(limited), size: .zero, look: look,
                                   to: outputDirectory.appendingPathComponent("menubar-usage-limit-light.png"))
            }
            // Rendered from inside the built app, whose bundle would turn a real updater on; this one never starts.
            let updater = AppUpdater.disabled(reason: "미리 보기에서는 업데이트를 확인하지 않습니다.")
            let settings = SettingsView().environment(AppNavigation()).environment(news).environment(system).environment(MenuBarSettings(defaults: nil)).environment(off).environment(updater)
                .environment(CleanupSettings(defaults: nil)).environment(cleanup)
            failures += render(settings, size: .zero, look: look, to: outputDirectory.appendingPathComponent("settings-\(name).png"))
            // Everything on: the widest menu bar item, whose preview once overflowed the settings window.
            let everything = MenuBarSettings(defaults: nil)
            everything.content = MenuBarContent(cpu: true, memory: true, disk: true, ai: true, value: true, graph: true)
            let menuBarPane = AppNavigation()
            menuBarPane.settingsTab = .menuBar
            failures += render(SettingsView().environment(menuBarPane).environment(news).environment(system).environment(everything).environment(usage).environment(updater)
                .environment(CleanupSettings(defaults: nil)).environment(cleanup), size: .zero, look: look,
                               to: outputDirectory.appendingPathComponent("settings-all-\(name).png"))
            // A clean-up part way, as the menu bar panel shows it, with its stop button.
            var going = RunProgress(steps: (1...3).map { RunStep(id: "\($0)", name: "app-\($0) (Xcode)", icon: .symbol("hammer"), amount: 4.9e9, amountText: "4.9 GB") })
            going.done = 1
            failures += render(RunPanel(run: going, wording: .cleanup, total: { Int64($0).diskText }, done: {}, stop: {}, width: 312, visibleSteps: 4),
                               size: .zero, look: look, to: outputDirectory.appendingPathComponent("runpanel-stop-\(name).png"))
            // The last look before deleting: every row ticked, the simulator's loss said again under its path.
            failures += render(ConfirmCleanupSheet(items: CleanupCandidate.samples.filter(\.isSelectable), confirm: { true }),
                               size: .zero, look: look, to: outputDirectory.appendingPathComponent("confirm-\(name).png"))
            // The memory map with example programs, at the top and opened into the browser's pages: the real screen shows
            // this Mac's apps, which a picture for others must not.
            let sample = MemoryMap.sample()
            for (opened, suffix) in [(nil as String?, ""), ("app.9000001", "-browser")] {
                let card = MemoryMapCard(apps: sample.apps, simulators: sample.simulators, machines: [], processes: sample.processes,
                                         opened: opened, browsers: ["com.apple.Safari"])
                    .padding(24).frame(width: 1060)
                failures += render(card, size: .zero, look: look, to: outputDirectory.appendingPathComponent("memory-map\(suffix)-\(name).png"))
            }
            failures += render(GlyphCatalog(system: system, usage: usage, limited: limited), size: .zero, look: look, to: outputDirectory.appendingPathComponent("glyphs-\(name).png"))
            failures += render(VitalsExamples(), size: .zero, look: look, to: outputDirectory.appendingPathComponent("vitals-examples-\(name).png"))
        }
        exit(failures == 0 ? 0 : 1)
    }

    /// Returns 1 on failure so callers can count.
    private static func render<V: View>(_ view: V, size: NSSize, look: NSAppearance.Name, to url: URL) -> Int {
        // Offscreen there is no window-server backdrop; vibrant fills blended over transparency come out wrong.
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size == .zero ? host.fittingSize : size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look)
        window.contentView = host
        spin(2)  // let entrance animations settle
        // A view sized from its own measurements (the panel's scrolling modules) settles after the first layout.
        if size == .zero, host.fittingSize != host.frame.size {
            window.setContentSize(host.fittingSize)
            spin(0.5)
        }
        defer { window.close() }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 1 }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else { return 1 }
        print(url.path)
        return 0
    }

    /// The panel's activity row with example samples at the edges, at the width the panel gives it: everything at 100%
    /// under critical pressure, no GPU reading, and no sample yet.
    private struct VitalsExamples: View {
        private static let examples: [(String, VitalSample?, MemoryPressure?)] = [
            ("모두 100%", VitalSample(cpu: 1, gpu: 1, memory: 1), .critical),
            ("GPU 없음", VitalSample(cpu: 0.12, gpu: nil, memory: 0.45), .normal),
            ("샘플 없음", nil, nil),
        ]

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Self.examples, id: \.0) { title, sample, pressure in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.caption).foregroundStyle(.tertiary)
                        HStack(alignment: .center, spacing: 12) {
                            ConcentricVitalRings(sample: sample, pressure: pressure)
                            VitalReadouts(sample: sample, pressure: pressure)
                        }
                        .frame(width: 288, alignment: .leading)
                    }
                }
            }
            .padding(20)
        }
    }

    /// Every menu bar combination on a light and a dark strip, with its width — the menu bar itself cannot be captured.
    private struct GlyphCatalog: View {
        let system: SystemMonitor
        let usage: AIUsage
        let limited: AIUsage

        private static let cases: [(String, MenuBarContent)] = [
            ("CPU 숫자", MenuBarContent(cpu: true, memory: false, disk: false, value: true, graph: false)),
            ("CPU 아이콘만", MenuBarContent(cpu: true, memory: false, disk: false, value: false, graph: false)),
            ("CPU+메모리 숫자", MenuBarContent(cpu: true, memory: true, disk: false, value: true, graph: false)),
            ("메모리 숫자 (기본)", MenuBarContent(memory: true, disk: false, value: true, graph: false)),
            ("메모리 그래프", MenuBarContent(memory: true, disk: false, value: false, graph: true)),
            ("메모리 숫자+그래프", MenuBarContent(memory: true, disk: false, value: true, graph: true)),
            ("디스크 숫자", MenuBarContent(memory: false, disk: true, value: true, graph: false)),
            ("디스크 그래프", MenuBarContent(memory: false, disk: true, value: false, graph: true)),
            ("둘 다 숫자", MenuBarContent(memory: true, disk: true, value: true, graph: false)),
            ("둘 다 숫자+그래프", MenuBarContent(memory: true, disk: true, value: true, graph: true)),
            ("아이콘만", MenuBarContent(memory: true, disk: true, value: false, graph: false)),
            ("항목 없음", MenuBarContent(memory: false, disk: false, value: true, graph: false)),
            ("AI 숫자 (경고)", MenuBarContent(memory: false, disk: false, ai: true, value: true, graph: false)),
            ("AI 아이콘만", MenuBarContent(memory: false, disk: false, ai: true, value: false, graph: false)),
            ("메모리+AI 숫자", MenuBarContent(memory: true, disk: false, ai: true, value: true, graph: false)),
            (limitedRow, MenuBarContent(memory: false, disk: false, ai: true, value: true, graph: false)),
        ]
        /// Drawn from the second fixture: at the limit, and behind.
        private static let limitedRow = "AI 한도 · 오래됨"

        var body: some View {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                ForEach(Self.cases, id: \.0) { title, content in
                    let image = MenuBarGlyph.image(for: content, system: system, usage: title == Self.limitedRow ? limited : usage)
                    GridRow {
                        Text(title).font(.body)
                        strip(image, .light)
                        strip(image, .dark)
                        Text("\(Int(image.size.width.rounded()))pt").font(.body.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
        }

        private func strip(_ image: NSImage, _ scheme: ColorScheme) -> some View {
            Image(nsImage: image)
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(width: 190, height: 24, alignment: .leading)
                .background(.background)
                .environment(\.colorScheme, scheme)
        }
    }

    private static func spin(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
