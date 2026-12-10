import Foundation
import Testing
@testable import Macbak

@Suite struct PageProcessTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let webContent = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
    static let renderer = "/Applications/Some Browser.app/Contents/Frameworks/Some Browser Helper (Renderer).app/Contents/MacOS/Some Browser Helper (Renderer)"

    static func entry(_ pid: pid_t, _ path: String, footprint: UInt64 = 100, start: Date = start, uid: uid_t = getuid()) -> ProcessSnapshot.Entry {
        ProcessSnapshot.Entry(pid: pid, ppid: 1, pgid: pid, uid: uid, path: path, name: nil, start: start, footprint: footprint, cpu: 0)
    }

    static func snapshot(_ entries: [ProcessSnapshot.Entry]) -> ProcessSnapshot {
        ProcessSnapshot(entries: Dictionary(uniqueKeysWithValues: entries.map { ($0.pid, $0) }), taken: start)
    }

    @Test func onlyPageDrawingHelpersArePages() {
        #expect(PageProcesses.drawsPages(Self.webContent))
        #expect(PageProcesses.drawsPages(Self.renderer))
        #expect(!PageProcesses.drawsPages("/Applications/Some Browser.app/Contents/Frameworks/Some Browser Helper (GPU).app/Contents/MacOS/Some Browser Helper (GPU)"))
        #expect(!PageProcesses.drawsPages("/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"))
        #expect(!PageProcesses.drawsPages("/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    /// Another account's page, one with no start time and a helper that draws nothing are left out; largest first.
    @Test func pagesAreTheAppsOwnLargestFirst() {
        var noStart = Self.entry(14, Self.webContent)
        noStart.start = nil
        let snapshot = Self.snapshot([Self.entry(11, Self.webContent, footprint: 50), Self.entry(12, Self.webContent, footprint: 300),
                                      Self.entry(13, Self.webContent, uid: getuid() + 1), noStart,
                                      Self.entry(15, "/x/com.apple.WebKit.Networking")])
        let pages = PageProcesses.pages(helpers: [11, 12, 13, 14, 15, 99], in: snapshot)
        #expect(pages.map(\.pid) == [12, 11])
        #expect(PageProcesses.pages(helpers: [11], in: nil).isEmpty)
    }

    final class Sent: @unchecked Sendable {
        var signals: [(pid_t, Int32)] = []
        var probes = 0
    }

    static let same = PageProcesses.Probe.running(start: start, path: webContent, uid: getuid())

    /// `before` for the two reads ahead of the signal, `after` for every read once it was sent.
    static func ending(before: PageProcesses.Probe, after: PageProcesses.Probe, owner: pid_t?, sent: Sent) -> PageProcesses.Ending {
        PageProcesses.Ending(
            probe: { _ in
                defer { sent.probes += 1 }
                return sent.signals.isEmpty ? before : after
            },
            responsible: { _ in owner },
            signal: { pid, signal in sent.signals.append((pid, signal)); return 0 },
            sleep: { _ in })
    }

    static let page = PageProcesses.Page(pid: 12, start: start, path: webContent, bytes: 300)

    @Test func aPageThatIsStillTheSameIsAskedToEndOnce() async {
        let sent = Sent()
        let outcome = await PageProcesses.end(Self.page, app: 500, using: Self.ending(before: Self.same, after: .gone, owner: 500, sent: sent))
        #expect(outcome == .ended)
        #expect(sent.signals.map(\.0) == [12] && sent.signals.map(\.1) == [SIGTERM])
        #expect(sent.probes == 3, "read twice before the signal, once after")
        let reused = Sent()
        let later = PageProcesses.Probe.running(start: Self.start.addingTimeInterval(9), path: Self.webContent, uid: getuid())
        #expect(await PageProcesses.end(Self.page, app: 500, using: Self.ending(before: Self.same, after: later, owner: 500, sent: reused)) == .ended,
                "its pid now another process's: this one ended")
    }

    /// Asked once and still there: nothing stronger follows. Unreadable afterwards: not called ended.
    @Test func aPageThatStaysIsNotForced() async {
        let sent = Sent()
        #expect(await PageProcesses.end(Self.page, app: 500, using: Self.ending(before: Self.same, after: Self.same, owner: 500, sent: sent)) == .stillRunning)
        #expect(sent.signals.map(\.1) == [SIGTERM])
        let unread = Sent()
        #expect(await PageProcesses.end(Self.page, app: 500, using: Self.ending(before: Self.same, after: .unreadable, owner: 500, sent: unread)) == .unknown)
    }

    @Test(arguments: [
        ("another start", ProcessSnapshotCase.otherStart),
        ("another executable", .otherPath),
        ("another account", .otherUser),
        ("another app", .otherOwner),
        ("the app itself", .appItself),
        ("no owner function", .noResponsible),
        ("gone", .gone),
        ("unreadable", .unreadable),
        ("changed between the two reads", .changedLate),
        ("ended between the two reads", .goneLate),
    ])
    func aPageThatChangedIsLeftAlone(_ name: String, _ change: ProcessSnapshotCase) async {
        let sent = Sent()
        var before = Self.same
        var app: pid_t = 500
        var owner: pid_t? = 500
        switch change {
        case .otherStart: before = .running(start: Self.start.addingTimeInterval(5), path: Self.webContent, uid: getuid())
        case .otherPath: before = .running(start: Self.start, path: Self.renderer, uid: getuid())
        case .otherUser: before = .running(start: Self.start, path: Self.webContent, uid: getuid() + 1)
        case .otherOwner: owner = 600
        case .appItself: app = 12
        case .noResponsible, .changedLate, .goneLate: break
        case .gone: before = .gone
        case .unreadable: before = .unreadable
        }
        var ending = Self.ending(before: before, after: .gone, owner: owner, sent: sent)
        if change == .noResponsible { ending.responsible = nil }
        if change == .changedLate || change == .goneLate {
            let reads = Sent()
            let late: PageProcesses.Probe = change == .goneLate ? .gone : .running(start: Self.start.addingTimeInterval(1), path: Self.webContent, uid: getuid())
            ending.probe = { _ in
                defer { reads.probes += 1 }
                return reads.probes == 0 ? Self.same : late
            }
        }
        let outcome = await PageProcesses.end(Self.page, app: app, using: ending)
        guard case .refused(let reason) = outcome else { Issue.record("\(name): \(outcome)"); return }
        if change == .goneLate { #expect(reason == "이미 끝났습니다") }
        #expect(sent.signals.isEmpty, "\(name)")
    }

    enum ProcessSnapshotCase: Sendable { case otherStart, otherPath, otherUser, otherOwner, appItself, noResponsible, gone, unreadable, changedLate, goneLate }

    /// The probe reads this very process as a snapshot does: the same start time to the microsecond.
    @Test func aProbeAgreesWithASnapshot() {
        let me = getpid()
        guard case .running(let start, let path, let uid) = PageProcesses.probe(me), let entry = ProcessSnapshot.capture()?.entries[me] else {
            Issue.record("not read"); return
        }
        #expect(start == entry.start && path == entry.path && uid == entry.uid)
        #expect(PageProcesses.probe(-5) != PageProcesses.probe(me))
    }

    // MARK: Tabs

    static func codes(_ text: String) -> String { BrowserTabs.codes(text) }

    @Test func tabsAreReadFromTheReply() {
        let u = BrowserTabs.unit, r = BrowserTabs.record
        let reply = "ok" + r + ["7", "1", Self.codes("제목 \u{1E}하나"), Self.codes("https://a.example/x")].joined(separator: u) + r
            + ["7", "2", "", Self.codes("https://b.example/")].joined(separator: u) + r
        guard case .success(let tabs) = BrowserTabs.parse(reply) else { Issue.record("not parsed"); return }
        #expect(tabs.map(\.id) == ["7/1", "7/2"])
        #expect(tabs[0].title == "제목 \u{1E}하나" && tabs[1].title.isEmpty && tabs[1].url == "https://b.example/")
        #expect(BrowserTabs.parse("error -1743") == .failure(.notAllowed))
        #expect(BrowserTabs.parse("error -600") == .failure(.failed("error -600")))
    }

    /// A row that is not window, number and code points, or a tab listed twice, refuses the whole list.
    @Test func aBrokenListIsRefused() {
        let u = BrowserTabs.unit, r = BrowserTabs.record
        let row = ["7", "1", Self.codes("t"), Self.codes("https://a.example/")].joined(separator: u)
        for reply in ["ok" + r + row + r + "broken" + r, "ok" + r + ["7", "x", "116", "117"].joined(separator: u) + r,
                      "ok" + r + ["7", "1", "116,abc", "117"].joined(separator: u) + r, "ok" + r + ["7", "1", "55296", "117"].joined(separator: u) + r,
                      "ok" + r + row + r + row + r] {
            guard case .failure = BrowserTabs.parse(reply) else { Issue.record("accepted: \(reply.count)"); continue }
        }
    }

    /// Addresses and titles reach the script as code points only, so no quote, accent or invisible character can break
    /// it or pass for another; Safari compares the title too, Chromium the address alone.
    @Test func theCloseScriptComparesCodePoints() {
        let title = "a \"\u{301} \\ b\u{200B}", url = "https://a.example/Report?x=\"1\""
        let tab = BrowserTabs.Tab(window: "7", key: "2", title: title, url: url)
        let safari = BrowserTabs.closeScript([tab], bundleID: "com.apple.Safari", dialect: .safari).joined(separator: "\n")
        #expect(safari.contains("(my codes(URL of t as text)) is \"\(BrowserTabs.codes(url))\" and (my codes(name of t as text)) is \"\(BrowserTabs.codes(title))\""))
        #expect(!safari.contains("Report"), "no text of the tab in the script")
        #expect(safari.contains("set t to tab 2 of window id 7"))
        let chromium = BrowserTabs.closeScript([tab], bundleID: "com.example.browser", dialect: .chromium).joined(separator: "\n")
        #expect(chromium.contains("set t to tab id 2 of window id 7") && !chromium.contains("title of t"))
        #expect(safari.components(separatedBy: "if n is -1728 or n is -1719 then").count == 3, "gone when found and gone when closing both count as missing")
        #expect(BrowserTabs.text(codes: BrowserTabs.codes(title)) == title)
        #expect(BrowserTabs.parseClosed("ok 2 1 0 1") == .success(BrowserTabs.Closed(closed: 2, changed: 1, missing: 0, failed: 1)))
        #expect(BrowserTabs.parseClosed("error -1743") == .failure(.notAllowed))
        guard case .failure = BrowserTabs.parseClosed("ok 2 1 0") else { Issue.record("short reply accepted"); return }
    }

    @Test func onlyPlainBundleIDsAreScripted() {
        #expect(BrowserTabs.isPlainID("com.apple.Safari"))
        #expect(!BrowserTabs.isPlainID("com.x\" to quit"))
        #expect(!BrowserTabs.isPlainID(""))
        let renderer = PageProcesses.Page(pid: 1, start: Self.start, path: Self.renderer, bytes: 1)
        #expect(BrowserTabs.dialect(bundleID: "com.apple.Safari", pages: []) == .safari)
        #expect(BrowserTabs.dialect(bundleID: "com.example.browser", pages: [renderer]) == .chromium)
        #expect(BrowserTabs.dialect(bundleID: "com.example.browser", pages: [Self.page]) == nil)
        #expect(BrowserTabs.dialect(bundleID: "bad id", pages: [renderer]) == nil)
    }

    /// The close script works from the last tab back, so Safari's later positions in a window must come last here.
    @Test func tabsCloseFromTheLastPositionBack() {
        let tabs = [BrowserTabs.Tab(window: "7", key: "10", title: "", url: ""), BrowserTabs.Tab(window: "7", key: "2", title: "", url: ""),
                    BrowserTabs.Tab(window: "3", key: "5", title: "", url: "")]
        #expect(BrowserTabs.ordered(tabs).map(\.id) == ["3/5", "7/2", "7/10"])
        let script = BrowserTabs.closeScript(tabs, bundleID: "com.apple.Safari", dialect: .safari)
        let picks = script.filter { $0.hasPrefix("set t to tab") }
        #expect(picks == ["set t to tab 10 of window id 7", "set t to tab 2 of window id 7", "set t to tab 5 of window id 3"])
    }

    // MARK: Map

    @Test func aBrowserOpensIntoItsPagesNumberedByStart() {
        var browser = AppMemory(id: 500, name: "Browser", icon: nil, footprint: 100)
        browser.bundleID = "com.example.browser"
        browser.helperPIDs = [11, 12]
        browser.helpers = 400
        var other = AppMemory(id: 600, name: "Other", icon: nil, footprint: 50)
        other.bundleID = "com.example.other"
        other.helperPIDs = [21]
        other.helpers = 10
        let snapshot = Self.snapshot([Self.entry(11, Self.renderer, footprint: 100), Self.entry(12, Self.renderer, footprint: 300, start: Self.start.addingTimeInterval(60)),
                                      Self.entry(21, Self.renderer, footprint: 10)])
        let programs = MemoryMap.programs(apps: [browser, other], simulators: [], machines: [], processes: snapshot, browsers: ["com.example.browser"])
        let tiles = MemoryMap.tiles(programs)
        #expect(tiles.first { $0.id == "app.500" }?.opens == true)
        #expect(tiles.first { $0.id == "app.600" }?.opens == false, "only a browser's pages are offered")
        let inside = programs.first { $0.id == "app.500" }!
        let numbers = MemoryMap.numbers(inside.pages)
        #expect(numbers == [11: 1, 12: 2])
        let pageTiles = MemoryMap.pageTiles(inside, numbers: numbers)
        #expect(pageTiles.map(\.name) == ["페이지 2", "페이지 1", "앱과 그 밖 보조"])
        #expect(pageTiles.reduce(0) { $0 + $1.value } == Double(inside.bytes))
        let reused = PageProcesses.Page(pid: 11, start: Self.start.addingTimeInterval(1), path: Self.renderer, bytes: 1)
        #expect(MemoryMap.tileID(inside.pages.first { $0.pid == 11 }!) != MemoryMap.tileID(reused), "a reused pid is another tile")
    }
}
