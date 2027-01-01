import SwiftUI

@main
enum Entry {
    /// `--snapshot <dir>` renders every screen to PNG in light and dark, then exits; `--scan-report` prints a read-only scan;
    /// `--version` prints `<version> (<build>)` from the bundle, which also proves the linked frameworks load;
    /// `--check-release-notes <file>` prints what breaks the release-note format and exits 1, or exits 0;
    /// `--check-managed-list` prints what is wrong with the edition's list of protected software and exits 1, or exits 0;
    /// `--snapshot-sheets <dir>` renders the sidebar foot and the sheets, with a fit line for each, then exits;
    /// `--update-problem <reason>` starts the app as usual and shows why an edition's update did not go in.
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.contains("--version") {
            print(AppUpdater.versionText(Bundle.main.infoDictionary))
        } else if let flag = args.firstIndex(of: "--check-release-notes") {
            exit(checkReleaseNotes(args.indices.contains(flag + 1) ? args[flag + 1] : nil))
        } else if args.contains("--check-managed-list") {
            let problems = ManagedList.problems(info: Bundle.main.infoDictionary ?? [:], resources: Bundle.main.resourceURL)
            print(problems.isEmpty ? "managed list ok" : problems.joined(separator: "\n"))
            exit(problems.isEmpty ? 0 : 1)
        } else if let flag = args.firstIndex(of: "--snapshot-sheets") {
            SnapshotRunner.runSheets(outputDirectory: URL(fileURLWithPath: args.indices.contains(flag + 1) ? args[flag + 1] : "snapshots"))
        } else if let flag = args.firstIndex(of: "--snapshot") {
            let dir = args.indices.contains(flag + 1) ? args[flag + 1] : "snapshots"
            SnapshotRunner.run(outputDirectory: URL(fileURLWithPath: dir))
        } else if args.contains("--scan-report") {
            ScanReport.run()
        } else {
            // Read before the updater starts in `MacbakApp` and sets it: true for anyone updating from 0.10 or
            // earlier, who has no record of the notes they saw.
            ReleaseNews.launchedBefore = UserDefaults.standard.bool(forKey: "SUHasLaunchedBefore")
            if let flag = args.firstIndex(of: "--update-problem"), args.indices.contains(flag + 1) {
                GitHubUpdate.launchProblem = args[flag + 1]
            }
            MacbakApp.main()
        }
    }

    private static func checkReleaseNotes(_ path: String?) -> Int32 {
        guard let path, let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            print("노트 파일을 읽지 못했습니다: \(path ?? "(없음)")")
            return 2
        }
        let problems = ReleaseNotes.problems(in: text)
        problems.forEach { print($0) }
        if problems.isEmpty { print("release notes ok") }
        return problems.isEmpty ? 0 : 1
    }
}

/// Opens the main window from places with no SwiftUI environment, such as the app delegate.
/// - Important: SwiftUI has no API for this, so the action is captured by the first view that appears: the main window,
///   or the menu bar item when the app starts with its window closed.
@MainActor
enum MainWindow {
    static var open: OpenWindowAction?

    /// Whether a window showing live data is on screen: not closed, minimized or fully covered by other windows.
    /// Monitors that only feed the window pause otherwise.
    static var isOnScreen: Bool {
        NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
    }

    /// Opens the main window and brings the app forward. The Dock icon comes back first, so the window opens with the
    /// app's menu bar as well.
    static func show(using open: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        open(id: "main")
        NSApp.activate()
    }

    /// Asks for a sheet and brings the main window forward to show it.
    static func showSheet(_ kind: SheetRequest.Kind, isReturn: Bool = false, navigation: AppNavigation) {
        navigation.requestSheet(kind, isReturn: isReturn)
        if let open { show(using: open) }
    }
}

/// Quitting from the Dock or with ⌘Q leaves Macbak running in the menu bar: its windows close and it leaves the Dock.
/// The panel's '종료' ends it, and so do logout, shutdown, an update and every quit while the menu bar item is hidden.
@MainActor
enum QuitPolicy {
    enum Source: Equatable { case noEvent, dock, other }

    /// Set by the panel's '종료' and by shutdown or logout: the next quit is real.
    static var isConfirmed = false

