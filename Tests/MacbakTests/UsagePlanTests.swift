import AppKit
import Foundation
import os
import Testing
@testable import Macbak

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func due(_ age: TimeInterval, failures: Int = 0, visible: Bool = false, active: Bool = false,
                 wokeAt: Date? = nil, resets: [Date] = []) -> Bool {
    UsagePlan.isDue(now: t0.addingTimeInterval(age), lastAttempt: t0, failures: failures, visible: visible, active: active,
                    wokeAt: wokeAt, resets: resets)
}

@Test func usagePlanReadsOnlyWhenSomethingCallsForIt() {
    #expect(UsagePlan.isDue(now: t0, lastAttempt: nil, failures: 0, visible: false, active: false, wokeAt: nil, resets: []))
    // Nobody looking and the tool idle: only the 15-minute safety read.
    #expect(!due(600))
    #expect(due(900))
    // Shown, or the tool in use on this Mac: every 2 minutes.
    #expect(!due(119, visible: true))
    #expect(due(120, visible: true))
    #expect(due(120, active: true))
    // Waking or unlocking: once, at least 30 seconds after the last read.
    #expect(due(31, wokeAt: t0.addingTimeInterval(10)))
    #expect(!due(29, wokeAt: t0.addingTimeInterval(10)))
    #expect(!due(60, wokeAt: t0.addingTimeInterval(-10)))
}

@Test func usagePlanReadsOnceAfterAResetNotOnEveryCheck() {
    let reset = t0.addingTimeInterval(45)
    #expect(!due(30, resets: [reset]))
    #expect(due(60, resets: [reset]))
    // The next check, with the read just done after the reset: the same past reset time must not read again.
    #expect(!UsagePlan.isDue(now: t0.addingTimeInterval(90), lastAttempt: t0.addingTimeInterval(60), failures: 0, visible: false,
                             active: false, wokeAt: nil, resets: [reset]))
}

@Test func usagePlanWaitsLongerAfterEachFailure() {
    #expect(UsagePlan.backoff(0) == 0)
    #expect(UsagePlan.backoff(1) == 120)
    #expect(UsagePlan.backoff(2) == 240)
    #expect(UsagePlan.backoff(9) == 1800)
    // The wait holds back every automatic reason, the 15-minute one included.
    #expect(!due(200, failures: 2, visible: true))
    #expect(due(240, failures: 2, visible: true))
    #expect(!due(900, failures: 6))
    #expect(due(1800, failures: 6))
}

@Test func usagePlanReadsOnceMoreAfterTheConversationStops() {
    // Read at t0; the last log write lands at t0+60 and nothing after. The mark it left stays until the next read, so
    // the read 2 minutes after t0 still happens with the window and panel closed.
    #expect(!due(90, active: true))
    #expect(due(120, active: true))
}

// MARK: - The accounts

/// Records which accounts were read and answers with `reading`.
private final class FakeReads: Sendable {
    let names = OSAllocatedUnfairLock<[String]>(initialState: [])
    let reading: UsageReading
    init(_ reading: UsageReading) { self.reading = reading }
    var read: @Sendable (UsageSource) async -> UsageReading {
        { [self] source in
            names.withLock { $0.append(source.account) }
            return reading
        }
    }
}

@MainActor
private func settle(_ usage: AIUsage) async {
    for _ in 0..<200 where usage.isReading { await Task.yield() }
}

@MainActor @Test func usageReadsOnlyAccountsTurnedOn() async throws {
    let suite = "usage-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fake = FakeReads(.windows([UsageWindow(minutes: 300, used: 42, resetsAt: nil)]))

    let off = AIUsage(defaults: defaults, read: fake.read)
    off.check()
    await settle(off)
    #expect(fake.names.withLock { $0 }.isEmpty)
    #expect(off.shown.isEmpty)

    // A value other than the default: on for Claude only, as saved by the settings switch.
    defaults.set(true, forKey: "aiUsage.claude-code")
    let usage = AIUsage(defaults: defaults, read: fake.read)
    usage.check()
    await settle(usage)
    #expect(fake.names.withLock { $0 } == ["Claude"])
    #expect(usage.shown.map(\.name) == ["Claude"])
    #expect(usage.menuBarAccount(nil)?.main?.used == 42)

    // Checked again right away: nothing is due, so nothing is read.
    usage.check()
    await settle(usage)
    #expect(fake.names.withLock { $0 }.count == 1)

    // The refresh button skips an account tried in the last 30 seconds.
    usage.refresh()
    await settle(usage)
    #expect(fake.names.withLock { $0 }.count == 1)
}

