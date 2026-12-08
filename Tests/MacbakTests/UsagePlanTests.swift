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
    #expect(usage.headline?.window.used == 42)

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
    #expect(usage.headline == nil)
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

/// The menu bar's one number is the 5시간 window, even when the weekly one or a GPT seat's weeks-long limit is fuller; a
/// window from 80% takes its place, with its own name and reset, so a warning never stands beside a number it is not
/// about. A GPT seat on its own shows its one limit.
@MainActor @Test func usageHeadlineIsTheMainWindowUnlessOneIsNearItsLimit() {
    let calm = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 28, resetsAt: nil),
                                                  UsageWindow(minutes: 10_080, used: 41, resetsAt: nil)])],
                               codex: [.windows([UsageWindow(minutes: nil, used: 24, resetsAt: nil)])])
    #expect(calm.headline?.account.name == "Claude")
    #expect(calm.headline?.window.name == "5시간")
    #expect(calm.headline?.window.used == 28)
    #expect(calm.shown.first?.spokenSummary == "5시간 28%, 주간 41%")

    // Measured shape of 2026-12-08: the seat's limit, which resets in weeks, is fuller than the 5시간 window.
    let seatFuller = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 15, resetsAt: nil),
                                                        UsageWindow(minutes: 10_080, used: 25, resetsAt: nil)])],
                                     codex: [.windows([UsageWindow(minutes: nil, used: 60, resetsAt: nil)])])
    #expect(seatFuller.headline?.account.name == "Claude")
    #expect(seatFuller.headline?.window.name == "5시간")
    #expect(seatFuller.headline?.window.used == 15)

    let seatOnly = AIUsage.fixture(claude: [], codex: [.windows([UsageWindow(minutes: nil, used: 24, resetsAt: nil)])])
    #expect(seatOnly.headline?.window.name == "한도")
    #expect(seatOnly.headline?.window.used == 24)

    let week = Date.now + 266_000
    let weekly = AIUsage.fixture(claude: [.windows([UsageWindow(minutes: 300, used: 12, resetsAt: nil),
                                                    UsageWindow(minutes: 10_080, used: 91, resetsAt: week)])],
                                 codex: [.windows([UsageWindow(minutes: nil, used: 60, resetsAt: nil)])])
    #expect(weekly.headline?.window.name == "주간")
    #expect(weekly.headline?.window.used == 91)
    #expect(weekly.headline?.window.resetsAt == week)
}
