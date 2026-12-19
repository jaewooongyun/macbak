import AppKit
import CoreServices
import Darwin
import Foundation
import Observation
import os
import Security

/// One limit window of an account, as the share used.
struct UsageWindow: Equatable, Sendable {
    /// The window's length, as the program states it; nil when it does not, as for the GPT CLI's seat limit.
    let minutes: Int?
    /// Percent used, 0–100, for every window of both programs. The GPT CLI's seat limit (`individualLimit`) comes as
    /// what remains; the parser turns it around so every number means the same.
    let used: Double
    let resetsAt: Date?

    /// "5시간", "주간", "한도".
    var name: String { UsageParser.name(minutes: minutes) }
    /// A day or less, such as 5시간: the window the menu bar shows while no window is near its limit.
    var isShort: Bool { minutes.map { $0 <= 1_440 } ?? false }
    var isNearLimit: Bool { used >= 80 }
    var isAtLimit: Bool { used >= 100 }
}

/// What one read of an account gave.
enum UsageReading: Equatable, Sendable {
    case windows([UsageWindow])
    /// The program answered that no account is signed in.
    case signedOut
    /// The program answered without numbers this time; Claude Code does this while its server is busy.
    case unavailable
    /// None of the source's programs is installed.
    case missing
    /// No answer in time, one of a shape this version does not know, or no installed program signed by the vendor.
    case unreadable
}

// MARK: - Reading

/// Whether a program is code signed by an Apple Developer team, checked in full: every architecture, strictly.
/// - Note: About 0.2 s of CPU for a 200 MB program (measured 2026-12-18), once per read on the reading thread.
enum CodeSignature {
    static func isSigned(_ path: String, team: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString, [],
                                             &requirement) == errSecSuccess
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}

/// Asks a tool's own program for the account's limits, the way its terminal does. The program signs in by itself;
/// Macbak never reads its tokens, keychain items or conversation logs.
/// - Important: Both requests are experimental in their programs. Only known keys are read; any other shape is
///   `.unreadable`, never a guessed number.
enum UsageReader {
    /// - Parameter verify: whether a program, by its real path, is signed by the team; only a program it accepts runs,
    ///   and by that same real path, so a link changed after the check is not followed.
    static func read(_ source: UsageSource, home: String = NSHomeDirectory(),
                     verify: (_ path: String, _ team: String) -> Bool = CodeSignature.isSigned) -> UsageReading {
        let paths = installed(source, home: home)
        guard !paths.isEmpty else { return .missing }
        for path in paths {
            guard let real = PathGuard.realPath(URL(fileURLWithPath: path)), verify(real, source.team) else { continue }
            let (answer, timedOut) = exchange(real, source.dialect, home: home)
            if let answer { return source.dialect.parse(answer) }
            // One that ended without answering leaves it to the next; one that hung would most likely hang again, so the
            // read ends there.
            if timedOut { break }
        }
        return .unreadable
    }

    /// The account's programs present on this Mac, in the catalog's order.
    static func installed(_ source: UsageSource, home: String = NSHomeDirectory()) -> [String] {
        source.executables
            .map { $0.hasPrefix("~/") ? home + "/" + $0.dropFirst(2) : $0 }
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The program's whole environment: the app's PATH and the few names a command-line program expects. Nothing is
    /// inherited, so no value in Macbak's own environment reaches it.
    static func environment(home: String) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        return ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "USER": inherited["USER"] ?? NSUserName(),
                "TMPDIR": inherited["TMPDIR"] ?? NSTemporaryDirectory(), "LANG": "en_US.UTF-8"]
    }

    /// Writes the dialect's requests to the program and returns the first output line that answers them, or nil when the
    /// program ended, ran past `timeout` (then `timedOut`) or wrote more than `maxBytes` first. The program is ended
    /// before this returns: input closed, then SIGTERM, then SIGKILL two seconds later.
    /// - Note: Waits on a thread of its own for the same reason as `Command.run`: a blocked pool thread starves the readers.
    static func exchange(_ executable: String, _ dialect: UsageSource.Dialect, home: String, timeout: Duration = .seconds(20),
                         maxBytes: Int = 4 << 20) -> (answer: [String: Any]?, timedOut: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = dialect.arguments
        process.environment = environment(home: home)
        process.currentDirectoryURL = URL(fileURLWithPath: home)
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return (nil, false) }

        let answer = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let finished = DispatchSemaphore(value: 0)
        let reader = output.fileHandleForReading
        // ponytail: as in `Command.run`, a reader still blocked at the deadline is left behind (a helper the program spawned
        // can hold the output open); it ends when that helper closes it. If it is ever seen, read with `readabilityHandler`
        // and close the handle at the deadline instead.
        Thread {
            var buffer = Data(), total = 0
            while true {
                let chunk = reader.availableData
                total += chunk.count
                if chunk.isEmpty || total > maxBytes { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], dialect.isAnswer(object) {
                        answer.withLock { $0 = line }
                        finished.signal()
                        return
                    }
                }
            }
            finished.signal()
        }.start()

        // A program that already ended must not take the app down with SIGPIPE when the requests arrive.
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? writer.write(contentsOf: Data(dialect.requests.map { $0 + "\n" }.joined().utf8))
        let timedOut = finished.wait(timeout: .now() + timeout.seconds) == .timedOut

        try? writer.close()
        if process.isRunning {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        }
        guard let line = answer.withLock({ $0 }) else { return (nil, timedOut) }
        return (try? JSONSerialization.jsonObject(with: line) as? [String: Any], false)
    }
}