@MainActor @Test func usageOffersInstalledAccountsOnlyWhileAllAreOff() {
    // Both programs on this Mac and every account off, as on a first start: both keep their place.
    let both = AIUsage(defaults: nil, isInstalled: { _ in true }, read: FakeReads(.unavailable).read)
    both.hold("test", true)
    #expect(both.offered.map(\.name) == ["Claude", "GPT"])
    // Only Claude Code installed: GPT has nothing to read with, so it is not offered.
    let claudeOnly = AIUsage(defaults: nil, isInstalled: { $0.account == "Claude" }, read: FakeReads(.unavailable).read)
    #expect(claudeOnly.offered.map(\.name) == ["Claude"])
    // One account on, even one whose program has since gone: the other is not asked about.
    both.setOn(true, for: "claude-code")
    #expect(both.offered.isEmpty)
    let gone = AIUsage(defaults: nil, isInstalled: { _ in false }, read: FakeReads(.unavailable).read)
    gone.hold("test", true)
    gone.setOn(true, for: "codex")
    #expect(gone.offered.isEmpty)
    // Turned off again: offered once more.
    both.setOn(false, for: "claude-code")
    #expect(both.offered.count == 2)
}

@MainActor @Test func usageReadsNothingWhileLockedThenOnceOnUnlock() async {
    let fake = FakeReads(.windows([UsageWindow(minutes: nil, used: 19, resetsAt: nil)]))
    let usage = AIUsage(defaults: nil, read: fake.read)
    usage.hold("lock", true)
    usage.setOn(true, for: "codex")
    // The button too: a press that lands just as the screen locks starts nothing.
    usage.refresh()
    await settle(usage)
    #expect(fake.names.withLock { $0 }.isEmpty)
    usage.hold("lock", false)
    await settle(usage)
    #expect(fake.names.withLock { $0 } == ["GPT"])
}

@MainActor @Test func usageKeepsOldNumbersFadedThroughAFailure() async {
    let usage = AIUsage(defaults: nil, read: FakeReads(.unavailable).read)
    usage.setOn(true, for: "claude-code")
    await settle(usage)
    usage.apply(.windows([UsageWindow(minutes: 300, used: 86, resetsAt: nil)]), to: "claude-code")
    usage.apply(.unavailable, to: "claude-code")
    let account = usage.accounts[0]
    #expect(account.isStale)
    #expect(account.windows.first?.used == 86)
    #expect(account.failures == 1)

    // Signed out: the old numbers belong to nobody now.
    usage.apply(.signedOut, to: "claude-code")
    #expect(usage.accounts[0].windows.isEmpty)
    #expect(usage.accounts[0].readAt == nil)
    #expect(usage.accounts[0].needsSignIn)

    // Not installed: the account leaves every screen.
    usage.apply(.missing, to: "claude-code")
    #expect(usage.shown.isEmpty)
}

@MainActor @Test func usageDropsAnAnswerThatArrivesAfterTurningOff() async {
    let usage = AIUsage(defaults: nil, read: FakeReads(.unavailable).read)
    usage.setOn(true, for: "codex")
    #expect(usage.isReading)
    usage.setOn(false, for: "codex")
    // Its read still runs, but nothing shown is being read.
    #expect(!usage.isReading)
    usage.apply(.windows([UsageWindow(minutes: nil, used: 19, resetsAt: nil)]), to: "codex")
    await settle(usage)
    #expect(usage.accounts[1].windows.isEmpty)
    #expect(usage.menuBarAccount(nil)?.main == nil)
}

@MainActor @Test func usageWatchesConversationLogsFromLaunch() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("usage-home-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let usage = AIUsage(defaults: nil, home: home.path, read: FakeReads(.unavailable).read)
    // On from an earlier launch: nothing is watched until the loop runs, then the logs are.
    usage.setOn(true, for: "claude-code")
    #expect(!usage.isWatching)
    usage.start()
    #expect(usage.isWatching)

    // Uninstalled, nothing to watch; installed again, watched again.
    usage.apply(.missing, to: "claude-code")
    #expect(!usage.isWatching)
    usage.apply(.windows([UsageWindow(minutes: 300, used: 10, resetsAt: nil)]), to: "claude-code")
    #expect(usage.isWatching)
}