    static func quit() {
        isConfirmed = true
        NSApp.terminate(nil)
    }

    nonisolated static func intercepts(confirmed: Bool, menuBarShown: Bool, source: Source) -> Bool {
        !confirmed && menuBarShown && source != .other
    }

    /// Measured 2026-12-08: the app menu's Quit (⌘Q) comes with no Apple event; the Dock's '종료' sends `aevt/quit` from
    /// com.apple.dock; a script sends it from a process with no bundle. Logout adds a quit reason. Anything not known is
    /// `.other`, so an unknown source quits. Sparkle's installer helper quits the app to install an update with
    /// `NSRunningApplication.terminate`, an Apple event from its own process, so an update quits too.
    nonisolated static func source(quit: Bool, reason: Bool, sender: String?) -> Source {
        quit && !reason && sender == "com.apple.dock" ? .dock : .other
    }

    nonisolated static func source(of event: NSAppleEventDescriptor?) -> Source {
        guard let event else { return .noEvent }
        let quit = event.eventClass == AEEventClass(kCoreEventClass) && event.eventID == AEEventID(kAEQuitApplication)
        let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
            || event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
            .flatMap { NSRunningApplication(processIdentifier: $0.int32Value)?.bundleIdentifier }
        return source(quit: quit, reason: reason, sender: sender)
    }

    /// In the Dock while a window is open, and always while the menu bar item is hidden, since the Dock is then the only
    /// way back to the app.
    nonisolated static func showsInDock(menuBarShown: Bool, hasWindow: Bool) -> Bool {
        !menuBarShown || hasWindow
    }
}

@MainActor
enum DockIcon {
    static var menuBarShown: () -> Bool = { true }

    /// Open or minimized; a covered window counts, unlike for `MainWindow.isOnScreen`.
    static func counts(_ window: NSWindow) -> Bool {
        (window.isVisible || window.isMiniaturized) && window.styleMask.contains(.titled) && !(window is NSPanel)
    }

    static func update() {
        let shows = QuitPolicy.showsInDock(menuBarShown: menuBarShown(), hasWindow: NSApp.windows.contains(where: counts))
        let policy: NSApplication.ActivationPolicy = shows ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}

/// A screen asked for from outside the main window, as by the menu bar's "골라서 정리". The window takes it and clears
/// it, whether it was already open or opens for it.
@MainActor
@Observable
final class AppNavigation {
    var requested: Screen?
    /// A sheet asked for from anywhere (the sidebar, Settings, the Help menu, the capture bar). The main window shows it
    /// and clears it; see `requestSheet`.
    private(set) var sheet: SheetRequest?
    /// The Settings tab shown; set before opening Settings for a section on one tab.
    var settingsTab = SettingsTab.general

    /// Settings at 일반, where the AI usage accounts are turned on. The menu bar panel does not activate the app, so
    /// Settings would otherwise open behind other windows.
    func openUsageSettings(_ openSettings: OpenSettingsAction) {
        settingsTab = .general
        NSApp.activate()
        openSettings()
    }

    /// Asks the main window for a sheet. A newer request replaces an older one, except that a return to the issue report
    /// from the capture bar is kept over anything else until it is shown or runs out.
    func requestSheet(_ kind: SheetRequest.Kind, isReturn: Bool = false, now: Date = .now) {
        // With the capture bar open the report comes back through the bar, so a recording finishes and joins first.
        if kind == .report, !isReturn, let session = CaptureBar.session {
            session.back()
            return
        }
        if let current = sheet, current.isReturn, !isReturn, current.isLive(at: now) { return }
        sheet = SheetRequest(kind: kind, isReturn: isReturn, expires: now.addingTimeInterval(SheetRequest.lifetime))
    }

    /// Clears the request the caller handled, and only that one: a newer request that came in meanwhile stays.
    func finishSheet(_ id: UUID) {
        if sheet?.id == id { sheet = nil }
    }
}

/// One request for a main-window sheet. It runs out after a minute, so a sheet asked for while the window was busy or
/// closed does not pop up much later.
struct SheetRequest: Equatable {
    enum Kind: String, Identifiable {
        case news, report
        var id: Self { self }
    }

    static let lifetime: TimeInterval = 60
    let id = UUID()
    let kind: Kind
    let isReturn: Bool
    let expires: Date

