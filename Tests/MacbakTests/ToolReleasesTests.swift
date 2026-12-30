import Foundation
import os
import Testing
@testable import Macbak

// Answers shaped like the ones GitHub gave on 2026-12-29, cut down to the keys that are read.

private let day0 = Date(timeIntervalSince1970: 1_798_000_000)

/// A version with notes, or one known by its tag alone.
private func release(_ version: String, minor: Bool = false, notes: String = "- One\n- Two\n- Three", tagOnly: Bool = false) -> ToolRelease {
    ToolRelease(version: version, publishedAt: tagOnly ? nil : day0, isMinor: minor, summary: tagOnly ? .none : .notes(notes))
}

private func history(_ releases: ToolRelease..., seen: String? = nil, previousSeen: String? = nil) -> ToolHistory {
    ToolHistory(releases: releases, seen: seen, previousSeen: previousSeen)
}

private let digest = ReleaseDigest(kind: .command, title: "제목", line: "설명", details: ["세부"], fixes: ["고친 문제"])

/// Waits, at most five seconds, until `condition` holds.
@MainActor
private func eventually(_ what: String, _ condition: () async -> Bool) async {
    let until = ContinuousClock.now + .seconds(5)
    while await !condition() {
        guard ContinuousClock.now < until else {
            Issue.record("never happened: \(what)")
            return
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

/// Long enough for anything that was wrongly started to show.
private func quiet() async { try? await Task.sleep(for: .milliseconds(60)) }

// MARK: - Rules

@Suite struct ToolReleaseRulesTests {
    @Test(arguments: [
        ("2.1.358 (Claude Code)", "2.1.358"), ("codex-cli 0.173.0", "0.173.0"), ("rust-v0.180.0", "0.180.0"), ("v2.1.9", "2.1.9"),
        ("codex-cli 0.180.0-alpha.5.1", nil), ("rust-v0.180.0-alpha.1", nil), ("0.180", nil), ("", nil),
    ] as [(String, String?)])
    func readsOnlyWholeVersions(text: String, version: String?) {
        #expect(ReleaseRules.version(in: text) == version)
    }

    @Test func ordersByNumber() {
        let sorted = ReleaseRules.newestFirst(["0.99.0", "0.180.0", "1.0.0", "0.180.10", "0.180.9"].map { release($0) })
        #expect(sorted.map(\.version) == ["1.0.0", "0.180.10", "0.180.9", "0.180.0", "0.99.0"])
    }

    @Test(arguments: [
        ("## What's changed\n\n- Bug fixes and reliability improvements\n", true), ("- One\n- Two\n", true), ("- One\n- Two\n- Three\n", false),
        ("**Full Changelog**: https://github.com/openai/codex/compare/a...b", true), ("", true),
    ])
    func callsAFewLinesMinor(notes: String, isMinor: Bool) {
        #expect(ReleaseRules.isMinor(notes) == isMinor)
    }

    @Test func countsFixesAsEachToolWritesThem() {
        #expect(ReleaseRules.fixCount("- Added a\n- Fixed b\n- Fixed c\n  - Fixed inside d", of: .claudeCode) == 2)
        let gpt = "## New Features\n\n- Fixed looking feature\n\n## Bug Fixes\n\n- Reopening works\n- Fixed b\n\n## Documentation\n\n- c"
        #expect(ReleaseRules.fixCount(gpt, of: .gptCLI) == 2)
    }

    @Test func leavesOutTheListOfPullRequests() {
        let body = "## New Features\r\n\r\n- a\r\n\r\n## Changelog\r\n\r\n- #1 b\r\n- #2 c"
        #expect(ReleaseRules.notes(body, of: .gptCLI) == "## New Features\n\n- a\n")
        #expect(ReleaseRules.notes(body, of: .claudeCode).contains("#2 c"))
    }

    @Test func startsThePathAtTheInstalledVersion() {
        let path = ReleasePath(history(release("0.4.0"), release("0.3.1", minor: true, tagOnly: true), release("0.3.0"), release("0.2.0"), release("0.1.0"),
                                       previousSeen: "0.3.0"), installed: "0.2.0")
        #expect(path.start == .installed("0.2.0"))
        #expect(path.rows == [.release(release("0.4.0")), .minors(count: 1, newest: "0.3.1"), .release(release("0.3.0")),
                              .start(.installed("0.2.0"), release("0.2.0"))])
        #expect(path.choices.map(\.version) == ["0.4.0", "0.3.0", "0.2.0"])
        #expect(!path.isUpToDate)
    }

    @Test func startsAtTheVersionSeenBeforeWhenUpToDate() {
        let all = history(release("0.4.0"), release("0.3.0"), release("0.2.0"), previousSeen: "0.3.0")
        for installed in ["0.4.0", "0.5.0"] {
            let path = ReleasePath(all, installed: installed)
            // The one seen before is a mark, not something to read again.
            #expect(path.rows == [.release(release("0.4.0")), .start(.seen("0.3.0"), nil)])
            #expect(path.isUpToDate)
        }
        // A pre-release has no version to compare, so it is as good as unknown.
        let unknown = ReleasePath(all, installed: ReleaseRules.version(in: "codex-cli 0.3.0-alpha.1"))
        #expect(unknown.start == nil && unknown.stops.count == 3)
        #expect(!unknown.isUpToDate)
    }

    @Test func showsTheVersionInUseAloneOnAFirstVisitWhenUpToDate() {
        let path = ReleasePath(history(release("0.4.0"), release("0.3.0")), installed: "0.4.0")
        #expect(path.rows == [.start(.installed("0.4.0"), release("0.4.0"))])
        #expect(path.selected?.version == "0.4.0" && path.isUpToDate)
        // Small, it is shown all the same; one GitHub does not list yet is a number alone.
        let small = ReleasePath(history(release("0.4.1", minor: true), release("0.4.0")), installed: "0.4.1")
        #expect(small.rows == [.start(.installed("0.4.1"), release("0.4.1", minor: true))])
        #expect(small.selected?.version == "0.4.1" && small.isUpToDate)
        #expect(ReleasePath(history(release("0.4.0")), installed: "0.5.0").rows == [.start(.installed("0.5.0"), nil)])
        // GitHub names a newer one that the list lacks: not the newest, whatever the list says.
        var late = history(release("0.4.0"))
        late.latestTag = "v0.5.0"
        #expect(!ReleasePath(late, installed: "0.4.0").isUpToDate && ReleasePath(late, installed: "0.5.0").isUpToDate)
        // No list yet, no path either.
        #expect(ReleasePath(ToolHistory(), installed: "0.4.0").rows.isEmpty)
    }

    @Test func showsTheNewestInUseHoweverSmall() {
        func path(_ installed: String, tagOnly: Bool = false) -> ReleasePath {
            ReleasePath(history(release("0.4.2", minor: true, tagOnly: tagOnly), release("0.4.1", minor: true), release("0.4.0"), release("0.3.0"), previousSeen: "0.3.0"),
                        installed: installed)
        }
        let inUse = path("0.4.2")
        #expect(inUse.rows == [.release(release("0.4.2", minor: true)), .minors(count: 1, newest: "0.4.1"), .release(release("0.4.0")), .start(.seen("0.3.0"), nil)])
        #expect(inUse.selected?.version == "0.4.2")
        // Not in use yet, or without a text, it is counted like the others.
        #expect(path("0.3.0").rows.first == .minors(count: 2, newest: "0.4.2") && path("0.3.0").selected?.version == "0.4.0")
        #expect(path("0.4.2", tagOnly: true).rows.first == .minors(count: 2, newest: "0.4.2") && path("0.4.2", tagOnly: true).selected?.version == "0.4.0")
    }

    @Test func showsFiveWithNothingToStartFrom() {
        // However long ago the person last looked.
        let all = ToolHistory(releases: (1...8).reversed().map { release("0.\($0).0") } + [release("0.0.9", minor: true)], previousSeen: "0.1.0")
        let path = ReleasePath(all, installed: nil)
        #expect(path.start == nil && !path.isUpToDate)
        #expect(path.rows == ["0.8.0", "0.7.0", "0.6.0", "0.5.0", "0.4.0"].map { .release(release($0)) })
    }

    @Test func endsAtAnInstalledVersionItHasNoTextFor() {
        // Older than everything kept, and one known by its tag alone: a number and nothing to choose.
        #expect(ReleasePath(history(release("0.4.0"), release("0.3.0")), installed: "0.1.0").rows.last == .start(.installed("0.1.0"), nil))
        let patched = ReleasePath(history(release("0.4.0"), release("0.3.1", minor: true, tagOnly: true), release("0.3.0")), installed: "0.3.1")
        #expect(patched.rows == [.release(release("0.4.0")), .start(.installed("0.3.1"), nil)])
    }

    @Test func putsSmallVersionsInARowTogether() {
        let path = ReleasePath(history(release("0.4.2", minor: true), release("0.4.1", minor: true), release("0.4.0"), release("0.3.1", minor: true)), installed: "0.3.0")
        #expect(path.rows == [.minors(count: 2, newest: "0.4.2"), .release(release("0.4.0")), .minors(count: 1, newest: "0.3.1"), .start(.installed("0.3.0"), nil)])
        #expect(path.newest == "0.4.2")
        #expect(Set(path.rows.map(\.id)).count == path.rows.count)
    }

    @Test func aFeatureVersionWithoutItsTextYetIsNotShown() {
        #expect(ReleasePath(history(release("0.4.0", tagOnly: true), release("0.3.0")), installed: "0.2.0").stops.map(\.version) == ["0.3.0"])
    }

    @Test func movesTheSeenVersionOnceAVisit() {
        var all = history(release("0.2.0"))
        all.markSeen(visitStart: nil)
        #expect(all.seen == "0.2.0" && all.previousSeen == nil)

        // The next visit finds one more, and another arrives while it is open: the path still starts at 0.2.0.
        for newest in ["0.3.0", "0.4.0"] {
            all.releases.insert(release(newest), at: 0)
            all.markSeen(visitStart: "0.2.0")
        }
        #expect(all.seen == "0.4.0" && all.previousSeen == "0.2.0")

        // Coming back with nothing new leaves it there.
        all.markSeen(visitStart: "0.4.0")
        #expect(all.previousSeen == "0.2.0")
    }

    @Test func aVersionWhoseTextIsStillToComeWasNotSeen() {
        var all = history(release("0.3.1", minor: true, tagOnly: true), release("0.3.0", tagOnly: true), release("0.2.0"))
        all.markSeen(visitStart: nil)
        #expect(all.seen == "0.2.0")
        all.releases[1] = release("0.3.0")
        #expect(ReleaseRules.newCount(all, installed: "0.1.0") == 1)
    }

    @Test func showsTheChosenVersionOrTheNewestWithFeatures() {
        let all = history(release("0.4.1", minor: true), release("0.4.0"), release("0.3.1", minor: true), release("0.3.0"))
        func selected(_ installed: String, _ chosen: String?) -> String? { ReleasePath(all, installed: installed, chosen: chosen).selected?.version }
        #expect(selected("0.3.0", nil) == "0.4.0" && selected("0.3.0", "0.3.0") == "0.3.0" && selected("0.3.0", "0.2.0") == "0.4.0")
        // Installed and small: it can be chosen, but never stands there on its own.
        let small = history(release("0.4.2", minor: true), release("0.4.1", minor: true))
        #expect(ReleasePath(small, installed: "0.4.1").selected == nil)
        #expect(ReleasePath(small, installed: "0.4.1", chosen: "0.4.1").selected?.version == "0.4.1")
    }

    @Test func isCompleteOnlyWithTheLatestAndEveryText() {
        func isComplete(_ tag: String?, _ releases: ToolRelease...) -> Bool { ToolHistory(releases: releases, latestTag: tag).isComplete }
        #expect(isComplete("v0.2.0", release("0.2.0"), release("0.1.1", minor: true, tagOnly: true)))
        #expect(isComplete("nightly", release("0.2.0")))
        #expect(!isComplete("v0.2.0", release("0.2.0"), release("0.1.0", tagOnly: true)))
        #expect(!isComplete("v0.3.0", release("0.2.0")))
        // The latest needs its text even when small, unless there was none.
        #expect(!isComplete("v0.2.1", release("0.2.1", minor: true, tagOnly: true), release("0.2.0")))
        #expect(ToolHistory(releases: [release("0.2.1", minor: true, tagOnly: true), release("0.2.0")], latestTag: "v0.2.1", absent: ["0.2.1"]).isComplete)
        #expect(!isComplete("v0.3.0"))
    }

    @Test func countsWhatIsNewerThanBothInstalledAndSeen() {
        let all = [release("0.5.0"), release("0.4.1", minor: true), release("0.4.0"), release("0.3.0"), release("0.2.0")]
        func count(_ installed: String?, _ seen: String?) -> Int { ReleaseRules.newCount(ToolHistory(releases: all, seen: seen), installed: installed) }
        #expect(count("0.2.0", nil) == 3)
        #expect(count("0.2.0", "0.4.0") == 1)
        #expect(count("0.4.0", "0.2.0") == 1)
        #expect(count(nil, "0.3.0") == 2)
        #expect(count("0.5.0", "0.2.0") == 0)
        #expect(count(nil, nil) == 0)
    }

    @Test func asksAgainAfterTheGapAndNotAfterAClockWasSetBack() {
        func isDue(checked: TimeInterval?, tried: TimeInterval?) -> Bool {
            ToolHistory(checkedAt: checked.map { day0 - $0 }, triedAt: tried.map { day0 - $0 }).isDue(gap: 86_400, now: day0)
        }
        #expect(isDue(checked: nil, tried: nil))
        #expect(!isDue(checked: 86_399, tried: 86_399))
        #expect(isDue(checked: 86_400, tried: 86_400))
        #expect(!isDue(checked: 90_000, tried: 3_599))
        #expect(isDue(checked: 90_000, tried: 3_600))
        #expect(isDue(checked: -60, tried: -60))
    }

    @Test(arguments: [(599, .narrow), (600, .wide(list: 232)), (789, .wide(list: 232)), (790, .wide(list: 272))] as [(CGFloat, UpdatesLayout)])
    func changesLayoutAtItsWidths(width: CGFloat, layout: UpdatesLayout) {
        #expect(UpdatesLayout.fitting(width) == layout)
    }

    @Test func shortensOnlyTheSidebarNames() {
        #expect(Screen.sections.first { $0.title == "AI" }?.screens.map(\.sidebarTitle) == ["활동", "저장 공간", "업데이트"])
        #expect(Screen.sections.first { $0.title == "AI" }?.screens.map(\.title) == ["AI 활동", "AI 저장 공간", "AI 업데이트"])
        #expect([Screen.glance, .disk, .memory, .loop].allSatisfy { $0.sidebarTitle == $0.title })
        // The glance screen stands above the sections; every other one is in them.
        #expect(Set([.glance] + Screen.sections.flatMap(\.screens)) == Set(Screen.allCases))
    }

    @Test func buildsAddressesFromTheVersion() {
        #expect(ReleaseTool.gptCLI.page(of: "0.180.0").absoluteString == "https://github.com/openai/codex/releases/tag/rust-v0.180.0")
        #expect(ReleaseTool.claudeCode.page(of: "2.1.358").absoluteString == "https://github.com/anthropics/claude-code/releases/tag/v2.1.358")
        #expect(ReleaseTool.allCases.allSatisfy { $0.source != nil })
    }
}

// MARK: - GitHub

/// GitHub as the tests need it: what each address answers, and what was asked.
private final class Hub: Sendable {
    struct State {
        var latest: [String: String] = [:]
        var bodies: [String: String] = [:]
        var status: [String: Int] = [:]
        var asked: [String] = []
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    var feed: ReleaseFeed {
        ReleaseFeed { [state] request in
            let url = request.url!, key = url.absoluteString.replacing("https://", with: "")
            let (status, location, body) = state.withLock { state -> (Int, String?, String?) in
                state.asked.append("\(request.httpMethod ?? "GET") \(key)")
                if let location = state.latest[key] { return (302, location, nil) }
                return (state.status[key] ?? (state.bodies[key] == nil ? 404 : 200), nil, state.bodies[key])
            }
            if status == 0 { throw URLError(.notConnectedToInternet) }
            let headers = location.map { ["Location": $0] } ?? [:]
            return (Data((body ?? "").utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    /// What was asked since the last look.
    func asked() -> [String] {
        state.withLock { state in
            defer { state.asked = [] }
            return state.asked
        }
    }

    func setLatest(_ tool: ReleaseTool, _ tag: String) {
        state.withLock { $0.latest["github.com/\(tool.repository)/releases/latest"] = "https://github.com/\(tool.repository)/releases/tag/\(tag)" }
    }

    /// The tags, and a text for every one of them unless it is `without` one.
    func setGPT(_ versions: [String], without: Set<String> = [], empty: Set<String> = []) {
        let api = "api.github.com/repos/openai/codex/"
        state.withLock { state in
            state.bodies = state.bodies.filter { !$0.key.hasPrefix(api) }
            let refs = versions.flatMap { [$0, $0 + "-alpha.1"] }.map { #"{"ref":"refs/tags/rust-v\#($0)","url":"x"}"# }
            state.bodies[api + "git/matching-refs/tags/rust-v"] = "[\(refs.joined(separator: ","))]"
            for version in versions where !without.contains(version) {
                let body = empty.contains(version) ? "" : #"\n## New Features\n\n- a\n- b\n- c\n\n## Bug Fixes\n\n- d\n\n## Changelog\n\n- #1 e"#
                state.bodies[api + "releases/tags/rust-v" + version] =
                    #"{"tag_name":"rust-v\#(version)","published_at":"2026-12-23T01:02:03Z","body":"\#(body)"}"#
            }
        }
    }

    func setClaude(_ versions: [String], empty: Set<String> = []) {
        let releases = versions.map { version in
            let body = empty.contains(version) ? "" : #"- a\n- Fixed b\n- c"#
            return #"{"tag_name":"v\#(version)","published_at":"2026-12-23T01:02:03Z","body":"\#(body)"}"#
        }
        state.withLock { $0.bodies["api.github.com/repos/anthropics/claude-code/releases?per_page=30"] = "[\(releases.joined(separator: ","))]" }
    }
}

/// Answers every request with a redirect, and keeps what was asked.
private final class RedirectingProtocol: URLProtocol, @unchecked Sendable {
    static let seen = OSAllocatedUnfairLock(initialState: [URLRequest]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.seen.withLock { $0.append(request) }
        let target = URL(string: "https://github.com/openai/codex/releases/tag/rust-v0.180.0")!
        let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ReleaseFeedTests {
    private func gpt(_ numbers: ClosedRange<Int>) -> [String] { numbers.map { "0.\($0).0" } }

    /// One check, added to what was known.
    private func checked(_ hub: Hub, _ tool: ReleaseTool, _ known: ToolHistory) async throws -> ToolHistory {
        var known = known
        known.merge(try await hub.feed.check(tool, known: known), at: day0)
        return known
    }

    @Test func asksNothingMoreWhileTheTagIsTheSame() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.180.0")
        let known = ToolHistory(releases: [release("0.180.0")], latestTag: "rust-v0.180.0")
        let answer = try await hub.feed.check(.gptCLI, known: known)
        #expect(answer.releases == nil)
        #expect(hub.asked() == ["HEAD github.com/openai/codex/releases/latest"])
        #expect(try await checked(hub, .gptCLI, known).releases == known.releases)
    }

    @Test func readsClaudeCodeFromOneList() async throws {
        let hub = Hub()
        hub.setLatest(.claudeCode, "v2.1.10")
        // In the order GitHub made them, which need not be the order of the numbers.
        hub.setClaude(["2.1.9", "2.1.10", "2.1.8"])
        let known = try await checked(hub, .claudeCode, ToolHistory())
        #expect(known.releases.map(\.version) == ["2.1.10", "2.1.9", "2.1.8"])
        #expect(known.releases.allSatisfy { $0.isReadable && $0.fixCount == 1 && !$0.isMinor })
        #expect(known.isComplete && known.checkedAt == day0)
        #expect(hub.asked().count == 2)
    }

    @Test func looksAgainWhenTheListLagsBehindTheTag() async throws {
        let hub = Hub()
        hub.setLatest(.claudeCode, "v2.1.11")
        hub.setClaude(["2.1.10"])
        let first = try await checked(hub, .claudeCode, ToolHistory())
        #expect(!first.isComplete)
        hub.setClaude(["2.1.11", "2.1.10"])
        #expect(try await checked(hub, .claudeCode, first).releases.map(\.version) == ["2.1.11", "2.1.10"])
    }

    @Test func looksAgainWhenTheTagsLagBehindTheLatest() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.102.0")
        hub.setGPT(gpt(101...101))
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.releases.map(\.version) == ["0.101.0"] && !first.isComplete)
        hub.setGPT(gpt(101...102))
        let second = try await checked(hub, .gptCLI, first)
        #expect(second.releases.filter(\.isReadable).map(\.version) == ["0.102.0", "0.101.0"] && second.isComplete)
    }

    @Test func carriesOnWithTheTextsItHadNoRoomFor() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.111.0")
        hub.setGPT(gpt(101...111) + ["0.110.1"])
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.releases.count == 12)
        #expect(first.releases.filter(\.isReadable).map(\.version) == gpt(102...111).reversed())
        #expect(first.releases.first { $0.version == "0.110.1" }?.isMinor == true)
        #expect(!first.isComplete)
        #expect(hub.asked().count == 2 + ReleaseFeed.notesPerCheck)

        let second = try await checked(hub, .gptCLI, first)
        #expect(second.isComplete)
        #expect(second.releases.filter(\.isReadable).count == 11)
        #expect(hub.asked().suffix(1) == ["GET api.github.com/repos/openai/codex/releases/tags/rust-v0.101.0"])
    }

    @Test func leavesOutThePullRequestsAndCountsFixes() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.1.0")
        hub.setGPT(["0.1.0"])
        let only = try #require(try await checked(hub, .gptCLI, ToolHistory()).releases.first)
        #expect(only.fixCount == 1)
        guard case .notes(let notes) = only.summary else { Issue.record("no notes"); return }
        #expect(!notes.contains("#1 e"))
    }

    @Test func findsATextThatWasMissingBefore() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.103.0")
        hub.setGPT(gpt(101...103), without: ["0.103.0"])
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.absent == ["0.103.0"] && !first.isComplete)
        #expect(first.releases.filter(\.isReadable).map(\.version) == ["0.102.0", "0.101.0"])
        hub.setGPT(gpt(101...103))
        let second = try await checked(hub, .gptCLI, first)
        #expect(second.absent.isEmpty && second.isComplete)
        #expect(second.releases.filter(\.isReadable).count == 3)
    }

    @Test func waitsForATextThatIsStillEmpty() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.102.0")
        hub.setGPT(gpt(101...102), empty: ["0.102.0"])
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.releases.filter(\.isReadable).map(\.version) == ["0.101.0"] && !first.isComplete)
        #expect(first.releases.first?.isMinor == false && first.absent == ["0.102.0"])
        hub.setGPT(gpt(101...102))
        let second = try await checked(hub, .gptCLI, first)
        #expect(second.releases.filter(\.isReadable).count == 2 && second.isComplete)

        // Claude Code's list, with the empty one below the latest.
        hub.setLatest(.claudeCode, "v2.1.9")
        hub.setClaude(["2.1.9", "2.1.8"], empty: ["2.1.8"])
        let list = try await checked(hub, .claudeCode, ToolHistory())
        #expect(list.releases.filter(\.isReadable).map(\.version) == ["2.1.9"] && !list.isComplete)
        hub.setClaude(["2.1.9", "2.1.8"])
        let filled = try await checked(hub, .claudeCode, list)
        #expect(filled.releases.filter(\.isReadable).count == 2 && filled.isComplete)
    }

    @Test func aLinkToTheCodeIsNoText() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.102.1")
        hub.setGPT(["0.102.0", "0.102.1"])
        hub.state.withLock {
            $0.bodies["api.github.com/repos/openai/codex/releases/tags/rust-v0.102.1"] =
                #"{"tag_name":"rust-v0.102.1","published_at":"2026-12-23T01:02:03Z","body":"\n**Full Changelog**: https://github.com/openai/codex/compare/rust-v0.102.0...rust-v0.102.1\n"}"#
        }
        let known = try await checked(hub, .gptCLI, ToolHistory())
        #expect(known.releases.map(\.isReadable) == [false, true] && known.absent == ["0.102.1"] && known.isComplete)
    }

    @Test func missingTextsDoNotHoldUpTheOnesBelow() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.112.0")
        let top = Set(gpt(103...112))
        hub.setGPT(gpt(101...112), without: top)
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.releases.filter(\.isReadable).isEmpty && first.absent == top)
        let second = try await checked(hub, .gptCLI, first)
        #expect(second.releases.filter(\.isReadable).map(\.version) == ["0.102.0", "0.101.0"])
        #expect(!second.isComplete)
    }

    @Test func asksForEveryMissingTextInTurn() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.112.0")
        hub.setGPT(gpt(101...112), without: Set(gpt(101...112)))
        var known = try await checked(hub, .gptCLI, ToolHistory())
        known = try await checked(hub, .gptCLI, known)
        // The lowest one gets its text while the ten above still have none.
        hub.setGPT(gpt(101...112), without: Set(gpt(102...112)))
        for _ in 0..<2 { known = try await checked(hub, .gptCLI, known) }
        #expect(known.releases.filter(\.isReadable).map(\.version) == ["0.101.0"])
    }

    @Test(arguments: [false, true]) func readsTheLatestEvenWhenSmall(isEmpty: Bool) async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.102.2")
        hub.setGPT(gpt(101...102) + ["0.102.1", "0.102.2"], empty: isEmpty ? ["0.102.2"] : [])
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.releases.filter(\.isReadable).map(\.version) == (isEmpty ? [] : ["0.102.2"]) + ["0.102.0", "0.101.0"])
        #expect(first.releases.prefix(2).allSatisfy(\.isMinor) && first.isComplete)
        // Also when the list is ahead of what GitHub calls the latest.
        let ahead = Hub()
        ahead.setLatest(.gptCLI, "rust-v0.102.0")
        ahead.setGPT(gpt(101...102) + ["0.102.1"])
        #expect(try await checked(ahead, .gptCLI, ToolHistory()).releases.first?.isReadable == true)
        #expect(!ToolHistory(releases: [release("0.102.1", minor: true, tagOnly: true), release("0.102.0")], latestTag: "rust-v0.102.0").isComplete)
        // Read or known to be empty, it is not asked for again.
        #expect(hub.asked().count == 5)
        _ = try await checked(hub, .gptCLI, first)
        #expect(hub.asked().count == 1)
    }

    @Test func asksForOneTextWhenAllAreSmall() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.9.40")
        hub.setGPT(["0.9.0"] + (1...40).map { "0.9.\($0)" })
        let known = try await checked(hub, .gptCLI, ToolHistory())
        #expect(known.releases.count == ReleaseRules.kept)
        #expect(known.isComplete)
        #expect(hub.asked().count == 3)
    }

    @Test func followsTheNumbersPastOnePointZero() async throws {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v1.0.0")
        hub.setGPT(["0.198.0", "0.199.0", "1.0.0"])
        #expect(try await checked(hub, .gptCLI, ToolHistory()).releases.map(\.version) == ["1.0.0", "0.199.0", "0.198.0"])
    }

    @Test(arguments: [403, 429, 500, 0]) func keepsWhatCameBeforeTheLimit(status: Int) async throws {
        let hub = Hub(), blocked = "api.github.com/repos/openai/codex/releases/tags/rust-v0.102.0"
        hub.setLatest(.gptCLI, "rust-v0.103.0")
        hub.setGPT(gpt(101...103))
        hub.state.withLock { $0.status[blocked] = status }
        let first = try await checked(hub, .gptCLI, ToolHistory())
        #expect(first.releases.filter(\.isReadable).map(\.version) == ["0.103.0", "0.101.0"])
        // Not known to be missing: it is asked for first the next time, and only it.
        #expect(first.absent.isEmpty && !first.isComplete)
        hub.state.withLock { $0.status[blocked] = nil }
        let second = try await checked(hub, .gptCLI, first)
        #expect(second.isComplete && second.releases.filter(\.isReadable).count == 3)
        #expect(hub.asked().suffix(1) == ["GET " + blocked])
    }

    @Test(arguments: [403, 429, 500, 0]) func givesUpWhenNoTextCame(status: Int) async {
        let hub = Hub()
        hub.setLatest(.gptCLI, "rust-v0.103.0")
        hub.setGPT(gpt(101...103))
        hub.state.withLock { state in gpt(101...103).forEach { state.status["api.github.com/repos/openai/codex/releases/tags/rust-v\($0)"] = status } }
        await #expect(throws: (any Error).self) { try await hub.feed.check(.gptCLI, known: ToolHistory()) }
    }

    @Test(arguments: ["https://example.com/openai/codex/releases/tag/rust-v0.1.0", "https://github.com/other/codex/releases/tag/rust-v0.1.0",
                      "https://github.com/openai/codex/releases", "https://github.com/openai/codex/releases/tag/", "https://github.com/openai/codex/releases/tag/a/../b"])
    func readsNoTagFromAnotherAddress(location: String) async {
        let hub = Hub()
        hub.state.withLock { $0.latest["github.com/openai/codex/releases/latest"] = location }
        await #expect(throws: (any Error).self) { try await hub.feed.check(.gptCLI, known: ToolHistory()) }
        #expect(hub.asked().count == 1)
    }

    @Test func aDigestStaysWhenTheVersionComesAgain() {
        var known = history(ToolRelease(version: "0.2.0", publishedAt: day0, isMinor: false, fixCount: 3, summary: .digest(digest)),
                            release("0.1.0", tagOnly: true))
        known.merge(ReleaseFeed.Answer(latestTag: "t", releases: [release("0.3.0"), release("0.2.0"), release("0.1.0")]), at: day0)
        #expect(known.releases.map(\.version) == ["0.3.0", "0.2.0", "0.1.0"])
        #expect(known.releases[1].digest == digest)
        #expect(known.releases[2].isReadable)
    }

    @Test func theRealSessionFollowsNoRedirectAndSaysNothingOfThePerson() async throws {
        RedirectingProtocol.seen.withLock { $0 = [] }
        let load = ReleaseFeed.loader(protocols: [RedirectingProtocol.self])
        for _ in 0..<2 {
            let (_, response) = try await load(URLRequest(url: URL(string: "https://github.com/openai/codex/releases/latest")!))
            #expect((response as? HTTPURLResponse)?.statusCode == 302)
        }
        let seen = RedirectingProtocol.seen.withLock { $0 }
        #expect(seen.map { $0.url?.lastPathComponent } == ["latest", "latest"])
        // A stand-in stores no cookies whatever the settings say, so these two are read from the settings.
        let configuration = ReleaseFeed.configuration()
        #expect(configuration.httpCookieStorage == nil && configuration.urlCache == nil)
        #expect(seen.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "Macbak" && $0.value(forHTTPHeaderField: "Accept-Language") == "en" })
    }

    @Test func keepsAFilePerApp() {
        #expect(ReleaseStore(app: "a").url != ReleaseStore(app: "b").url)
    }

    @Test func keepsEverythingInOneFile() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "updates-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = ReleaseStore(home: home)
        #expect(store.load() == .none)
        var saved = ReleaseStore.Saved(hasOpened: true)
        saved.tools["codex"] = history(ToolRelease(version: "0.2.0", publishedAt: day0, isMinor: false, fixCount: 3, summary: .digest(digest)), seen: "0.2.0")
        #expect(store.save(saved))
        #expect(store.load() == .saved(saved))

        for damaged in ["", "{", #"{"schemaVersion":2,"hasOpened":true,"tools":{}}"#] {
            try Data(damaged.utf8).write(to: store.url)
            #expect(store.load() == .unreadable)
        }
    }
}