extension UsageSource.Dialect {
    var arguments: [String] {
        switch self {
        // No prompt is sent and nothing is saved: settings, MCP servers and session files stay out.
        case .sdkControl: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                           "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence"]
        // Hooks off: the read is a single question, and no hook a configuration names should run for it.
        case .appServer: ["app-server", "-c", "features.hooks=false"]
        }
    }

    var requests: [String] {
        switch self {
        case .sdkControl: [
            #"{"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}"#,
            #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#,
        ]
        case .appServer: [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"macbak","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":null}"#,
        ]
        }
    }

    func isAnswer(_ object: [String: Any]) -> Bool {
        switch self {
        case .sdkControl: object["type"] as? String == "control_response"
            && (object["response"] as? [String: Any])?["request_id"] as? String == "usage"
        case .appServer: (object["id"] as? NSNumber)?.intValue == 2
        }
    }

    func parse(_ answer: [String: Any]) -> UsageReading {
        switch self {
        case .sdkControl: UsageParser.sdkControl(answer)
        case .appServer: UsageParser.appServer(answer)
        }
    }
}

enum UsageParser {
    /// `response.response.rate_limits.{five_hour, seven_day}.{utilization, resets_at}`; `rate_limits: null` while busy.
    static func sdkControl(_ answer: [String: Any]) -> UsageReading {
        guard let response = answer["response"] as? [String: Any], response["subtype"] as? String == "success",
              let body = response["response"] as? [String: Any] else { return .unreadable }
        if body["rate_limits_available"] as? Bool == false { return .signedOut }
        guard let limits = body["rate_limits"] as? [String: Any] else {
            return body["rate_limits"] is NSNull ? .unavailable : .unreadable
        }
        let windows = [("five_hour", 300), ("seven_day", 10_080)].compactMap { key, minutes -> UsageWindow? in
            guard let window = limits[key] as? [String: Any],
                  let used = number(window["utilization"]) ?? number(window["utilization_precise"])
            else { return nil }
            return UsageWindow(minutes: minutes, used: used, resetsAt: (window["resets_at"] as? String).flatMap(date(iso:)))
        }
        return windows.isEmpty ? .unreadable : .windows(windows)
    }

