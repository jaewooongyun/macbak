import Foundation
import Testing
@testable import Macbak

// Answers shaped like the ones measured on 2026-12-08 (Claude Code 2.1.337, Codex 0.173.0); numbers made up.

private func json(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
}

@Test func usageReadsClaudeWindows() {
    let answer = json(#"""
        {"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{
          "subscription_type":"team","rate_limits_available":true,"behaviors":null,"session":{},
          "rate_limits":{"five_hour":{"utilization":9,"utilization_precise":8.9,"resets_at":"2026-12-08T09:29:59.890995+00:00"},
                         "seven_day":{"utilization":23,"utilization_precise":23.4,"resets_at":"2026-12-10T00:00:00+00:00"},
                         "some_codename":{"utilization":1}}}}}
        """#)
    guard case .windows(let windows) = UsageParser.sdkControl(answer) else { Issue.record("no windows"); return }
    #expect(windows.map(\.name) == ["5시간", "주간"])
    #expect(windows.map(\.used) == [9, 23])
    // The fraction of a second is kept, so a reset is not read as a second early.
    #expect(abs((windows[0].resetsAt?.timeIntervalSince1970 ?? 0) - 1_796_722_199.890995) < 0.01)
    #expect(windows[1].resetsAt == Date(timeIntervalSince1970: 1_796_860_800))
}

@Test func usageTellsClaudeStatesApart() {
    let busy = json(#"{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits_available":true,"rate_limits":null}}}"#)
    #expect(UsageParser.sdkControl(busy) == .unavailable)
    let signedOut = json(#"{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits_available":false,"rate_limits":null}}}"#)
    #expect(UsageParser.sdkControl(signedOut) == .signedOut)
    let failed = json(#"{"type":"control_response","response":{"request_id":"usage","subtype":"error","error":"unknown"}}"#)
    #expect(UsageParser.sdkControl(failed) == .unreadable)
    // A shape this version does not know is never turned into a number.
    let renamed = json(#"{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits":{"five_hour":{"used":9}}}}}"#)
    #expect(UsageParser.sdkControl(renamed) == .unreadable)
}

@Test func usageReadsCodexSeatLimitAsUsed() {
    let answer = json(#"""
        {"id":2,"result":{"rateLimits":{"limitId":"codex","planType":"business","primary":null,"secondary":null,
          "individualLimit":{"limit":"x","used":"y","remainingPercent":81,"resetsAt":1798416000}},"rateLimitsByLimitId":{}}}
        """#)
    #expect(UsageParser.appServer(answer) == .windows([UsageWindow(minutes: nil, used: 19, resetsAt: Date(timeIntervalSince1970: 1_798_416_000))]))
}

@Test func usageReadsCodexPlanWindows() {
    let answer = json(#"""
        {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":86,"windowDurationMins":300,"resetsAt":1796700000},
          "secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":null}}}}
        """#)
    #expect(UsageParser.appServer(answer) == .windows([
        UsageWindow(minutes: 300, used: 86, resetsAt: Date(timeIntervalSince1970: 1_796_700_000)),
        UsageWindow(minutes: 10_080, used: 40, resetsAt: nil),
    ]))
    #expect(UsageParser.name(minutes: 1440) == "1일")
    #expect(UsageParser.name(minutes: 120) == "2시간")
    #expect(UsageParser.name(minutes: nil) == "한도")
}

@Test func usageTellsCodexErrorsApart() {
    #expect(UsageParser.appServer(json(#"{"id":2,"error":{"code":-32601,"message":"Method not found"}}"#)) == .unreadable)
    // The answer measured with no one signed in, and one from a server that did not answer: only the first is a sign-out.
    #expect(UsageParser.appServer(json(#"{"id":2,"error":{"code":-32600,"message":"codex account authentication required to read rate limits"}}"#)) == .signedOut)
    #expect(UsageParser.appServer(json(#"{"id":2,"error":{"code":-32603,"message":"failed to fetch codex rate limits: timed out"}}"#)) == .unreadable)
    #expect(UsageParser.appServer(json(#"{"id":2,"result":{"rateLimits":{"primary":null}}}"#)) == .unreadable)
}

// MARK: - Programs

/// A throwaway executable script; the app's PATH (/usr/bin:/bin) is all it gets, as the real ones do.
func usageScript(_ body: String) throws -> String {
    let path = FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString).sh").path
    try ("#!/bin/sh\n" + body).write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
}

/// Stands in for the signature check, which the throwaway scripts here cannot pass.
private func anyProgram(_ path: String, _ team: String) -> Bool { true }

/// Answers the initialize request first, then the usage request, the way Claude Code does.
let claudeLike = #"""
    while read line; do
      case "$line" in
        *'"initialize"'*) echo '{"type":"control_response","response":{"request_id":"init","subtype":"success","response":{}}}' ;;
        *get_usage*) echo '{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":42,"resets_at":"2026-12-08T09:29:59+00:00"}}}}}' ;;
      esac
    done
    """#

@Test func usageAsksTheProgramAndMatchesItsAnswer() throws {
    let path = try usageScript(claudeLike)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let source = UsageSource(account: "T", dialect: .sdkControl, executables: [path], team: "TEAM")
    #expect(UsageReader.read(source, verify: anyProgram) == .windows([UsageWindow(minutes: 300, used: 42, resetsAt: Date(timeIntervalSince1970: 1_796_722_199))]))
}

@Test func usageFallsBackPastAProgramThatCannotRun() throws {
    // Like the npm `codex` script with no node on the app's PATH: it ends at once without answering.
    let broken = try usageScript("exit 127\n")
    let working = try usageScript(claudeLike)
    defer { [broken, working].forEach { try? FileManager.default.removeItem(atPath: $0) } }
    let source = UsageSource(account: "T", dialect: .sdkControl, executables: ["/nonexistent/claude", broken, working], team: "TEAM")
    guard case .windows = UsageReader.read(source, verify: anyProgram) else { Issue.record("did not fall back"); return }
    #expect(UsageReader.read(UsageSource(account: "T", dialect: .sdkControl, executables: ["/nonexistent/claude"], team: "TEAM"),
                             verify: anyProgram) == .missing)
}

@Test func usageEndsAProgramThatNeverAnswers() throws {
    let hung = try usageScript("exec /bin/sleep 30\n")
    defer { try? FileManager.default.removeItem(atPath: hung) }
    let started = Date.now
    let result = UsageReader.exchange(hung, .appServer, home: NSHomeDirectory(), timeout: .milliseconds(500))
    #expect(result.answer == nil)
    #expect(result.timedOut)
    // Returned by the deadline plus the two seconds SIGTERM is given, not after the program's 30.
    #expect(Date.now.timeIntervalSince(started) < 5)
}

@Test func usageGivesTheProgramNoInheritedEnvironment() {
    let environment = UsageReader.environment(home: "/Users/someone")
    #expect(Set(environment.keys) == ["PATH", "HOME", "USER", "TMPDIR", "LANG"])
    #expect(environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
    #expect(environment["HOME"] == "/Users/someone")
}

@Test func usageCatalogTriesNativeProgramsBeforeNodeScripts() throws {
    let sources = AITool.catalog.compactMap(\.usage)
    #expect(sources.map(\.account) == ["Claude", "GPT"])
    #expect(!sources.flatMap(\.executables).contains { $0.contains("/node_modules/.bin/") })
    // Homebrew's `bin/codex` is the cask's program, or npm's node script that exits 127 at once in the app: the native
    // program inside the npm package comes first, so npm installs never wait on the script.
    let codex = try #require(sources.last).executables
    let brew = try #require(codex.firstIndex(of: "/opt/homebrew/bin/codex"))
    #expect(codex.prefix(brew).contains { $0.hasPrefix("/opt/homebrew/lib/node_modules/@openai/codex/") })
}

@Test func usageRejectsNumbersThatAreNotNumbers() throws {
    // `true` arrives as an NSNumber of 1: no window rather than a made-up 1%.
    let flag = json(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":true,"windowDurationMins":300,"resetsAt":1796700000}}}}"#)
    #expect(UsageParser.appServer(flag) == .unreadable)
    // The same answer with a number reads, so the line above is about `true`, not a parse failure.
    let numeric = json(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":1,"windowDurationMins":300,"resetsAt":1796700000}}}}"#)
    #expect(UsageParser.appServer(numeric) == .windows([UsageWindow(minutes: 300, used: 1, resetsAt: Date(timeIntervalSince1970: 1_796_700_000))]))
    // A reset time no clock reaches, and a length no Int holds: the window stays, without either.
    let huge = json(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":1e300,"resetsAt":1e300}}}}"#)
    #expect(UsageParser.appServer(huge) == .windows([UsageWindow(minutes: nil, used: 12, resetsAt: nil)]))
    let claude = json(#"{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits":{"five_hour":{"utilization":false,"resets_at":null}}}}}"#)
    #expect(UsageParser.sdkControl(claude) == .unreadable)
    let claudeNumeric = json(#"{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits":{"five_hour":{"utilization":0,"resets_at":null}}}}}"#)
    #expect(UsageParser.sdkControl(claudeNumeric) == .windows([UsageWindow(minutes: 300, used: 0, resetsAt: nil)]))
}

@Test func usageWindowMarksAndResetTextAtTheirEdges() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func window(_ used: Double, resetIn minutes: Double? = nil) -> UsageWindow {
        UsageWindow(minutes: 300, used: used, resetsAt: minutes.map { now + $0 * 60 })
    }
    #expect(!window(79.9).isNearLimit && window(79.9).symbol == nil)
    #expect(window(80).isNearLimit && !window(80).isAtLimit && window(80).symbol == "exclamationmark.triangle")
    #expect(!window(99.9).isAtLimit)
    #expect(window(100).isAtLimit && window(100).symbol == "exclamationmark.triangle.fill")
    #expect(window(130).fraction == 1 && window(-5).fraction == 0)

    #expect(window(1, resetIn: 0.5).resetText(now: now) == "1분 뒤 리셋")
    #expect(window(1, resetIn: 59).resetText(now: now) == "59분 뒤 리셋")
    #expect(window(1, resetIn: 60).resetText(now: now) == "1시간 뒤 리셋")
    #expect(window(1, resetIn: 190).resetText(now: now) == "3시간 10분 뒤 리셋")
    #expect(window(1, resetIn: 1439).resetText(now: now) == "23시간 59분 뒤 리셋")
    #expect(window(1, resetIn: 1440).resetText(now: now) == "1일 뒤 리셋")
    #expect(window(1, resetIn: 3120).resetText(now: now) == "2일 4시간 뒤 리셋")
    #expect(window(1, resetIn: 0).resetText(now: now) == nil)
    #expect(window(1).resetText(now: now) == nil)

    // The menu bar: the time to reset only once a short window is used up; a longer limit keeps its percent.
    #expect(window(99, resetIn: 100).menuBarText(now: now) == "99%")
    #expect(window(100, resetIn: 100).menuBarText(now: now) == "1:40")
    #expect(window(100, resetIn: -1).menuBarText(now: now) == "100%")
    #expect(window(100).menuBarText(now: now) == "100%")
    #expect(UsageWindow(minutes: 1_440, used: 100, resetsAt: now + 83_100).menuBarText(now: now) == "23:05")
    for minutes in [10_080, nil] {
        #expect(UsageWindow(minutes: minutes, used: 100, resetsAt: now + 399_600).menuBarText(now: now) == "100%")
    }
}