// MARK: - The model

/// Stands in for GitHub and the two programs. Each kind of answer can be held back until the test lets it go.
private actor Stage {
    enum Kind { case check, installed, connection, digest }

    var answers: [ReleaseTool: ReleaseFeed.Answer] = [:]
    var installed: [ReleaseTool: String] = [:]
    var connection = ClaudeConnection.ready
    var outcomes: [String: DigestOutcome] = [:]
    private(set) var checks: [ReleaseTool] = []
    private(set) var signInChecks = 0
    private(set) var installedChecks: [ReleaseTool: Int] = [:]
    /// Versions a digest was asked for, in order.
    private(set) var written: [String] = []
    private(set) var running = 0
    private(set) var mostAtOnce = 0
    private var held: Set<Kind> = []
    private var waiting: [(Kind, String, CheckedContinuation<Void, Never>)] = []

    init(_ tool: ReleaseTool = .claudeCode, versions: [String] = [], installed: String? = nil) {
        answers[tool] = Self.answer(versions)
        self.installed[tool] = installed
    }

    static func answer(_ versions: [String]) -> ReleaseFeed.Answer {
        ReleaseFeed.Answer(latestTag: versions.first ?? "", releases: versions.map { release($0) })
    }

    func set(_ edit: @Sendable (isolated Stage) -> Void) { edit(self) }
    func hold(_ kind: Kind) { held.insert(kind) }
    func letGo(_ kind: Kind) {
        held.remove(kind)
        waiting.filter { $0.0 == kind }.forEach { $0.2.resume() }
        waiting.removeAll { $0.0 == kind }
    }

    /// Ends the digest of one version while the others stay held.
    func finish(_ version: String) {
        waiting.filter { $0.1 == version }.forEach { $0.2.resume() }
        waiting.removeAll { $0.1 == version }
    }

    private func pass(_ kind: Kind, _ version: String = "") async {
        if held.contains(kind) { await withCheckedContinuation { waiting.append((kind, version, $0)) } }
    }

    private func check(_ tool: ReleaseTool) async throws -> ReleaseFeed.Answer {
        checks.append(tool)
        await pass(.check)
        guard let answer = answers[tool] else { throw ReleaseFeed.Failure.unexpectedAnswer }
        return answer
    }

    private func version(_ tool: ReleaseTool) async -> String? {
        installedChecks[tool, default: 0] += 1
        await pass(.installed)
        return installed[tool]
    }

    private func signIn() async -> ClaudeConnection {
        signInChecks += 1
        await pass(.connection)
        return connection
    }

    private func write(_ version: String) async -> DigestOutcome {
        written.append(version)
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        await pass(.digest, version)
        running -= 1
        return outcomes[version] ?? .digest(digest)
    }

    nonisolated var actions: ToolReleases.Actions {
        .init(check: { tool, _ in try await self.check(tool) }, installedVersion: { tool in await self.version(tool) },
              connection: { await self.signIn() }, digest: { _, version, _ in await self.write(version) })
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) final class ToolReleasesModelTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: "updates-\(UUID().uuidString)")
    private let suite = "macbak-updates-\(UUID().uuidString)"
    private let clock = OSAllocatedUnfairLock(initialState: day0)
    private var store: ReleaseStore { ReleaseStore(home: home) }
    private let eight = (1...8).reversed().map { "2.1.\($0)" }

    deinit {
        try? FileManager.default.removeItem(at: home)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// A model as a fresh start of the app makes it, over the same file and settings.
    private func model(_ stage: Stage, on: Bool? = true) -> ToolReleases {
        let defaults = UserDefaults(suiteName: suite)!
        if let on { defaults.set(on, forKey: ToolReleases.switchKey) }
        return ToolReleases(store: store, defaults: defaults, actions: stage.actions, now: { [clock] in clock.withLock { $0 } })
    }

    private func digested(_ model: ToolReleases) -> [String] { model.history(model.tool).releases.filter { $0.digest != nil }.map(\.version) }
    private func kept(_ model: ToolReleases, _ version: String) -> ToolRelease { model.history(model.tool).releases.first { $0.version == version }! }

    @Test func asksNobodyUntilTheScreenWasOpened() async {
        let stage = Stage(versions: eight)
        let model = model(stage)
        model.start()
        model.tick()
        await quiet()
        #expect(await stage.checks.isEmpty)
        #expect(await stage.signInChecks == 0)

        // Off, and opened: the list is asked for, nothing is written.
        model.setOn(false)
        model.setShown(true)
        await eventually("the list came") { model.selected != nil }
        await eventually("signed in") { model.connection == .ready }
        #expect(model.page(model.selected!) == .off)
        await quiet()
        #expect(await stage.written.isEmpty)
        #expect(await stage.checks == [.claudeCode, .gptCLI])
    }

    @Test func isOffAtFirst() {
        #expect(!model(Stage(), on: nil).isOn)
    }

    @Test func writesTheNewestFiveThreeAtATime() async {
        let stage = Stage(versions: eight)
        let model = model(stage)
        await stage.hold(.digest)
        model.setShown(true)
        await eventually("three started") { await stage.written.count == 3 }
        await quiet()
        #expect(await stage.running == 3)
        #expect(model.page(model.selected!) == .writing)
        #expect(model.note(kept(model, "2.1.8")) == "요약하는 중" && model.note(kept(model, "2.1.3")) == nil)
        await stage.letGo(.digest)
        await eventually("five written") { self.digested(model).count == 5 }
        await quiet()
        #expect(digested(model) == Array(eight.prefix(5)))
        #expect(await stage.mostAtOnce == ToolReleases.writers)
        #expect(await Set(stage.written).count == 5)
        #expect(model.page(model.selected!) == .digest(digest))
    }

    @Test func aTextThatComesLateDoesNotMakeSix() async {
        let stage = Stage(versions: eight)
        let late = eight.map { release($0, tagOnly: $0 == "2.1.7") }
        await stage.set { $0.answers[.claudeCode] = .init(latestTag: "v2.1.8", releases: late) }
        let model = model(stage)
        #expect(model.isLoading)
        model.setShown(true)
        await eventually("four written") { self.digested(model).count == 4 }
        await quiet()
        #expect(await Set(stage.written) == ["2.1.8", "2.1.6", "2.1.5", "2.1.4"])
        let all = Stage.answer(eight)
        await stage.set { $0.answers[.claudeCode] = all }
        clock.withLock { $0 += 90_000 }
        model.tick()
        await eventually("the late one") { self.digested(model).contains("2.1.7") }
        await quiet()
        #expect(await stage.written.count == 5)
    }

    @Test func writesOnlyWhatIsOnThePath() async {
        let stage = Stage(versions: eight, installed: "2.1.5")
        await stage.hold(.installed)
        let model = model(stage)
        model.setShown(true)
        await eventually("the list came") { model.selected != nil }
        await eventually("signed in") { model.connection == .ready }
        await quiet()
        // Where the path ends is not known yet.
        #expect(await stage.written.isEmpty)
        await stage.letGo(.installed)
        await eventually("three written") { self.digested(model) == ["2.1.8", "2.1.7", "2.1.6"] }
        await quiet()
        #expect(await stage.written.count == 3)
        // The one in use when it is chosen; one from before it cannot be.
        model.select("2.1.4")
        #expect(model.selected?.version == "2.1.8")
        model.select("2.1.5")
        await eventually("the one in use") { self.digested(model).contains("2.1.5") }
        await quiet()
        #expect(await stage.written.count == 4)
    }

    @Test func writesTheNewestInUseHoweverSmall() async {
        let stage = Stage(versions: eight, installed: "2.1.9")
        await stage.set { $0.answers[.claudeCode] = .init(latestTag: "v2.1.9", releases: [release("2.1.9", minor: true)] + eight.map { release($0) }) }
        let model = model(stage)
        model.setShown(true)
        await eventually("the one in use") { self.digested(model) == ["2.1.9"] }
        await quiet()
        #expect(await stage.written == ["2.1.9"])
        #expect(model.selected?.version == "2.1.9")
    }

    @Test func showsTheVersionInUseAfterAnUpdateWhateverWasChosen() async {
        let stage = Stage(versions: ["2.1.6"], installed: "2.1.6")
        let model = model(stage)
        model.setShown(true)
        await eventually("the path came") { model.path(.claudeCode).start == .installed("2.1.6") }
        model.setShown(false)
        await stage.set { $0.answers[.claudeCode] = Stage.answer(["2.1.8", "2.1.7", "2.1.6"]) }
        clock.withLock { $0 += 90_000 }
        model.setShown(true)
        await eventually("two more") { model.path(.claudeCode).stops.count == 2 }
        model.select("2.1.7")
        // Asked again with the same answer, the choice stays.
        model.becameActive()
        await quiet()
        #expect(model.selected?.version == "2.1.7")
        await stage.set { $0.installed[.claudeCode] = "2.1.8" }
        model.becameActive()
        await eventually("the one in use") { model.selected?.version == "2.1.8" }
        // It is still there to choose.
        #expect(model.path(.claudeCode).stops.map(\.version) == ["2.1.8", "2.1.7"])
    }

    @Test func waitsForTheInstalledVersionEachTimeItIsAsked() async {
        let stage = Stage(versions: eight, installed: "2.1.4")
        let model = model(stage, on: false)
        model.setShown(true)
        await eventually("the path came") { model.path(.claudeCode).start == .installed("2.1.4") }
        await eventually("signed in") { model.connection == .ready }
        // Updated meanwhile: until the program answers again, the path is the old one.
        await stage.hold(.installed)
        await stage.set { $0.installed[.claudeCode] = "2.1.7" }
        model.becameActive()
        model.setOn(true)
        await quiet()
        #expect(await stage.written.isEmpty)
        await stage.letGo(.installed)
        await eventually("the new one") { self.digested(model) == ["2.1.8"] }
        await quiet()
        #expect(await stage.written == ["2.1.8"])
    }

    @Test func writesTheChosenVersionFirst() async {
        let stage = Stage(versions: eight, installed: "2.1.1")
        let model = model(stage)
        await stage.hold(.connection)
        model.setShown(true)
        await eventually("the path came") { model.path(.claudeCode).start == .installed("2.1.1") }
        #expect(model.page(model.selected!) == .asking)
        model.select("2.1.2")
        await stage.letGo(.connection)
        await eventually("all written") { self.digested(model).count == 6 }
        #expect(await stage.written.first == "2.1.2")
        model.selectNewer()
        #expect(model.selected?.version == "2.1.3")
        await eventually("the next one too") { self.digested(model).contains("2.1.3") }
    }

    @Test(arguments: [true, false])
    func stopsWhenClosedOrSwitchedOffButKeepsWhatWasRunning(closes: Bool) async {
        let stage = Stage(versions: eight)
        let model = model(stage)
        await stage.hold(.digest)
        model.setShown(true)
        await eventually("three started") { await stage.written.count == 3 }
        if closes { model.setShown(false) } else { model.setOn(false) }
        await stage.letGo(.digest)
        await eventually("three written") { self.digested(model).count == 3 }
        await quiet()
        #expect(await stage.written.count == 3)
        // Written ones stay readable, and are on disk.
        #expect(model.page(kept(model, "2.1.8")) == .digest(digest))
        guard case .saved(let saved) = store.load() else { Issue.record("nothing saved"); return }
        #expect(saved.tools["claude-code"]?.releases.count { $0.digest != nil } == 3)
    }

    @Test(arguments: [true, false])
    func startsNothingWhenClosedOrSwitchedOffWhileAsking(closes: Bool) async {
        let stage = Stage(versions: eight)
        let model = model(stage)
        await stage.hold(.connection)
        model.setShown(true)
        await eventually("asked") { await stage.signInChecks == 1 }
        await eventually("the list came") { model.selected != nil }
        if closes { model.setShown(false) } else { model.setOn(false) }
        await stage.letGo(.connection)
        await eventually("answered") { model.connection == .ready }
        await quiet()
        #expect(await stage.written.isEmpty)
    }

    @Test func oneFailureStopsTheRestUntilAskedAgain() async {
        let stage = Stage(versions: eight)
        await stage.set { $0.outcomes = ["2.1.8": .refused] }
        let model = model(stage)
        await stage.hold(.digest)
        model.setShown(true)
        await eventually("three started") { await stage.written.count == 3 }
        // The failure first: a digest that ends well before it still starts the next.
        await stage.finish("2.1.8")
        await eventually("refused") { model.page(self.kept(model, "2.1.8")) == .failed(.refused) }
        await stage.letGo(.digest)
        await eventually("all ended") { self.digested(model).count == 2 }
        await quiet()
        #expect(await stage.written.count == 3)
        #expect(model.page(kept(model, "2.1.8")) == .failed(.refused))
        #expect(model.page(kept(model, "2.1.5")) == .failed(.refused))
        #expect(model.note(kept(model, "2.1.8")) == "요약하지 못함" && model.note(kept(model, "2.1.5")) == nil)

        await stage.set { $0.outcomes = [:] }
        model.retry()
        await eventually("the rest written") { self.digested(model).count == 5 }
        #expect(await stage.written.count { $0 == "2.1.8" } == 2)
        #expect(await stage.written.count == 6)
    }

    @Test func showsHowToConnectAndNoticesWhenDone() async {
        let stage = Stage(versions: eight)
        await stage.set { $0.connection = .signedOut }
        let model = model(stage)
        model.setShown(true)
        await eventually("asked") { model.connection == .signedOut }
        await eventually("the list came") { model.selected != nil }
        #expect(model.page(model.selected!) == .connect(.signedOut))
        await stage.set { $0.connection = .ready }
        model.becameActive()
        await eventually("written") { self.digested(model).count == 5 }

        // Off screen nothing is asked.
        model.setShown(false)
        let before = await stage.signInChecks
        model.becameActive()
        await quiet()
        #expect(await stage.signInChecks == before)
    }

    @Test func goesBackToTheStepsWhenSignedOutInBetween() async {
        let stage = Stage(versions: eight)
        await stage.set { stage in for version in 1...8 { stage.outcomes["2.1.\(version)"] = .notConnected(.notSubscription) } }
        let model = model(stage)
        model.setShown(true)
        await eventually("noticed") { model.connection == .notSubscription }
        await quiet()
        #expect(model.page(model.selected!) == .connect(.notSubscription))
        // Nothing was spent, so none of them counts as started.
        #expect(model.history(.claudeCode).releases.allSatisfy { if case .notes = $0.summary { true } else { false } })
    }

    @Test func doesNotStartAgainAfterACrash() async {
        let stage = Stage(versions: eight)
        await stage.hold(.digest)
        let first = model(stage)
        first.setShown(true)
        await eventually("three started") { await stage.written.count == 3 }

        // The app starts again over the same file while those never came back.
        let after = Stage(versions: eight)
        let second = model(after)
        second.setShown(true)
        await eventually("the others written") { self.digested(second).count == 2 }
        await quiet()
        #expect(await Set(after.written) == ["2.1.5", "2.1.4"])
        #expect(second.page(kept(second, "2.1.8")) == .failed(.interrupted))
        second.retry()
        await eventually("asked for") { self.digested(second).contains("2.1.8") }
        #expect(await after.written.count == 3)

        // '다시 시도' once more while it is being written does not write it twice.
        await after.hold(.digest)
        second.select("2.1.7")
        second.retry()
        await eventually("asked for") { await after.written.last == "2.1.7" }
        second.retry()
        await quiet()
        #expect(await after.written.count { $0 == "2.1.7" } == 1)
        // Nor after a crash in the middle of it.
        guard case .saved(let saved) = store.load(), case .failed(_, .interrupted)? = saved.tools["claude-code"]?.releases[1].summary
        else { Issue.record("the start is no longer on disk"); return }
        await after.letGo(.digest)
        await stage.letGo(.digest)
    }

    @Test func startsNothingItCannotSave() async throws {
        // A file where the folder should be.
        try Data().write(to: home)
        let stage = Stage(versions: eight)
        let model = model(stage)
        model.setShown(true)
        await eventually("the list came") { model.selected != nil }
        await eventually("tried") { model.connection == .ready }
        await quiet()
        #expect(await stage.written.isEmpty)
        #expect(model.page(model.selected!) == .failed(.notSaved))
        // With room again, asking again is enough.
        try FileManager.default.removeItem(at: home)
        model.retry()
        await eventually("written") { self.digested(model).count == 5 }
    }

    @Test func keepsThePathWhileVersionsArriveDuringAVisit() async {
        let stage = Stage(versions: ["2.1.8"], installed: "2.1.10")
        let model = model(stage)
        model.setShown(true)
        await eventually("the first list") { model.path(.claudeCode).newest == "2.1.8" }
        model.setShown(false)
        model.setShown(true)
        for newest in ["2.1.9", "2.1.10"] {
            let answer = Stage.answer([newest] + (newest == "2.1.10" ? ["2.1.9", "2.1.8"] : ["2.1.8"]))
            await stage.set { $0.answers[.claudeCode] = answer }
            clock.withLock { $0 += 90_000 }
            model.tick()
            await eventually(newest) { model.path(.claudeCode).newest == newest }
            #expect(model.path(.claudeCode).start == .seen("2.1.8"))
        }
    }

    @Test func staysHaltedAfterAnotherStart() async {
        let stage = Stage(versions: eight)
        await stage.set { $0.outcomes = Dictionary(uniqueKeysWithValues: eight.map { ($0, .refused) }) }
        let first = model(stage)
        first.setShown(true)
        await eventually("refused") { first.selected.map(first.page) == .failed(.refused) }
        await quiet()

        let after = Stage(versions: eight)
        let second = model(after)
        second.setShown(true)
        await eventually("signed in") { second.connection == .ready }
        await quiet()
        #expect(await after.written.isEmpty)
        // Turning it off and on asks for the rest, '다시 시도' for the one that failed.
        second.setOn(false)
        second.setOn(true)
        await eventually("the rest") { self.digested(second) == ["2.1.5", "2.1.4"] }
        second.retry()
        await eventually("asked for") { self.digested(second).contains("2.1.8") }
    }

    @Test func saysWhyItFailedAfterAnotherStart() async {
        let stage = Stage(versions: ["2.1.8"])
        await stage.set { $0.outcomes = ["2.1.8": .refused] }
        let first = model(stage)
        first.setShown(true)
        await eventually("refused") { first.selected.map(first.page) == .failed(.refused) }

        let after = Stage(versions: ["2.1.8"])
        let second = model(after)
        #expect(second.page(kept(second, "2.1.8")) == .asking)
        second.setShown(true)
        await eventually("signed in") { second.connection == .ready }
        await quiet()
        #expect(second.page(kept(second, "2.1.8")) == .failed(.refused))
        #expect(await after.written.isEmpty)
    }

    @Test func keepsADigestWrittenDuringACheck() async {
        let stage = Stage(versions: eight)
        let first = model(stage, on: false)
        first.setShown(true)
        await eventually("the list came") { first.selected != nil }

        clock.withLock { $0 += 90_000 }
        await stage.hold(.check)
        let second = model(stage)
        second.setShown(true)
        await eventually("written") { self.digested(second).count == 5 }
        #expect(second.isLoading)
        let more = Stage.answer(["2.1.9"] + eight)
        await stage.set { $0.answers[.claudeCode] = more }
        await stage.letGo(.check)
        await eventually("the new one too") { self.digested(second).count == 6 }
        #expect(await stage.written.count == 6)
    }

    @Test func turnsOffWhenTheFileCannotBeRead() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.url)
        #expect(!model(Stage()).isOn)
        #expect(!UserDefaults(suiteName: suite)!.bool(forKey: ToolReleases.switchKey))
    }

    @Test func remembersAllOfACardWithoutTheChangeLog() async {
        let stage = Stage()
        let notes = ToolRelease(version: "2.1.1", publishedAt: day0, isMinor: false, fixCount: 2, summary: .notes("- a\n- Fixed b\n- Fixed c"))
        await stage.set { $0.answers[.claudeCode] = ReleaseFeed.Answer(latestTag: "t", releases: [notes]) }
        let first = model(stage)
        first.setShown(true)
        await eventually("written") { self.digested(first) == ["2.1.1"] }
        let kept = model(Stage()).history(.claudeCode).releases[0]
        #expect(kept.fixCount == 2 && kept.digest == digest && kept.publishedAt == day0)
        #expect(try! !String(contentsOf: store.url, encoding: .utf8).contains("Fixed b"))
    }

    @Test func oneToolsFailureIsItsOwn() async {
        let stage = Stage(.gptCLI, versions: ["0.2.0", "0.1.0"], installed: "0.1.0")
        let model = model(stage)
        model.setShown(true)
        await eventually("both ended") { !model.isLoading && !model.history(.gptCLI).releases.isEmpty }
        #expect(model.selected == nil)
        #expect(model.history(.claudeCode).checkedAt == nil && model.history(.claudeCode).triedAt == day0)

        // The hour after a try passes first, unless the person asks.
        model.setShown(false)
        model.setShown(true)
        await quiet()
        #expect(await stage.checks.count == 2)
        let versions = Stage.answer(eight)
        await stage.set { $0.answers[.claudeCode] = versions }
        model.retry()
        await eventually("the list came") { model.selected?.version == "2.1.8" }
    }

    @Test func checksEachToolOnceAtATimeAndDaily() async {
        let stage = Stage(versions: eight)
        await stage.set { $0.answers[.gptCLI] = Stage.answer(["0.1.0"]) }
        await stage.hold(.check)
        let model = model(stage, on: false)
        model.setShown(true)
        model.retry()
        model.tick()
        await quiet()
        #expect(await stage.checks.count == 2)
        await stage.letGo(.check)
        await eventually("both came") { !model.history(.gptCLI).releases.isEmpty && !model.history(.claudeCode).releases.isEmpty }

        clock.withLock { $0 += 86_399 }
        model.tick()
        await quiet()
        #expect(await stage.checks.count == 2)
        clock.withLock { $0 += 1 }
        model.tick()
        await eventually("asked again") { await stage.checks.count == 4 }
    }

    @Test func countsNewVersionsOnlyOnceItKnowsTheInstalledOne() async {
        let stage = Stage(.gptCLI, versions: ["0.4.0", "0.3.0", "0.2.0", "0.1.0"], installed: "0.2.0")
        let model = model(stage, on: false)
        #expect(model.newCount == 0)
        model.setShown(true)
        await eventually("counted") { model.newCount(.gptCLI) == 2 }
        #expect(model.newCount == 2)
        // Looking at them ends it, and the path still starts at the installed one.
        model.show(.gptCLI)
        #expect(model.newCount == 0)
        #expect(model.path(.gptCLI).start == .installed("0.2.0"))
        #expect(model.path(.gptCLI).stops.count == 2)
    }

    @Test func countsNothingBeforeTheInstalledVersionIsKnown() async {
        var saved = ReleaseStore.Saved(hasOpened: true)
        saved.tools["codex"] = history(release("0.3.0"), release("0.2.0"), release("0.1.0"), seen: "0.1.0")
        #expect(store.save(saved))
        // Off screen, right after a start: two are newer than what was seen, but the person may have installed them.
        let model = model(Stage(.gptCLI, installed: "0.2.0"), on: false)
        #expect(model.newCount == 0)
        model.tick()
        await eventually("counted") { model.newCount == 1 }
    }

    @Test func countsInAToolThatWasNeverShown() async {
        var saved = ReleaseStore.Saved(hasOpened: true)
        saved.tools["codex"] = history(release("0.3.0"), release("0.2.0"))
        #expect(store.save(saved))
        let model = model(Stage(.gptCLI, installed: "0.2.0"), on: false)
        model.tick()
        await eventually("counted") { model.newCount == 1 }
    }

    @Test func asksForTheInstalledVersionOnceAtATime() async {
        let stage = Stage(versions: eight, installed: "2.1.1")
        await stage.hold(.installed)
        let model = model(stage, on: false)
        model.setShown(true)
        await eventually("the list came") { model.selected != nil }
        model.becameActive()
        await quiet()
        #expect(await stage.installedChecks == [.claudeCode: 1, .gptCLI: 1])
        await stage.letGo(.installed)
        await eventually("answered") { model.path(.claudeCode).start == .installed("2.1.1") }
        model.becameActive()
        await eventually("asked again") { await stage.installedChecks[.claudeCode] == 2 }
    }

    @Test func digestsASmallVersionOnlyWhenItIsChosen() async {
        let small = [release("2.1.9", minor: true), release("2.1.8", minor: true)]
        let stage = Stage(installed: "2.1.8")
        await stage.set { $0.answers[.claudeCode] = .init(latestTag: "v2.1.9", releases: small) }
        let model = model(stage)
        model.setShown(true)
        await eventually("on the path") { model.path(.claudeCode).choices.map(\.version) == ["2.1.8"] }
        await eventually("signed in") { model.connection == .ready }
        await quiet()
        #expect(model.selected == nil)
        #expect(await stage.written.isEmpty)
        // The arrow keys reach it as well.
        model.selectOlder()
        await eventually("written") { self.digested(model) == ["2.1.8"] }
    }

    @Test func fallsBackToTheNewestWhenTheChosenOneIsGone() async {
        let stage = Stage(versions: eight, installed: "2.1.1")
        let model = model(stage, on: false)
        model.setShown(true)
        await eventually("the path came") { model.path(.claudeCode).start == .installed("2.1.1") }
        model.select("2.1.1")
        #expect(model.selected?.version == "2.1.1")
        let later = Stage.answer((1...30).reversed().map { "2.2.\($0)" })
        await stage.set { $0.answers[.claudeCode] = later }
        clock.withLock { $0 += 90_000 }
        model.tick()
        await eventually("replaced") { model.selected?.version == "2.2.30" }
        // At either end the arrow keys stay where they are.
        model.selectNewer()
        #expect(model.selected?.version == "2.2.30")
    }
}