    /// `result.rateLimits`: `primary` and `secondary` windows for plans with them, `individualLimit` (what remains) for
    /// workspace seats.
    static func appServer(_ answer: [String: Any]) -> UsageReading {
        if let error = answer["error"] as? [String: Any] {
            // Measured 2026-12-08 with no one signed in: -32600 "codex account authentication required to read rate
            // limits" ("chatgpt authentication required …" for an API key). Any other error, such as the server not
            // answering, is not a sign-out and keeps the last numbers.
            return (error["message"] as? String)?.contains("authentication required") == true ? .signedOut : .unreadable
        }
        guard let result = answer["result"] as? [String: Any], let limits = result["rateLimits"] as? [String: Any] else {
            return .unreadable
        }
        var windows: [UsageWindow] = []
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any], let used = number(window["usedPercent"]) else { continue }
            windows.append(UsageWindow(minutes: number(window["windowDurationMins"]).flatMap { Int(exactly: $0) },
                                       used: used, resetsAt: date(epoch: window["resetsAt"])))
        }
        if let limit = limits["individualLimit"] as? [String: Any], let left = number(limit["remainingPercent"]) {
            windows.append(UsageWindow(minutes: nil, used: 100 - left, resetsAt: date(epoch: limit["resetsAt"])))
        }
        return windows.isEmpty ? .unreadable : .windows(windows)
    }

    static func name(minutes: Int?) -> String {
        switch minutes {
        case 300?: "5시간"
        case 10_080?: "주간"
        case let minutes? where minutes >= 1440 && minutes % 1440 == 0: "\(minutes / 1440)일"
        case let minutes? where minutes >= 60: "\(minutes / 60)시간"
        default: "한도"
        }
    }

    /// A JSON number, finite; `true` and `false`, which also arrive as `NSNumber`, are not numbers here.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
            return nil
        }
        return number.doubleValue
    }

    /// Seconds since 1970, up to about the year 5000; past that it is no reset time, not a countdown too long to count.
    static func date(epoch value: Any?) -> Date? {
        guard let seconds = number(value), seconds > 0, seconds < 1e11 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// "2026-12-08T09:29:59.890995+00:00", with or without the fraction.
    static func date(iso text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

// MARK: - When to read

/// When an account is read: while someone looks, while its tool is in use, right after a window resets, on waking,
/// and otherwise every 15 minutes, so the menu bar number is never far behind.
enum UsagePlan {
    /// Between reads while the window or panel shows the numbers, or while the tool is in use on this Mac.
    static let busyGap: TimeInterval = 120
    static let idleGap: TimeInterval = 900
    static let wakeGap: TimeInterval = 30
    /// The least time between two presses of the refresh button.
    static let manualGap: TimeInterval = 30

    /// After `failures` failed reads in a row: 2, 4, 8, 16 minutes, then every 30.
    static func backoff(_ failures: Int) -> TimeInterval {
        failures == 0 ? 0 : min(busyGap * pow(2, Double(failures - 1)), 1800)
    }

    /// - Parameters:
    ///   - lastAttempt: the last read started, whatever it gave.
    ///   - active: the tool's conversation logs changed since then.
    ///   - wokeAt: the Mac woke or was unlocked at this time.
    ///   - resets: the windows' reset times from the last good read.
    /// - Important: A reset counts only between the last attempt and now, so a past reset time cannot trigger a read on
    ///   every check; a failure's wait holds back every automatic reason, the refresh button alone gets through.
    static func isDue(now: Date, lastAttempt: Date?, failures: Int, visible: Bool, active: Bool, wokeAt: Date?, resets: [Date]) -> Bool {
        guard let last = lastAttempt else { return true }
        let age = now.timeIntervalSince(last)
        if age < backoff(failures) { return false }
        if age >= idleGap { return true }
        if (visible || active) && age >= busyGap { return true }
        if let wokeAt, wokeAt > last, age >= wakeGap { return true }
        return resets.contains { $0 > last && $0 <= now }
    }
}

// MARK: - Accounts

/// One account Macbak may ask about, and what it last read.
struct UsageAccount: Identifiable {
    var id: String { tool.id }
    let tool: AITool
    let source: UsageSource
    var isOn: Bool
    /// The windows of the last good read, kept through failed reads so they show faded with their age.
    var windows: [UsageWindow] = []
    var readAt: Date?
    /// Why the latest read gave no numbers; nil when it did, or before any read.
    var problem: UsageReading?
    var isReading = false
    var attemptedAt: Date?
    var failures = 0

    var name: String { source.account }
    /// The shortest window, such as 5시간; the parsers list windows shortest first, and every screen shows it first.
    var main: UsageWindow? { windows.first }
    /// On, and its program is installed.
    var isShown: Bool { isOn && problem != .missing }
    var needsSignIn: Bool { problem == .signedOut }
    /// Numbers from before a failed read.
    var isStale: Bool { problem != nil && !windows.isEmpty }
    /// Reading again numbers older than the steady cadence, as on opening the panel after a while: they show faded.
    var isCatchingUp: Bool {
        isReading && (readAt.map { (attemptedAt ?? .now).timeIntervalSince($0) > UsagePlan.busyGap + 60 } ?? true)
    }
}

/// The usage limits of the accounts the person turned on, read through each tool's own program.
/// - Important: Every account is off by default: reading makes the program contact its company's server.
@MainActor
@Observable
final class AIUsage {
    private(set) var accounts: [UsageAccount]

    @ObservationIgnored private let read: @Sendable (UsageSource) async -> UsageReading
    @ObservationIgnored private let isShown: @MainActor () -> Bool
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let home: String
    @ObservationIgnored private let isInstalled: (UsageSource) -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Accounts whose tool wrote conversation logs since their last read.
    @ObservationIgnored private var active: Set<String> = []
    /// Asleep, screens off or locked: nobody sees the numbers, so nothing is read.
    @ObservationIgnored private var held: Set<String> = []
    @ObservationIgnored private var wokeAt: Date?
    @ObservationIgnored private var watch: FolderWatch?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// - Parameters:
    ///   - defaults: `nil` keeps the switches in memory (snapshots, tests).
    ///   - home: where the tools keep their conversation logs.
    ///   - isShown: whether a window or the panel shows the numbers now.
    ///   - isInstalled: whether the account's program is on this Mac; tests and snapshots give a fixed answer.
    ///   - read: the read itself; tests and snapshots give one that starts no program.
    init(defaults: UserDefaults? = .standard, home: String = NSHomeDirectory(), isShown: @escaping @MainActor () -> Bool = { false },
         isInstalled: ((UsageSource) -> Bool)? = nil,
         read: @escaping @Sendable (UsageSource) async -> UsageReading = { source in
             await Task.detached(priority: .utility) { UsageReader.read(source) }.value
         }) {
        self.defaults = defaults
        self.home = home
        self.isInstalled = isInstalled ?? { !UsageReader.installed($0, home: home).isEmpty }
        self.isShown = isShown
        self.read = read
        accounts = AITool.catalog.compactMap { tool in
            tool.usage.map { UsageAccount(tool: tool, source: $0, isOn: defaults?.bool(forKey: Self.key(tool.id)) ?? false) }
        }
    }

    /// For snapshots: the accounts given readings are on and hold them, applied in order. Reads are held, and the read
    /// itself starts nothing, so no program runs.
    static func fixture(claude: [UsageReading], codex: [UsageReading]) -> AIUsage {
        let usage = AIUsage(defaults: nil, isInstalled: { _ in true }, read: { _ in .unreadable })
        usage.hold("fixture", true)
        for (id, readings) in [("claude-code", claude), ("codex", codex)] where !readings.isEmpty {
            usage.setOn(true, for: id)
            for (index, reading) in readings.enumerated() {
                usage.apply(reading, to: id, at: .now - Double(readings.count - index) * 1_500)
            }
        }
        return usage
    }

    /// Accounts that are on and installed, in catalog order.
    var shown: [UsageAccount] { accounts.filter(\.isShown) }
    /// While every account is off: those whose program is on this Mac, so the screens keep the place the numbers would
    /// take and point to Settings. Empty once any account is on, so a person who chose one is not asked about the other.
    var offered: [UsageAccount] {
        guard !accounts.contains(where: \.isOn) else { return [] }
        return accounts.filter { isInstalled($0.source) }
    }
    /// A shown account being read; one turned off mid-read does not count.
    var isReading: Bool { shown.contains(where: \.isReading) }
    /// The oldest time among the shown numbers, for "n분 전".
    var readAt: Date? { shown.compactMap(\.readAt).min() }
    func canRefresh(now: Date = .now) -> Bool {
        accounts.contains { $0.isOn && !$0.isReading && ($0.attemptedAt.map { now.timeIntervalSince($0) >= UsagePlan.manualGap } ?? true) }
    }
    /// Whether the conversation logs of the accounts on are watched.
    var isWatching: Bool { watch != nil }
    /// The menu bar's one number, the fullest of the first group that has one: windows at 80% or more, so a warning
    /// always names the window it is about; then short windows (5시간), so a limit of weeks does not hold the slot while
    /// it fills; then each account's first window, for a GPT seat on its own.
    var headline: (account: UsageAccount, window: UsageWindow)? {
        typealias Pair = (account: UsageAccount, window: UsageWindow)
        let all: [Pair] = shown.flatMap { account in account.windows.map { (account: account, window: $0) } }
        let fullest = { (pairs: [Pair]) in pairs.max { $0.window.used < $1.window.used } }
        return fullest(all.filter { $0.window.isNearLimit }) ?? fullest(all.filter { $0.window.isShort })
            ?? fullest(shown.compactMap { account in account.main.map { (account: account, window: $0) } })
    }

    func setOn(_ on: Bool, for id: String) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].isOn = on
        defaults?.set(on, forKey: Self.key(id))
        if !on {
            accounts[index].windows = []
            accounts[index].readAt = nil
            accounts[index].problem = nil
            accounts[index].failures = 0
            accounts[index].attemptedAt = nil
        }
        rewatch()
        check()
    }

    func start() {
        guard task == nil else { return }
        observeSleep()
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        rewatch()
    }

    /// For a view that has just come on screen: numbers older than the steady cadence are read now.
    func viewAppeared() { check() }

    /// The refresh button: reads every account that is on, failed or not, unless it was tried in the last 30 seconds.
    /// Like every read, none while asleep or locked.
    func refresh() {
        guard held.isEmpty else { return }
        for account in accounts where account.isOn && !account.isReading {
            if let last = account.attemptedAt, Date.now.timeIntervalSince(last) < UsagePlan.manualGap { continue }
            begin(account.id)
        }
    }

    func check(now: Date = .now) {
        guard held.isEmpty else { return }
        let visible = isShown()
        for account in accounts where account.isOn && !account.isReading {
            let resets = account.windows.compactMap(\.resetsAt)
            if UsagePlan.isDue(now: now, lastAttempt: account.attemptedAt, failures: account.failures, visible: visible,
                               active: active.contains(account.id), wokeAt: wokeAt, resets: resets) {
                begin(account.id)
            }
        }
    }

    private func begin(_ id: String) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].isReading = true
        accounts[index].attemptedAt = .now
        // Logs written while this read runs mark it active again, so one more read follows once the tool goes quiet.
        active.remove(id)
        let source = accounts[index].source
        Task {
            let reading = await read(source)
            apply(reading, to: id)
        }
    }

    func apply(_ reading: UsageReading, to id: String, at date: Date = .now) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].isReading = false
        // Turned off while reading: the answer is dropped with the rest.
        guard accounts[index].isOn else { return }
        if case .windows(let windows) = reading {
            accounts[index].windows = windows
            accounts[index].readAt = date
            accounts[index].problem = nil
            accounts[index].failures = 0
        } else {
            accounts[index].problem = reading
            accounts[index].failures += 1
            // The numbers and their time go together: "로그인 필요" never stands beside an age of numbers now gone.
            if reading == .signedOut || reading == .missing {
                accounts[index].windows = []
                accounts[index].readAt = nil
            }
        }
        // An answer may change what there is to watch: a program removed or installed again, or the log folder made
        // since launch.
        rewatch()
    }

    private static func key(_ id: String) -> String { "aiUsage.\(id)" }

    // MARK: Signals

    /// Watches the conversation logs of the tools whose accounts are on; Macbak's own reads write none there.
    private func rewatch() {
        let roots = accounts.filter(\.isShown).compactMap { account in
            account.tool.sessions.map { (id: account.id, path: home + "/" + $0.root) }
        }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard task != nil, !roots.isEmpty else { watch = nil; return }
        if watch?.paths == roots.map(\.path) { return }
        watch = FolderWatch(paths: roots.map(\.path)) { [weak self] changed in
            for root in roots where changed.contains(where: { $0.hasPrefix(root.path) }) { self?.active.insert(root.id) }
        }
    }

    private func observeSleep() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let holds: [(NotificationCenter, Notification.Name, String, Bool)] = [
            (workspace, NSWorkspace.willSleepNotification, "sleep", true),
            (workspace, NSWorkspace.didWakeNotification, "sleep", false),
            (workspace, NSWorkspace.screensDidSleepNotification, "screens", true),
            (workspace, NSWorkspace.screensDidWakeNotification, "screens", false),
            (distributed, Notification.Name("com.apple.screenIsLocked"), "lock", true),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), "lock", false),
        ]
        for (center, name, reason, on) in holds {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hold(reason, on) }
            }
            observers.append((center, token))
        }
    }

    /// Holds reads back while `reason` (sleep, screens, lock) is on; lifting the last one reads what waking calls for.
    func hold(_ reason: String, _ on: Bool) {
        if on {
            held.insert(reason)
        } else if held.remove(reason) != nil {
            wokeAt = .now
            check()
        }
    }
}

/// Calls back on the main queue when anything changes under `paths`, a few seconds after the last change.
private final class FolderWatch {
    let paths: [String]
    private var stream: FSEventStreamRef?

    private final class Box: @unchecked Sendable {
        let onChange: @MainActor ([String]) -> Void
        init(_ onChange: @escaping @MainActor ([String]) -> Void) { self.onChange = onChange }
    }

    init?(paths: [String], latency: TimeInterval = 5, onChange: @escaping @MainActor ([String]) -> Void) {
        self.paths = paths
        let box = Unmanaged.passRetained(Box(onChange))
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil,
                                           release: { Unmanaged<Box>.fromOpaque($0!).release() }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info else { return }
            let changed = (Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String]) ?? []
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { box.onChange(changed) }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               latency, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else {
            box.release()
            return nil
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
