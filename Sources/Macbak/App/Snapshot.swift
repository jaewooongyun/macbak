import AppKit
import SwiftUI

/// What a view drew, noted by the view itself for a snapshot to check: a picture alone does not say which layout it took.
@MainActor
final class DrawnParts {
    var layout = "none"
    var rows = 0
    var sections: Set<String> = []
}

extension EnvironmentValues {
    @Entry var drawnParts: DrawnParts? = nil
}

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
        let releases = ToolReleases.sample(.ready)
        let looks: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
        // Default size plus the window's minimum and a wide window, to check how layouts respond to width.
        let sizes: [(String, NSSize)] = [("", NSSize(width: 1180, height: 800)), ("-min", NSSize(width: 760, height: 560)), ("-wide", NSSize(width: 1680, height: 1000))]
        var failures = 0
        for (name, look) in looks {
            for screen in Screen.allCases {
                for (suffix, size) in sizes where suffix.isEmpty || name == "light" {
                    let view = ContentView(selection: screen).environment(system).environment(loop).environment(ai).environment(usage).environment(aiStorage)
                        .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news).environment(releases)
                    failures += render(view, size: size, look: look, to: outputDirectory.appendingPathComponent("\(screen.rawValue)-\(name)\(suffix).png"))
                }
                // The clean-up groups sit below the fold; a tall render shows all of them at once.
                if screen == .disk {
                    let view = ContentView(selection: screen).environment(system).environment(loop).environment(ai).environment(usage).environment(aiStorage)
                        .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news).environment(releases)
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
                    .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news).environment(releases)
                failures += render(view, size: size, look: look, to: outputDirectory.appendingPathComponent("\(screen.rawValue)-off-\(name)\(suffix).png"))
            }
            // .zero = size to fit, the way the real menu bar panel sizes itself (a fixed height hid a truncation bug).
            func panel(_ usage: AIUsage, open: String? = nil, updater: AppUpdater = .disabled(reason: "")) -> some View {
                MenuBarPanel(openAIRow: open).environment(system).environment(loop).environment(ai).environment(usage).environment(aiStorage)
                    .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news).environment(updater)
            }
            failures += render(panel(off), size: .zero, look: look, to: outputDirectory.appendingPathComponent("menubar-\(name).png"))
            // Usage on: the AI module turns into a line per window; then the tools row open, and the limit, behind and signed out.
            failures += render(panel(usage), size: .zero, look: look, to: outputDirectory.appendingPathComponent("menubar-usage-\(name).png"))
            // An edition's build: a newer version, one being installed, and one whose install failed; the same in Settings.
            for (file, github) in editionUpdates {
                failures += render(panel(off, updater: .fixture(github)), size: .zero, look: look,
                                   to: outputDirectory.appendingPathComponent("menubar-\(file)-\(name).png"))
                let updates = AppNavigation()
                updates.settingsTab = .updates
                let pane = SettingsView().environment(updates).environment(news).environment(releases).environment(system).environment(MenuBarSettings(defaults: nil))
                    .environment(off).environment(AppUpdater.fixture(github)).environment(CleanupSettings(defaults: nil)).environment(cleanup)
                failures += render(pane, size: .zero, look: look, to: outputDirectory.appendingPathComponent("settings-\(file)-\(name).png"))
            }
            if name == "light" {
                failures += render(panel(usage, open: "activity"), size: .zero, look: look,
                                   to: outputDirectory.appendingPathComponent("menubar-usage-open-light.png"))
                failures += render(panel(limited), size: .zero, look: look,
                                   to: outputDirectory.appendingPathComponent("menubar-usage-limit-light.png"))
            }
            // Rendered from inside the built app, whose bundle would turn a real updater on; this one never starts.
            let updater = AppUpdater.disabled(reason: "미리 보기에서는 업데이트를 확인하지 않습니다.")
            let settings = SettingsView().environment(AppNavigation()).environment(news).environment(releases).environment(system).environment(MenuBarSettings(defaults: nil)).environment(off).environment(updater)
                .environment(CleanupSettings(defaults: nil)).environment(cleanup)
            failures += render(settings, size: .zero, look: look, to: outputDirectory.appendingPathComponent("settings-\(name).png"))
            // Everything on: the widest menu bar item, whose preview once overflowed the settings window.
            let everything = MenuBarSettings(defaults: nil)
            everything.content = MenuBarContent(cpu: true, memory: true, disk: true, ai: true, value: true, graph: true)
            let menuBarPane = AppNavigation()
            menuBarPane.settingsTab = .menuBar
            failures += render(SettingsView().environment(menuBarPane).environment(news).environment(releases).environment(system).environment(everything).environment(usage).environment(updater)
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
            failures += render(HintCatalog(), size: .zero, look: look, to: outputDirectory.appendingPathComponent("hints-\(name).png"))
            failures += render(VitalsExamples(), size: .zero, look: look, to: outputDirectory.appendingPathComponent("vitals-examples-\(name).png"))
        }
        exit(failures == 0 ? 0 : 1)
    }

    /// The sidebar foot at the window's default and minimum heights and at one too short for the card, then the sheets.
    /// Each sidebar picture prints `sidebar-fit <card|dot> ok|FAIL`: ok when the foot sits below the rows and inside
    /// the column. Exits 1 if any picture or check fails.
    static func runSheets(outputDirectory: URL) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        // The notes from the build's bundle, or from the source folder when run from the build directory.
        let bundled = ReleaseNotes.bundled()
        let notes = (bundled.isEmpty ? ReleaseNotes.all(in: URL(fileURLWithPath: "ReleaseNotes")) : bundled).last
        guard let notes else {
            print("no release notes found")
            exit(1)
        }
        let news = ReleaseNews(fixture: notes, showsCard: true)
        // A second of real samples, so the panel has its memory and disk modules and the glyph its numbers.
        let system = SystemMonitor(interval: .milliseconds(200), pressureEvery: 1)
        system.start()
        spin(1)
        system.stop()
        let loop = LoopScheduler(system: system, defaults: nil, cleans: false, scan: { (0, 0) })
        let ai = AIMonitor()
        let usage = AIUsage.fixture(claude: [], codex: [])
        let releases = ToolReleases.sample(.ready)
        let cleanup = CleanupCoordinator(fixture: [:], explorer: CacheExplorer(fixture: .idle), spaceMap: .sample)
        let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent("macbak-snapshot-\(UUID().uuidString)")
        var failures = 0

        // `foot` is the foot shape reported last: ViewThatFits can lay out the card once and then drop it for the dot,
        // and that card's frame stays in `frames` (measured with the 0.11.1 notes at 420).
        final class Parts { var frames: [String: CGRect] = [:]; var foot: String? }
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            // At the window's least height the length of the newest notes decides between the card and the dot.
            for (expected, height) in [(["card"], 800.0), (["card"], 620), (["card", "dot"], 560), (["dot"], 420)] where name == "light" || height == 560 {
                let parts = Parts()
                let view = ContentView(selection: .glance).environment(system).environment(loop).environment(ai).environment(usage)
                    .environment(AIStorage()).environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news)
                    .environment(releases)
                    .environment(\.sidebarFit) { name, frame in
                        parts.frames[name] = frame
                        if ["card", "dot", "plain"].contains(name) { parts.foot = name }
                    }
                failures += render(view, size: NSSize(width: 760, height: height), look: look,
                                   to: outputDirectory.appendingPathComponent("sidebar-\(Int(height))-\(name).png"))
                let kind = parts.foot ?? "none"
                let rows = parts.frames["rows"], foot = parts.frames[kind], column = parts.frames["column"]
                let fits = rows.flatMap { rows in foot.flatMap { foot in column.map { foot.minY >= rows.maxY - 0.5 && foot.maxY <= $0.height + 0.5 } } } ?? false
                let ok = fits && expected.contains(kind)
                if !ok { failures += 1 }
                print("sidebar-fit \(kind) \(ok ? "ok" : "FAIL") 760x\(Int(height)) \(name) rows-bottom=\(Int(rows?.maxY ?? -1)) foot=\(Int(foot?.minY ?? -1))-\(Int(foot?.maxY ?? -1)) column=\(Int(column?.height ?? -1))")
            }

            // The AI updates screen in each of its states, at the size its window would give it.
            for scene in ToolReleases.Sample.allCases {
                let drawn = DrawnParts()
                // The version in use alone is drawn once in each layout.
                let isNarrow = scene == .narrow || (scene == .latest && name == "dark")
                let view = AIUpdatesScreen(isOpen: scene == .narrow).environment(ToolReleases.sample(scene))
                    .environment(\.drawnParts, drawn)
                    .frame(width: isNarrow ? 570 : 970, height: isNarrow ? 760 : 640)
                    .background(Color(nsColor: .windowBackgroundColor))
                let failed = render(view, size: .zero, look: look, to: outputDirectory.appendingPathComponent("ai-updates-\(scene.rawValue)-\(name).png"))
                let ok = failed == 0 && drawn.layout == (isNarrow ? "narrow" : "wide") && (scene != .latest || drawn.rows == 1)
                if !ok { failures += 1 }
                print("ai-updates \(scene.rawValue) \(name) layout=\(drawn.layout) rows=\(drawn.rows) \(ok ? "ok" : "FAIL")")
            }

            // The news sheet: two columns with a skipped version, one column when narrow, a version that only fixed
            // things, and a build without notes. Each gets its own state, since opening the sheet marks the news seen.
            let skipped = ReleaseNotes(version: "0.9.1", title: "", summary: "업데이트 창의 글자가 잘리지 않습니다.", features: [], fixes: [], others: [])
            let fixesOnly = ReleaseNotes(version: "0.10.1", title: "지도의 작은 문제를 고쳤습니다", summary: "", features: [],
                                         fixes: ["좁은 창에서도 지도 칸 이름이 잘리지 않습니다", "다크 모드에서 지도 테두리가 보입니다"], others: [])
            let sheets: [(String, ReleaseNews, CGFloat?)] = [
                ("news", ReleaseNews(fixture: notes, skipped: [skipped], showsCard: true), nil),
                ("news-narrow", ReleaseNews(fixture: notes, skipped: [skipped], showsCard: true), 560),
                ("news-fixes", ReleaseNews(fixture: fixesOnly, showsCard: true), nil),
                ("news-empty", ReleaseNews(fixture: nil, showsCard: false), nil),
            ]
            for (file, state, width) in sheets {
                let sheet = NewsSheet(go: { _ in }, width: width).environment(state).environment(AppNavigation())
                failures += render(sheet, size: .zero, look: look, to: outputDirectory.appendingPathComponent("\(file)-\(name).png"))
            }

            // The issue report: the form signed in with two attachments, one too large, the login code, posting, and
            // the posted issue. Example files only; gh is never run.
            for (file, draft, status, code) in issueFixtures(in: fixtures) {
                let sheet = IssueSheet(repository: "owner/repo", preset: status, presetCode: code, presetWaiting: code != nil)
                    .environment(draft).environment(AppNavigation())
                failures += render(sheet, size: .zero, look: look, to: outputDirectory.appendingPathComponent("\(file)-\(name).png"))
            }
        }
        // The capture bar: waiting with two pictures taken, counting down, a picture just saved, a failure, asking for
        // screen recording, recording, finishing, and a recording just saved.
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let draft = IssueDraft(root: fixtures.appendingPathComponent("bar"))
            for (file, session) in [("capture", CaptureSession.fixture(draft: draft, photos: 2)),
                                    ("capture-countdown", .fixture(draft: draft, photos: 2, countdown: 2)),
                                    ("capture-saved", .fixture(draft: draft, photos: 3, notice: .photo)),
                                    ("capture-error", .fixture(draft: draft, photos: 2, message: "찍지 못했습니다")),
                                    ("capture-permission", .fixture(draft: draft, permission: .ask)),
                                    ("capture-recording", .fixture(draft: draft, recording: (42, 3_400_000))),
                                    ("capture-finishing", .fixture(draft: draft, recording: (42, 3_400_000), finishing: true)),
                                    ("capture-recording-saved", .fixture(draft: draft, photos: 3, recordings: 1, notice: .recording(42)))] {
                failures += render(CaptureBarView(session: session).padding(20), size: .zero, look: look,
                                   to: outputDirectory.appendingPathComponent("\(file)-\(name).png"))
            }
        }
        try? FileManager.default.removeItem(at: fixtures)
        // The menu bar panel laid out for a screen's visible height, two accounts on. Each prints `panel-fit`: ok when the
        // footer is inside the picture and the panel fits the screen less the margin; on 876 closed the modules must not
        // scroll, on 876 open they scroll only when taller than what is left, on 700 they must scroll.
        final class PanelHeights { var content: CGFloat = 0; var viewport: CGFloat = 0; var footer = CGRect.zero; var total: CGFloat = 0 }
        let accounts = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 82, resetsAt: .now + 3_150),
                                                          UsageWindow(minutes: 10_080, used: 41, resetsAt: .now + 266_000)])],
                                       codex: [.windows([UsageWindow(minutes: nil, used: 24, resetsAt: .now + 1_900_000)])])
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (visible, state, file) in [(CGFloat(876), "closed", "menubar-panel"), (876, "open", "menubar-panel-876-open"),
                                          (876, "update", "menubar-panel-876-update"), (700, "scroll", "menubar-panel-700")]
            where name == "light" || state == "closed" {
                let heights = PanelHeights()
                let view = MenuBarPanel(openAIRow: state == "closed" || state == "update" ? nil : "activity", visibleHeight: visible)
                    .environment(system).environment(loop).environment(ai).environment(accounts).environment(AIStorage())
                    .environment(cleanup).environment(CleanupRunner()).environment(AppNavigation()).environment(news)
                    .environment(state == "update" ? AppUpdater.fixture(.fixture(found: "v1.1")) : .disabled(reason: ""))
                    .environment(\.panelFit) { heights.content = $0; heights.viewport = $1; heights.footer = $2; heights.total = $3 }
                failures += render(view, size: .zero, look: look, to: outputDirectory.appendingPathComponent("\(file)-\(name).png"))
                let budget = visible - PanelLayout.margin
                let scrolls = heights.content > heights.viewport + 0.5
                let footerInside = heights.footer.height > 0 && heights.footer.maxY <= heights.total + 0.5
                let shape = switch state {
                case "closed": !scrolls
                case "open", "update": scrolls == (heights.content > PanelLayout.modulesHeight(content: .infinity, visible: visible, footer: heights.footer.height) + 0.5)
                default: scrolls
                }
                let ok = shape && footerInside && heights.total <= budget + 0.5 && heights.content > 0
                if !ok { failures += 1 }
                print("panel-fit \(Int(visible)) \(state) \(ok ? "ok" : "FAIL") \(name) content=\(Int(heights.content)) viewport=\(Int(heights.viewport))"
                      + " footer=\(Int(heights.footer.minY))-\(Int(heights.footer.maxY)) total=\(Int(heights.total)) budget=\(Int(budget)) \(scrolls ? "scrolls" : "fits")")
            }
        }
        // The menu bar pane's glyph warning: none with the default item, a warning with everything on.
        for (expected, content) in [("none", MenuBarContent()), ("warn", MenuBarContent(cpu: true, memory: true, disk: true, ai: true, value: true, graph: true))] {
            let menuBar = MenuBarSettings(defaults: nil)
            menuBar.content = content
            let navigation = AppNavigation()
            navigation.settingsTab = .menuBar
            var reading: (width: CGFloat, warns: Bool)?
            let view = SettingsView().environment(navigation).environment(news).environment(releases).environment(system).environment(menuBar)
                .environment(accounts).environment(AppUpdater.disabled(reason: "")).environment(CleanupSettings(defaults: nil)).environment(cleanup)
                .environment(\.glyphFit) { reading = ($0, $1) }
            failures += render(view, size: .zero, look: .aqua, to: outputDirectory.appendingPathComponent("settings-menuBar-glyph-\(expected)-light.png"))
            let got = reading.map { $0.warns ? "warn" : "none" } ?? "unread"
            if got != expected { failures += 1 }
            print("glyph-wide \(got) \(got == expected ? "ok" : "FAIL") width=\(Int(reading?.width ?? -1)) expected=\(expected)")
        }
        // Settings: every pane in light, and the two new ones in dark too. Updates are off here, so the updates pane
        // shows why. Each pane prints `settings-fit ok|FAIL`: ok when the pane has a viewport inside the fixed window and
        // its content is measured (taller content scrolls).
        final class Heights { var content: CGFloat?; var viewport: CGFloat? }
        let updater = AppUpdater.disabled(reason: "미리 보기에서는 업데이트를 확인하지 않습니다.")
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for tab in SettingsTab.allCases where name == "light" || tab == .menuBar || tab == .updates || tab == .help {
                let navigation = AppNavigation()
                navigation.settingsTab = tab
                let heights = Heights()
                let drawn = DrawnParts()
                let view = SettingsView().environment(navigation).environment(news).environment(releases).environment(system).environment(MenuBarSettings(defaults: nil))
                    .environment(usage).environment(updater).environment(CleanupSettings(defaults: nil)).environment(cleanup)
                    .environment(\.drawnParts, drawn)
                    .environment(\.settingsFit) { reported, content, viewport in
                        guard reported == tab else { return }
                        if let content { heights.content = content }
                        if let viewport { heights.viewport = viewport }
                    }
                failures += render(view, size: .zero, look: look, to: outputDirectory.appendingPathComponent("settings-\(tab.rawValue)-\(name).png"))
                let content = heights.content ?? 0, viewport = heights.viewport ?? 0
                let ok = content > 0 && viewport > 0 && viewport <= SettingsView.size.height
                if !ok { failures += 1 }
                if tab == .general {
                    let isThere = drawn.sections.contains("AI 업데이트")
                    if !isThere { failures += 1 }
                    print("settings-section general AI 업데이트 \(isThere ? "ok" : "FAIL")")
                }
                print("settings-fit \(ok ? "ok" : "FAIL") \(tab.rawValue) \(name) content=\(Int(content)) viewport=\(Int(viewport)) \(content > viewport ? "scrolls" : "fits")")
            }
        }
        exit(failures == 0 ? 0 : 1)
    }

    private static var editionUpdates: [(String, GitHubUpdate)] {
        [("update", .fixture(found: "v1.1")), ("update-busy", .fixture(found: "v1.1", step: .waiting)), ("update-latest", .fixture()),
         ("update-failed", .fixture(found: "v1.1", problem: "설치된 앱을 옮기지 못했습니다. 시스템 설정의 개인정보 보호 및 보안 → 앱 관리에서 이 앱을 허용했는지 확인하십시오."))]
    }

    /// The issue sheet's states, each with a draft of its own.
    private static func issueFixtures(in folder: URL) -> [(String, IssueDraft, GitHubStatus, String?)] {
        let originals = folder.appendingPathComponent("originals")
        try? FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        // A picture that reads as a screen: a sidebar and a few tiles.
        let picture = originals.appendingPathComponent("screen.png")
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(white: 0.96, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 480, height: 320).fill()
            NSColor(white: 0.86, alpha: 1).setFill()
            for rect in [NSRect(x: 16, y: 16, width: 110, height: 288), NSRect(x: 142, y: 220, width: 322, height: 84),
                         NSRect(x: 142, y: 120, width: 154, height: 84), NSRect(x: 310, y: 120, width: 154, height: 84)] {
                NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: picture)
        }
        func sized(_ name: String, _ bytes: UInt64) -> URL {
            let url = originals.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: url) {
                try? handle.truncate(atOffset: bytes)
                try? handle.close()
            }
            return url
        }
        let video = sized("clip.mp4", 2_400_000)
        let tooLarge = sized("long.mov", 12_400_000)
        func draft(_ files: [URL], stage: IssueDraft.Stage = .form) -> IssueDraft {
            let draft = IssueDraft(root: folder.appendingPathComponent("drafts"))
            draft.title = "설정 창 아래가 잘립니다"
            draft.body = "메뉴 막대 칸을 열면 미리 보기 아래가 보이지 않습니다. 창을 늘려도 같습니다."
            for file in files { _ = draft.add(file) }
            draft.stage = stage
            return draft
        }
        let signedIn = GitHubStatus(account: .signedIn("your-account"), supportsAttach: true, canAttach: true)
        let issue = URL(string: "https://github.com/owner/repo/issues/43")!
        return [
            ("issue", draft([picture, video]), signedIn, nil),
            ("issue-oversize", draft([picture, tooLarge]), signedIn, nil),
            // Ten, the most: the list scrolls and the buttons stay below it.
            ("issue-full", draft([picture, video] + Array(repeating: picture, count: 8)), signedIn, nil),
            ("issue-login", draft([picture], stage: .login), GitHubStatus(account: .signedOut), "K7QM-4XPR"),
            ("issue-posting", draft([picture, video], stage: .posting), signedIn, nil),
            ("issue-done", draft([picture, video], stage: .result(.posted(issue))), signedIn, nil),
        ]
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
            ("고른 계정 Claude", MenuBarContent(memory: true, disk: false, ai: true, aiAccount: "claude-code", value: true, graph: false)),
            ("고른 계정 GPT", MenuBarContent(memory: true, disk: false, ai: true, aiAccount: "codex", value: true, graph: false)),
        ]
        /// Drawn from the second fixture: at the limit, and behind.
        private static let limitedRow = "AI 한도 · 오래됨"
        /// 5시간 has room while the GPT seat's limit is used up: only the chosen account's number and warning show.
        private let seatUsedUp = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 28, resetsAt: .now + 6_000),
                                                                    UsageWindow(minutes: 10_080, used: 41, resetsAt: .now + 266_000)])],
                                                 codex: [.windows([UsageWindow(minutes: nil, used: 100, resetsAt: .now + 401_400)])])

        var body: some View {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                ForEach(Self.cases, id: \.0) { title, content in
                    let image = MenuBarGlyph.image(for: content, system: system, usage: title == Self.limitedRow ? limited : content.aiAccount == nil ? usage : seatUsedUp)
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

    /// The hint under the menu bar item in the states it explains, on a desktop of its own shade and on one of the other.
    /// The README shows the second one ("모두").
    private struct HintCatalog: View {
        @Environment(\.colorScheme) private var scheme
        private static let all = MenuBarContent(cpu: true, memory: true, disk: true, ai: true)
        private static let calm = [UsageWindow(minutes: 300, used: 41, resetsAt: .now + 9_000)]
        /// Title, content, pressure, the account's windows and the part under the pointer.
        private static let cases: [(String, MenuBarContent, MemoryPressure, [UsageWindow], Int)] = [
            ("메모리만 (기본)", MenuBarContent(), .normal, calm, 0),
            ("모두", all, .normal, calm, 2),
            ("모두, 숫자 끔", MenuBarContent(cpu: true, memory: true, disk: true, ai: true, value: false), .normal, calm, 3),
            ("모두, 그래프", MenuBarContent(cpu: true, memory: true, disk: true, ai: true, graph: true), .normal, calm, 1),
            ("두 곳이 경고", all, .warning, [UsageWindow(minutes: 300, used: 82, resetsAt: .now + 3_090)], 1),
            ("5시간 한도 끝", all, .normal, [UsageWindow(minutes: 300, used: 100, resetsAt: .now + 6_030)], 3),
            ("주간이 한도에 가까움", all, .normal, [UsageWindow(minutes: 300, used: 28, resetsAt: nil), UsageWindow(minutes: 10_080, used: 85, resetsAt: nil)], 3),
            ("항목 없음", MenuBarContent(memory: false), .normal, calm, 0),
        ]
        var body: some View {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<(Self.cases.count + 1) / 2, id: \.self) { row in
                    GridRow { ForEach(row * 2..<min(row * 2 + 2, Self.cases.count), id: \.self) { strip(Self.cases[$0], isDark: (row % 2 == 1) != (scheme == .dark)) } }
                }
            }
            .padding(12)
        }

        private func strip(_ example: (String, MenuBarContent, MemoryPressure, [UsageWindow], Int), isDark: Bool) -> some View {
            let (title, content, pressure, windows, over) = example
            let usage = AIUsage.fixture(claude: [.windows(windows)], codex: [])
            let gib: UInt64 = 1 << 30
            let memory = MemoryUsage(physical: 48 * gib, app: 20 * gib, wired: 5 * gib, compressed: 5 * gib, cached: 8 * gib, free: 0,
                                     swapUsed: 0, swapTotal: 0, pressure: pressure, pressureShare: 0.3)
            let system = SystemMonitor.fixture(cpu: 0.23, memory: memory,
                                               disk: DiskUsage(name: "Mac", total: 995_000_000_000, available: 528_000_000_000, availableNow: 500_000_000_000))
            let parts = HintPart.all(for: content, memory: system.memory, disk: system.disk, account: usage.menuBarAccount(content.aiAccount))
            let segments = MenuBarGlyph.widths(of: parts.map(\.id), in: content, system: system, usage: usage)
            let image = MenuBarGlyph.image(for: content, system: system, usage: usage)
            return VStack(alignment: .leading, spacing: 0) {
                Image(nsImage: image).renderingMode(.template).padding(.leading, 90).frame(width: 480, height: 30, alignment: .leading)
                    .foregroundStyle(isDark ? .white : .black)
                    .background(isDark ? Color(white: 0.1) : Color(white: 0.93))
                MenuBarHintCard(parts: parts, segments: segments, over: over, within: -82...382, isBarDark: isDark).padding(.leading, 90)
                Spacer(minLength: 0)
                Text(title).font(.caption).foregroundStyle(isDark ? .white : .black).padding(8)
            }
            .frame(width: 480, height: 170, alignment: .topLeading)
            .background(isDark ? Color(red: 0.13, green: 0.17, blue: 0.23) : Color(red: 0.73, green: 0.78, blue: 0.83))
        }
    }

    private static func spin(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