    func isLive(at now: Date) -> Bool { now < expires }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// - Important: With the menu bar item hidden, SwiftUI otherwise quits the app when the last window closes,
    ///   which silently stops monitoring and the scheduled loop.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            let center = NotificationCenter.default
            _ = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DockIcon.update() }
            }
            // A closing window is still visible; look again once it has gone.
            _ = center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in DockIcon.update() }
            }
            _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification,
                                                                  object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { QuitPolicy.isConfirmed = true }
            }
            // Started with no window, as at login: leaves the Dock once SwiftUI has opened what it restores.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                DockIcon.update()
            }
        }
    }

    /// Quitting from the Dock or with ⌘Q closes the windows instead, and the app leaves the Dock (see `QuitPolicy`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let source = QuitPolicy.source(of: NSAppleEventManager.shared().currentAppleEvent)
            guard QuitPolicy.intercepts(confirmed: QuitPolicy.isConfirmed, menuBarShown: DockIcon.menuBarShown(),
                                        source: source) else { return .terminateNow }
            for window in NSApp.windows where DockIcon.counts(window) { window.close() }
            DockIcon.update()
            return .terminateCancel
        }
    }

    /// A Dock click with no window open brings the main window back; a `Window` scene does not do this by itself.
    /// - Important: Checks the main window itself rather than `hasVisibleWindows`, which can count the menu bar item and
    ///   then leave the app with no window to show.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            if !MainWindow.isOnScreen, let open = MainWindow.open { MainWindow.show(using: open) }
        }
        return true
    }
}