/// The menu bar shows one account: the chosen one, whatever the other's limits, or the first one on. Its number stays the
/// 5시간 window however full a longer one is; the bubble's mark and what VoiceOver reads tell of that.
@MainActor @Test func usageMenuBarShowsTheChosenAccountOnly() {
    let system = SystemMonitor()
    func spoken(_ usage: AIUsage, _ account: String? = nil) -> String {
        MenuBarGlyph.accessibilityText(for: MenuBarContent(memory: false, ai: true, aiAccount: account), system: system, usage: usage)
    }
    func short(_ used: Double) -> UsageWindow { UsageWindow(minutes: 300, used: used, resetsAt: nil) }
    func week(_ used: Double) -> UsageWindow { UsageWindow(minutes: 10_080, used: used, resetsAt: nil) }

    // Seen on 2026-12-23: a used-up GPT seat put "4일" in the 5시간 number's place.
    let seatUsedUp = AIUsage.fixture(claude: [.windows([short(28), week(41)])],
                                     codex: [.windows([UsageWindow(minutes: nil, used: 100, resetsAt: .now + 401_400)])])
    for chosen in [nil, "claude-code", "gone"] {
        #expect(seatUsedUp.menuBarAccount(chosen)?.name == "Claude")
        #expect(seatUsedUp.menuBarAccount(chosen)?.menuBarSymbol == "bubble.left")
        #expect(spoken(seatUsedUp, chosen) == "Macbak, Claude 5시간 28% 사용")
    }
    #expect(seatUsedUp.menuBarAccount("codex")?.main?.menuBarText() == "100%")
    #expect(seatUsedUp.menuBarAccount("codex")?.menuBarSymbol == "exclamationmark.bubble.fill")
    #expect(spoken(seatUsedUp, "codex") == "Macbak, GPT 한도 100% 사용, 한도 끝, 4일 15시간 뒤 리셋")

    // The chosen account turned off: the one still on. Not read yet: no number, never the other account's.
    seatUsedUp.setOn(false, for: "claude-code")
    #expect(seatUsedUp.menuBarAccount("claude-code")?.name == "GPT")
    let signedOut = AIUsage.fixture(claude: [.signedOut], codex: [.windows([UsageWindow(minutes: nil, used: 60, resetsAt: nil)])])
    #expect(signedOut.menuBarAccount(nil)?.name == "Claude" && signedOut.menuBarAccount(nil)?.main == nil)
    #expect(spoken(signedOut) == "Macbak")

    // The account's own longer window: the number stays, the bubble warns, and VoiceOver names both.
    let weekly = AIUsage.fixture(claude: [.windows([short(12), week(91)])], codex: [])
    #expect(weekly.menuBarAccount(nil)?.main?.menuBarText() == "12%")
    #expect(weekly.menuBarAccount(nil)?.menuBarSymbol == "exclamationmark.bubble")
    #expect(spoken(weekly) == "Macbak, Claude 5시간 12% 사용 · Claude 주간 91% 사용, 곧 한도")
    let usedUp = AIUsage.fixture(claude: [.windows([short(100), week(41)])], codex: [])
    #expect(usedUp.menuBarAccount(nil)?.menuBarSymbol == "exclamationmark.bubble.fill")
    #expect(spoken(usedUp) == "Macbak, Claude 5시간 100% 사용, 한도 끝")
}

/// The chosen account is kept between launches; a Mac from before the choice has none.
@MainActor @Test func usageMenuBarAccountIsKept() throws {
    let suite = "macbak-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = MenuBarSettings(defaults: defaults)
    #expect(settings.content.aiAccount == nil)
    settings.content.aiAccount = "codex"
    #expect(MenuBarSettings(defaults: defaults).content.aiAccount == "codex")
}

/// A picture's summed opacity. Not its bytes: the edges of the same text differ slightly from one render to the next.
func ink(_ image: NSImage) throws -> Double {
    let pixels = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    return (0..<pixels.pixelsHigh).reduce(0) { sum, y in
        (0..<pixels.pixelsWide).reduce(sum) { $0 + Double(pixels.colorAt(x: $1, y: y)?.alphaComponent ?? 0) }
    }
}

/// What is drawn follows the chosen account too: its number, and its fading alone.
@MainActor @Test func usageMenuBarDrawsTheChosenAccount() throws {
    let system = SystemMonitor()
    let short = UsageReading.windows([UsageWindow(minutes: 300, used: 28, resetsAt: nil)])
    let seat = UsageReading.windows([UsageWindow(minutes: nil, used: 100, resetsAt: nil)])
    func ink(_ claude: [UsageReading], _ codex: [UsageReading], _ account: String) throws -> Double {
        try MacbakTests.ink(MenuBarGlyph.image(for: MenuBarContent(memory: false, ai: true, aiAccount: account), system: system,
                                               usage: AIUsage.fixture(claude: claude, codex: codex)))
    }
    let claude = try ink([short], [seat], "claude-code")
    #expect(try ink([short], [seat], "codex") > claude * 1.3)
    #expect(try abs(ink([short], [seat, .unreadable], "claude-code") - claude) < claude * 0.01)
    #expect(try ink([short, .unreadable], [seat], "claude-code") < claude * 0.6)

    // The chosen account's program removed: the one still on.
    #expect(AIUsage.fixture(claude: [short, .missing], codex: [seat]).menuBarAccount("claude-code")?.name == "GPT")
}
