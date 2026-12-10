import AppKit
import Darwin

/// A web browser's page processes — WebKit's web content processes and Chromium's renderers — and ending one of them.
/// The browser stays open; the tabs that process drew have to load again, and what was typed into them is lost.
/// - Note: macOS does not say which tab a page process draws: every one is registered under the same name and its
///   arguments hold no address (2026-12-10, Safari and a Chromium browser on macOS 27). A page is told by its size and
///   when it started.
enum PageProcesses {
    struct Page: Identifiable, Sendable, Equatable {
        let pid: pid_t
        let start: Date
        let path: String
        let bytes: UInt64
        var id: pid_t { pid }
    }

    /// The apps that open web addresses, by bundle id: only their page processes are offered.
    @MainActor static var browsers: Set<String> {
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
        return Set(apps.compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    /// Whether this executable draws web pages: WebKit's web content service, or a Chromium "… Helper (Renderer)".
    nonisolated static func drawsPages(_ path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name == "com.apple.WebKit.WebContent" || name.hasSuffix(" Helper (Renderer)")
    }

    /// The app's page processes among its helpers, largest first: only this account's, with a start time, an executable
    /// and memory read.
    nonisolated static func pages(helpers: Set<pid_t>, in snapshot: ProcessSnapshot?, uid: uid_t = getuid()) -> [Page] {
        guard let snapshot else { return [] }
        return helpers.compactMap { pid -> Page? in
            guard let entry = snapshot.entries[pid], entry.uid == uid, let path = entry.path, let start = entry.start,
                  let bytes = entry.footprint, drawsPages(path) else { return nil }
            return Page(pid: pid, start: start, path: path, bytes: bytes)
        }
        .sorted { ($0.bytes, $1.start) > ($1.bytes, $0.start) }
    }

    /// One process read on its own: its start, executable and account, or that it has ended or could not be read.
    enum Probe: Equatable, Sendable {
        case running(start: Date, path: String?, uid: uid_t)
        case gone
        case unreadable
    }

    /// Reads one process, as `ProcessSnapshot` reads each, so a start time read here equals one read there.
    nonisolated static func probe(_ pid: pid_t) -> Probe {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return errno == ESRCH ? .gone : .unreadable }
        let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
            ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
        return .running(start: start, path: path, uid: info.pbi_uid)
    }

    struct Ending: Sendable {
        var probe: @Sendable (pid_t) -> Probe = { PageProcesses.probe($0) }
        var responsible: ProcessOwnership.Responsible? = ProcessOwnership.live
        var signal: @Sendable (pid_t, Int32) -> Int32 = { kill($0, $1) }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var uid: uid_t = getuid()
    }

    enum Outcome: Equatable, Sendable {
        case ended
        /// Asked to end and still running five seconds later; nothing stronger is sent.
        case stillRunning
        /// Asked to end, and whether it did could not be read.
        case unknown
        case refused(String)

        var text: String {
            switch self {
            case .ended: "끊었습니다"
            case .stillRunning: "종료를 요청했지만 아직 끝나지 않았습니다"
            case .unknown: "종료를 요청했지만 끝났는지 확인하지 못했습니다"
            case .refused(let reason): reason
            }
        }
    }

    /// Ends the page only if it is still the same process (start, executable, this account's), still draws pages and
    /// still works for `app`: SIGTERM, never more, then about five seconds to see it go. The process is read once more
    /// right before the signal, so the time in which its pid could pass to another process is that short.
    static func end(_ page: Page, app: pid_t, using ending: Ending = Ending()) async -> Outcome {
        guard let responsible = ending.responsible else { return .refused("이 macOS에서는 어느 앱의 프로세스인지 알 수 없습니다") }
        let same = Probe.running(start: page.start, path: page.path, uid: ending.uid)
        /// Why the process read now is not the page, or nil when it is.
        func refusal(_ now: Probe) -> Outcome? {
            switch now {
            case .gone: .refused("이미 끝났습니다")
            case .unreadable: .refused("프로세스를 다시 읽지 못했습니다")
            case let now where now != same: .refused("그사이 다른 프로세스가 됐습니다")
            default: nil
            }
        }
        if let refused = refusal(ending.probe(page.pid)) { return refused }
        guard drawsPages(page.path) else { return .refused("페이지 프로세스가 아닙니다") }
        guard page.pid != app, responsible(page.pid) == app else { return .refused("그 앱의 페이지 프로세스가 아닙니다") }
        if let refused = refusal(ending.probe(page.pid)) { return refused }
        guard ending.signal(page.pid, SIGTERM) == 0 else { return .refused("종료 요청을 보내지 못했습니다") }
        var unreadable = false
        for _ in 0..<20 {
            do { try await ending.sleep(.milliseconds(250)) } catch { break }
            switch ending.probe(page.pid) {
            case .gone: return .ended
            case .running(let start, _, _) where start != page.start: return .ended
            case .unreadable: unreadable = true
            case .running: unreadable = false
            }
        }
        return unreadable ? .unknown : .stillRunning
    }
}