struct MacbakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var system: SystemMonitor
    @State private var loop: LoopScheduler
    @State private var ai: AIMonitor
    @State private var usage: AIUsage
    @State private var aiStorage: AIStorage
    @State private var cleanup: CleanupCoordinator
    @State private var runner: CleanupRunner
    @State private var menuBar: MenuBarSettings
    @State private var picture: MenuBarPicture
    @State private var cleanupSettings: CleanupSettings
    @State private var navigation: AppNavigation
    @State private var updater: AppUpdater
    @State private var releases: ToolReleases
    @State private var news = ReleaseNews(bundle: .main, defaults: .standard)
    /// The issue being written; kept while the app runs, so closing the sheet loses nothing.
    @State private var issueDraft: IssueDraft

    init() {
        // Started here, not in a view, so monitoring and the loop keep running with the window closed.
        // The menu bar panel shows the app list and AI use too, so it counts as a window here.
        // One set of clean-up ages for every scan, the executor (through the saved values), the scheduled loop and the
        // memory screen's idle sessions.
        let cleanupSettings = CleanupSettings()
        let menuBar = MenuBarSettings()
        DockIcon.menuBarShown = { menuBar.isShown }
        menuBar.onShownChange = { DockIcon.update() }
        _menuBar = State(initialValue: menuBar)
        let system = SystemMonitor(isWindowShown: { MainWindow.isOnScreen || MenuBarPanel.isOpen }, ages: { cleanupSettings.ages })
        let ai = AIMonitor(isWindowShown: { MainWindow.isOnScreen || MenuBarPanel.isOpen })
        // Reads only the accounts turned on in Settings, and only when the numbers are seen or may have changed.
        let usage = AIUsage(isShown: { MainWindow.isOnScreen || MenuBarPanel.isOpen })
        let cleanup = CleanupCoordinator(settings: cleanupSettings)
        let storage = AIStorage(settings: cleanupSettings)
        // Both clean-up screens and the loop hand rows to one runner, which checks each against these lists again
        // before deleting, and never overlaps a disk scan. The AI storage scan (most of a minute) is not waited for; it
        // starts no new reading while a run deletes, and drops what was deleted meanwhile when its report lands.
        let runner = CleanupRunner(latest: { id in CleanupCandidate.merged(cleanup, storage).first { $0.id == id } },
                                   settle: { await cleanup.settled() },
                                   forget: { ids in
                                       cleanup.forget(ids)
                                       storage.forget(ids)
                                   })
        cleanup.isDeleting = { [weak runner] in runner?.isRunning ?? false }
        storage.isDeleting = { [weak runner] in runner?.isRunning ?? false }
        // A scheduled run scans for real, lets the on-device model decide the app caches it holds, then deletes the
        // shallow set. With no window or panel open the AI monitor is paused, so AI caches cannot be told unused and
        // stay out — the safe side.
        let loop = LoopScheduler(system: system, cleans: true, scan: {
            await cleanup.scan()
            await cleanup.explored()
            await ai.wake()
            await storage.scan(using: ai)
            guard cleanup.scannedAt != nil,
                  let deleted = await runner.runShallow(CleanupCandidate.merged(cleanup, storage)) else { return nil }
            return (deleted.count, deleted.reduce(0) { $0 + $1.bytes })
        })
        system.start()
        loop.start()
        ai.start()
        usage.start()
        // Asks nobody anything until its screen was opened once.
        let releases = ToolReleases()
        releases.start()
        _releases = State(initialValue: releases)
        let updater = AppUpdater(bundle: .main)
        updater.github?.isCleaning = { runner.isBusy }
        updater.github?.isLoopRunning = { loop.isChecking }
        updater.github?.start()
        _updater = State(initialValue: updater)
        _usage = State(initialValue: usage)
        _picture = State(initialValue: MenuBarPicture(MenuBarHint.Source(system: system, settings: menuBar, usage: usage)))
        _system = State(initialValue: system)
        _loop = State(initialValue: loop)
        _ai = State(initialValue: ai)
        _cleanup = State(initialValue: cleanup)
        _cleanupSettings = State(initialValue: cleanupSettings)
        _aiStorage = State(initialValue: storage)
        _runner = State(initialValue: runner)
        // For measurements: `MACBAK_OPEN_SCREEN=disk` opens the main window on that screen, as the menu bar's link does.
        let navigation = AppNavigation()
        navigation.requested = ProcessInfo.processInfo.environment["MACBAK_OPEN_SCREEN"].flatMap(Screen.init(rawValue:))
        _navigation = State(initialValue: navigation)
        // Attachment copies of drafts not touched for a day, from earlier runs of this app only.
        let draft = IssueDraft()
        _issueDraft = State(initialValue: draft)
        let root = draft.root, keeping = draft.folder
        DispatchQueue.global(qos: .utility).async { IssueDraft.removeExpired(in: root, keeping: keeping) }
    }

    var body: some Scene {
        Window("Macbak", id: "main") {
            ContentView()
                .environment(system)
                .environment(loop)
                .environment(ai)
                .environment(usage)
                .environment(aiStorage)
                .environment(cleanup)
                .environment(runner)
                .environment(navigation)
                .environment(news)
                .environment(issueDraft)
                .environment(releases)
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater, navigation: navigation)
            }
            SidebarCommands()
            CommandGroup(after: .toolbar) {
                Button("새로 고침") { system.refreshAll() }
                    .keyboardShortcut("r")
            }
            CommandGroup(replacing: .help) {
                Button("업데이트 소식…") { MainWindow.showSheet(.news, navigation: navigation) }
                Button("문제 보고…") { MainWindow.showSheet(.report, navigation: navigation) }
            }
        }

        MenuBarExtra(isInserted: Binding(get: { menuBar.isShown }, set: { menuBar.isShown = $0 })) {
            MenuBarPanel()
                .environment(system)
                .environment(loop)
                .environment(ai)
                .environment(usage)
                .environment(aiStorage)
                .environment(cleanup)
                .environment(runner)
                .environment(navigation)
                .environment(updater)
        } label: {
            MenuBarLabel(picture: picture)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(navigation)
                .environment(system)
                .environment(menuBar)
                .environment(usage)
                .environment(updater)
                .environment(cleanupSettings)
                .environment(releases)
                .environment(cleanup)
        }
    }
}

/// A view, not a bare button, so reading `canCheck` in its body keeps the menu item's enabled state current.
private struct CheckForUpdatesButton: View {
    let updater: AppUpdater
    let navigation: AppNavigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("업데이트 확인…") {
            // Sparkle answers in a window of its own; an edition's answer shows in Settings.
            if updater.github != nil {
                navigation.settingsTab = .updates
                openSettings()
            }
            updater.checkNow()
        }
            .disabled(!updater.canCheck)
    }
}
