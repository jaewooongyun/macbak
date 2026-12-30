import Foundation
import Observation

/// A coding tool whose new versions the 'AI 업데이트' screen explains.
enum ReleaseTool: String, CaseIterable, Codable, Identifiable, Sendable {
    /// The raw values are `AITool` ids, and the keys of the saved file.
    case claudeCode = "claude-code", gptCLI = "codex"

    var id: Self { self }

    /// The tool as the rest of the app knows it. A test looks every case up.
    private var entry: AITool { AITool.with(id: rawValue)! }
    var name: String { entry.name }
    var vendor: AIVendor { entry.vendor }
    /// The tool's own program, as the usage reader finds and checks it.
    var source: UsageSource? { entry.usage }

    var repository: String {
        switch self {
        case .claudeCode: "anthropics/claude-code"
        case .gptCLI: "openai/codex"
        }
    }

    var tagPrefix: String {
        switch self {
        case .claudeCode: "v"
        case .gptCLI: "rust-v"
        }
    }

    /// The release page of a version. Built here, never taken from an answer, so no text can send the person elsewhere.
    func page(of version: String) -> URL { URL(string: "https://github.com/\(repository)/releases/tag/\(tagPrefix)\(version)")! }
    var allReleases: URL { URL(string: "https://github.com/\(repository)/releases")! }
}

/// Why a version has no digest although one was asked for.
enum DigestProblem: String, Codable, Sendable {
    case refused, unreadable, notSaved
    /// Macbak quit or failed before there was an answer.
    case interrupted
}

/// One version of a tool.
struct ToolRelease: Codable, Equatable, Identifiable, Sendable {
    /// What there is to read about it.
    enum Summary: Codable, Equatable, Sendable {
        /// Known only by its tag: a patch of the GPT CLI, or a version whose notes have not been read yet.
        case none
        /// The English change log, with no digest asked for yet.
        case notes(String)
        /// Saved as `.interrupted` before a digest is started, and written over by what comes of it: a crash or a full disk
        /// must not spend the person's limit again.
        case failed(notes: String, problem: DigestProblem)
        case digest(ReleaseDigest)
    }

    /// Always a whole `n.n.n`, as `ReleaseRules.version(in:)` reads it: versions are compared number by number.
    let version: String
    /// nil while only the tag is known.
    var publishedAt: Date?
    /// A few fixes and nothing else. These are counted, not shown one by one, except the newest one while it is in use.
    var isMinor: Bool
    var fixCount = 0
    var summary = Summary.none

    var id: String { version }
    /// Has a text behind it, so it can be chosen.
    var isReadable: Bool { summary != .none }
    var digest: ReleaseDigest? { if case .digest(let digest) = summary { digest } else { nil } }
}

/// What is known about one tool's versions.
struct ToolHistory: Codable, Equatable, Sendable {
    /// Newest first.
    var releases: [ToolRelease] = []
    /// The tag GitHub called the latest at the last check; only tells whether something changed.
    var latestTag: String?
    /// Tags the last check found no text for; asked for last, so they never hold up the others.
    var absent: Set<String> = []
    /// The last check that gave an answer, and the last one started.
    var checkedAt: Date?
    var triedAt: Date?
    /// The newest version the person has been shown, and the one before that visit.
    var seen: String?
    var previousSeen: String?

    /// Every kept version that should have a text has one, the latest among them. Until then each check carries on where the
    /// last one stopped; both lists can also lag behind the latest tag for a moment. A small one needs its text only as the
    /// newest, and one look is enough: the GPT CLI's often have none for good.
    var isComplete: Bool {
        let latest = latestTag.flatMap(ReleaseRules.version(in:))
        let newest = [latest, releases.first?.version]
        return !releases.isEmpty && releases.allSatisfy { $0.isReadable || ($0.isMinor && (!newest.contains($0.version) || absent.contains($0.version))) }
            && (latest.map { latest in releases.contains { $0.version == latest } } ?? true)
    }
}

// MARK: - Rules

enum ReleaseRules {
    static let kept = 30
    /// How many versions the path shows when there is nothing to start it from, and how many are digested unasked.
    static let recent = 5

    /// "2.1.358 (Claude Code)", "codex-cli 0.173.0", "rust-v0.180.0", "v2.1.9". Only a whole `n.n.n` counts: a pre-release
    /// such as `0.180.0-alpha.5.1` has no place among the released versions.
    static func version(in text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace).lazy
            .compactMap { $0.wholeMatch(of: /(?:rust-v|v)?([0-9]+\.[0-9]+\.[0-9]+)/).map { String($0.1) } }
            .first
    }

    static func newestFirst(_ releases: [ToolRelease]) -> [ToolRelease] {
        releases.sorted { ReleaseNotes.isOlder($1.version, than: $0.version) }
    }

    /// The part of a release's text worth reading: the GPT CLI's ends in a list of every pull request.
    static func notes(_ body: String, of tool: ReleaseTool) -> String {
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
        guard tool == .gptCLI, let list = text.range(of: "\n## Changelog") else { return text }
        return String(text[..<list.lowerBound])
    }

    static func isMinor(_ notes: String) -> Bool { bullets(notes).count < 3 }

    /// The GPT CLI's number alone tells a small version. Claude Code counts up the last number for every version.
    static func isPatch(_ version: String, of tool: ReleaseTool) -> Bool { tool == .gptCLI && !version.hasSuffix(".0") }

    static func fixCount(_ notes: String, of tool: ReleaseTool) -> Int {
        switch tool {
        case .claudeCode: bullets(notes).count { $0.hasPrefix("- Fixed") }
        case .gptCLI: bullets(notes, under: "## Bug Fixes").count
        }
    }

    private static func bullets(_ notes: String, under heading: String? = nil) -> [Substring] {
        var isInside = heading == nil
        return notes.split(separator: "\n").filter { line in
            if let heading, line.hasPrefix("## ") { isInside = line.hasPrefix(heading) }
            return isInside && line.hasPrefix("- ")
        }
    }

    /// Released after both what is installed and what the person has been shown. Nothing to compare with means nothing new.
    static func newCount(_ history: ToolHistory, installed: String?) -> Int {
        let known = [installed, history.seen].compactMap { $0 }
        guard !known.isEmpty else { return 0 }
        return history.releases.count { release in
            release.isReadable && !release.isMinor && known.allSatisfy { ReleaseNotes.isOlder($0, than: release.version) }
        }
    }
}

extension ToolHistory {
    /// The newest version with a text is on screen. One whose text is still to come has not been shown, and counts as new
    /// once it has.
    /// - Parameter visitStart: what had been seen when this visit began. The path starts there, so a version that arrives
    ///   while the person is reading does not cut it short.
    mutating func markSeen(visitStart: String?) {
        guard let newest = releases.first(where: \.isReadable)?.version,
              seen.map({ ReleaseNotes.isOlder($0, than: newest) }) ?? true else { return }
        if let visitStart { previousSeen = visitStart }
        seen = newest
    }
}

/// The versions between where the person is and the newest one. Nothing from before that: it is already in use, or was read.
struct ReleasePath: Equatable {
    enum Start: Equatable {
        case installed(String), seen(String)

        var version: String { switch self { case .installed(let version), .seen(let version): version } }
    }

    enum Row: Equatable, Identifiable {
        case release(ToolRelease)
        /// Small-fix versions in a row, right above the release that follows; the newest one names the row.
        case minors(count: Int, newest: String)
        /// Where the path starts. The version in use comes with its release when the notes are known; one seen before is only
        /// a mark.
        case start(Start, ToolRelease?)

        var id: String {
            switch self {
            case .release(let release): release.version
            case .minors(_, let newest): "minors-" + newest
            case .start(_, let release): release?.version ?? "start"
            }
        }

        /// The release a click on this row chooses.
        var release: ToolRelease? {
            switch self {
            case .release(let release): release
            case .start(_, let release): release
            case .minors: nil
            }
        }
    }

    let start: Start?
    /// Newest first, as the list shows them.
    let rows: [Row]
    /// nil when the tool is not installed or gave no version.
    let installed: String?
    /// The newest version, small or not.
    let newest: String?
    /// Nothing newer than what is installed.
    let isUpToDate: Bool

    /// The version whose text is on screen: the chosen one while it is still listed, otherwise the newest when it is in use,
    /// however small, or the newest with features. nil when there is none, as when every newer version is a small one.
    let selected: ToolRelease?

    /// Everything a click or an arrow key can reach, newest first.
    var choices: [ToolRelease] { rows.compactMap(\.release) }
    /// Those after the start, newest first.
    var stops: [ToolRelease] { rows.compactMap { if case .release(let release) = $0 { release } else { nil } } }

    init(_ history: ToolHistory, installed: String?, chosen: String? = nil) {
        let releases = history.releases
        let newest = releases.first?.version
        self.installed = installed
        self.newest = newest
        // GitHub can call a version its latest before the list has it.
        let latest = history.latestTag.flatMap(ReleaseRules.version(in:))
        let isUpToDate = if let installed, let newest {
            [newest, latest].allSatisfy { $0.map { !ReleaseNotes.isOlder(installed, than: $0) } ?? true }
        } else { false }
        // What lies between the installed version and the newest is what an update would bring. With the newest in use it is
        // what came since the last visit, and on a first visit the version in use alone.
        let start: Start? = if let installed, newest != nil {
            isUpToDate ? history.previousSeen.map(Start.seen) ?? .installed(installed) : .installed(installed)
        } else { nil }
        /// The newest version, in use: shown whatever is in it.
        func isInUse(_ release: ToolRelease) -> Bool { isUpToDate && release.version == installed && release.isReadable }
        // Nothing to start from, as when the tool is not installed: the last few.
        let last = releases.filter { $0.isReadable && !$0.isMinor }.prefix(ReleaseRules.recent).last?.version
        func isOnPath(_ release: ToolRelease) -> Bool {
            if let start { return ReleaseNotes.isOlder(start.version, than: release.version) }
            return last.map { !ReleaseNotes.isOlder(release.version, than: $0) } ?? true
        }
        var rows: [Row] = [], minors: [String] = []
        for release in releases where isOnPath(release) {
            if release.isMinor, !isInUse(release) {
                minors.append(release.version)
            } else if release.isReadable {
                if let newest = minors.first { rows.append(.minors(count: minors.count, newest: newest)) }
                minors = []
                rows.append(.release(release))
            }
        }
        if let newest = minors.first { rows.append(.minors(count: minors.count, newest: newest)) }
        switch start {
        case .installed(let version): rows.append(.start(.installed(version), releases.first { $0.version == version && $0.isReadable }))
        case .seen(let version): rows.append(.start(.seen(version), nil))
        case nil: break
        }
        let choices = rows.compactMap(\.release)
        self.isUpToDate = isUpToDate
        self.start = start
        self.rows = rows
        selected = choices.first { $0.version == chosen } ?? choices.first { !$0.isMinor || isInUse($0) }
    }
}

// MARK: - Reading GitHub

/// Asks GitHub which versions there are. Signed in to nothing: only public pages, no cookies, no cache.
struct ReleaseFeed: Sendable {
    typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// What one check found. The model adds it to whatever it holds by then, so a digest written meanwhile is kept.
    struct Answer: Equatable, Sendable {
        var latestTag: String
        /// nil when nothing changed since the last complete check.
        var releases: [ToolRelease]?
        var absent: Set<String> = []
    }

    enum Failure: Error { case unexpectedAnswer }

    /// Notes read in one check, one request each. The API gives an address 60 requests an hour, and a company's Macs may
    /// share one address.
    static let notesPerCheck = 10

    let load: Load

    func check(_ tool: ReleaseTool, known: ToolHistory) async throws -> Answer {
        let tag = try await latestTag(tool)
        if tag == known.latestTag, known.isComplete { return Answer(latestTag: tag) }
        return switch tool {
        case .claudeCode: try await list(tool, latestTag: tag)
        case .gptCLI: try await tags(tool, known: known, latestTag: tag)
        }
    }

    /// The page `releases/latest` answers with a redirect to the newest release. It is read, never followed, and it is not
    /// counted against the API's limit, so this is all a day without a new version costs.
    private func latestTag(_ tool: ReleaseTool) async throws -> String {
        var request = URLRequest(url: tool.allReleases.appending(path: "latest"))
        request.httpMethod = "HEAD"
        let (_, response) = try await load(request)
        let prefix = tool.allReleases.absoluteString + "/tag/"
        guard let response = response as? HTTPURLResponse, (301...308).contains(response.statusCode),
              let location = response.value(forHTTPHeaderField: "Location"), location.hasPrefix(prefix),
              case let tag = String(location.dropFirst(prefix.count)), tag.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil
        else { throw Failure.unexpectedAnswer }
        return tag
    }

    /// Claude Code: one list with every text in it.
    private func list(_ tool: ReleaseTool, latestTag: String) async throws -> Answer {
        let raw: [RawRelease] = try await api(tool, "releases", [URLQueryItem(name: "per_page", value: "\(ReleaseRules.kept)")])
        let releases = raw.compactMap { release(tool, $0) }
        guard !releases.isEmpty else { throw Failure.unexpectedAnswer }
        return Answer(latestTag: latestTag, releases: releases)
    }

    /// The GPT CLI: its release list is tens of megabytes, nearly all of it pre-releases and files. Every tag comes in one
    /// short answer instead, and the notes one by one for the versions that bring features and for the newest.
    private func tags(_ tool: ReleaseTool, known: ToolHistory, latestTag: String) async throws -> Answer {
        let raw: [RawTag] = try await api(tool, "git/matching-refs/tags/\(tool.tagPrefix)")
        let all = raw.compactMap { ref in
            ref.ref.wholeMatch(of: /refs\/tags\/rust-v([0-9]+\.[0-9]+\.[0-9]+)/).map { ToolRelease(version: String($0.1), isMinor: ReleaseRules.isPatch(String($0.1), of: tool)) }
        }
        guard !all.isEmpty else { throw Failure.unexpectedAnswer }
        let kept = ReleaseRules.newestFirst(all).prefix(ReleaseRules.kept)
        let read = Set(known.releases.filter(\.isReadable).map(\.version))
        // The list can be ahead of what GitHub calls the latest.
        let newest = [ReleaseRules.version(in: latestTag), kept.first?.version]
        let missing = kept.filter { (!$0.isMinor || newest.contains($0.version)) && !read.contains($0.version) }.map(\.version)
        // Newest first, those that had no text last time after the rest.
        let queue = missing.filter { !known.absent.contains($0) } + missing.filter(known.absent.contains)
        let found = await withTaskGroup(of: (String, ToolRelease?)?.self) { group in
            for version in queue.prefix(Self.notesPerCheck) {
                group.addTask {
                    do {
                        let raw: RawRelease? = try await apiIfPresent(tool, "releases/tags/\(tool.tagPrefix)\(version)")
                        return (version, raw.flatMap { release(tool, $0) }.flatMap { $0.isReadable ? $0 : nil })
                    } catch {
                        // Over the limit halfway, which a whole office behind one address shares: what came is kept and the
                        // rest is left for the next check. Starting over each time might never get through.
                        return nil
                    }
                }
            }
            return await group.reduce(into: [String: ToolRelease?]()) { all, one in if let one { all[one.0] = .some(one.1) } }
        }
        guard !found.isEmpty || queue.isEmpty else { throw Failure.unexpectedAnswer }
        let releases = kept.map { (found[$0.version] ?? nil) ?? $0 }
        return Answer(latestTag: latestTag, releases: releases, absent: Set(found.filter { $0.value == nil }.keys))
    }

    // MARK: Answers

    private struct RawRelease: Decodable {
        let tag_name: String
        let published_at: String?
        let body: String?
    }

    private struct RawTag: Decodable { let ref: String }

    /// Without a text while GitHub's is still empty or only a link to the code, so that a later check reads it.
    private func release(_ tool: ReleaseTool, _ raw: RawRelease) -> ToolRelease? {
        guard raw.tag_name.hasPrefix(tool.tagPrefix), let version = ReleaseRules.version(in: raw.tag_name),
              let published = raw.published_at.flatMap(UsageParser.date(iso:)) else { return nil }
        let notes = ReleaseRules.notes(raw.body ?? "", of: tool)
        guard notes.split(separator: "\n").contains(where: { !$0.allSatisfy(\.isWhitespace) && !$0.contains("/compare/") }) else { return ToolRelease(version: version, publishedAt: published, isMinor: false) }
        return ToolRelease(version: version, publishedAt: published, isMinor: ReleaseRules.isMinor(notes) || ReleaseRules.isPatch(version, of: tool),
                           fixCount: ReleaseRules.fixCount(notes, of: tool), summary: .notes(notes))
    }

    private func api<Value: Decodable>(_ tool: ReleaseTool, _ path: String, _ query: [URLQueryItem] = []) async throws -> Value {
        guard let value: Value = try await apiIfPresent(tool, path, query) else { throw Failure.unexpectedAnswer }
        return value
    }

    /// nil for a 404; any other answer than 200, such as the limit's 403, is an error.
    private func apiIfPresent<Value: Decodable>(_ tool: ReleaseTool, _ path: String, _ query: [URLQueryItem] = []) async throws -> Value? {
        var url = URL(string: "https://api.github.com/repos/\(tool.repository)/\(path)")!
        if !query.isEmpty { url.append(queryItems: query) }
        let (data, response) = try await load(URLRequest(url: url))
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(Value.self, from: data)
        case 404: return nil
        default: throw Failure.unexpectedAnswer
        }
    }
}

extension ReleaseFeed {
    static let live = ReleaseFeed(load: loader())

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        // The app's name, without which GitHub refuses, and nothing about the Mac or the person: left alone, the system adds
        // its version and the person's languages.
        configuration.httpAdditionalHeaders = ["User-Agent": "Macbak", "Accept-Language": "en"]
        return configuration
    }

    /// - Parameter protocols: stand-ins for the network in tests, which still go through this session's settings.
    static func loader(protocols: [AnyClass] = []) -> Load {
        let configuration = configuration()
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        return { try await session.data(for: $0) }
    }

    /// Every redirect is an answer to read, not a place to go.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

extension ToolHistory {
    /// Adds what a check found. A version already read keeps what it has, a digest or a try at one.
    mutating func merge(_ answer: ReleaseFeed.Answer, at date: Date) {
        latestTag = answer.latestTag
        checkedAt = date
        guard let found = answer.releases else { return }
        absent = answer.absent
        var byVersion = Dictionary(releases.map { ($0.version, $0) }) { first, _ in first }
        for release in found where byVersion[release.version]?.isReadable != true { byVersion[release.version] = release }
        releases = Array(ReleaseRules.newestFirst(Array(byVersion.values)).prefix(ReleaseRules.kept))
    }

    /// Whether to ask again: `gap` since the last answer and an hour since the last try. A time in the future is a clock
    /// that was set back, and counts as no time at all.
    func isDue(gap: TimeInterval, now: Date) -> Bool {
        func passed(_ date: Date?, _ gap: TimeInterval) -> Bool { date.map { !(0..<gap).contains(now.timeIntervalSince($0)) } ?? true }
        return passed(checkedAt, gap) && passed(triedAt, ToolReleases.hour)
    }
}

// MARK: - The file

/// Everything the screen knows about both tools, in one file. Digests cost the person's limit, so they are kept.
/// - Important: The file is each app's own. The public Macbak and a company's edition can run side by side, and each writes
///   the whole file from memory: sharing one, either would undo what the other had noted as digested.
struct ReleaseStore: Sendable {
    struct Saved: Codable, Equatable, Sendable {
        var schemaVersion = 1
        /// The screen was opened once. Until then GitHub is not asked anything.
        var hasOpened = false
        /// One digest failed: the rest would most likely fail the same way, so nothing more starts until the person asks.
        var halt: DigestProblem?
        /// By `ReleaseTool.rawValue`.
        var tools: [String: ToolHistory] = [:]
    }

    enum State: Equatable, Sendable {
        case none
        /// Damaged, or written by another version of Macbak.
        case unreadable
        case saved(Saved)
    }

    let url: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, app: String = Bundle.main.bundleIdentifier ?? "Macbak") {
        url = home.appending(path: "Library/Application Support/Macbak/ai-updates-\(app).json")
    }

    func load() -> State {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return .none }
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.schemaVersion == Saved().schemaVersion else { return .unreadable }
        return .saved(saved)
    }

    func save(_ saved: Saved) -> Bool {
        guard let data = try? JSONEncoder().encode(saved),
              (try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil
        else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

// MARK: - The model

/// What the 'AI 업데이트' screen shows: which versions there are, where the person is among them, and the Korean digest of
/// each, written by their own Claude Code while they look at the screen.
/// - Important: Digests are off by default, since each one uses a little of the person's Claude limit. GitHub is asked only
///   after the screen was opened once.
@MainActor
@Observable
final class ToolReleases {
    /// What it does outside itself, so tests and snapshots neither reach the network nor start a program.
    struct Actions: Sendable {
        var check: @Sendable (_ tool: ReleaseTool, _ known: ToolHistory) async throws -> ReleaseFeed.Answer
        var installedVersion: @Sendable (_ tool: ReleaseTool) async -> String?
        var connection: @Sendable () async -> ClaudeConnection
        var digest: @Sendable (_ tool: ReleaseTool, _ version: String, _ notes: String) async -> DigestOutcome
    }

    /// What the text side shows for a version.
    enum Page: Equatable {
        case digest(ReleaseDigest)
        /// Asking Claude Code whether the person is signed in.
        case asking
        case connect(ClaudeConnection)
        case off
        case writing
        case failed(DigestProblem)
    }

    private struct Key: Hashable {
        let tool: ReleaseTool
        let version: String
    }

    /// Digests written at the same time: the first screen fills sooner, and the limit is not spent in one burst.
    static let writers = 3
    nonisolated static let hour: TimeInterval = 3_600
    nonisolated static let day: TimeInterval = 86_400

    /// The tool on screen.
    private(set) var tool = ReleaseTool.claudeCode
    private(set) var isOn: Bool
    private(set) var connection = ClaudeConnection.unknown
    private var saved: ReleaseStore.Saved
    /// No entry until the program was asked; nil when it is not installed or gave no version.
    private var installed: [ReleaseTool: String?] = [:]
    /// The version chosen in each tool; none means the newest.
    private var chosen: [ReleaseTool: String] = [:]
    private var checking: Set<ReleaseTool> = []
    private var writing: Set<Key> = []
    private var isAsking = false
    private var isShown = false

    @ObservationIgnored private var askingInstalled: Set<ReleaseTool> = []
    /// `ToolHistory.seen` of each tool when this visit began.
    @ObservationIgnored private var seenBefore: [String: String] = [:]
    @ObservationIgnored private var hourly: Task<Void, Never>?
    @ObservationIgnored private let store: ReleaseStore?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let actions: Actions
    @ObservationIgnored private let now: @Sendable () -> Date

    static let switchKey = "aiUpdates.digests"

    /// - Parameters:
    ///   - store: nil keeps everything in memory (snapshots).
    ///   - defaults: keeps the switch; nil keeps it in memory.
    init(store: ReleaseStore? = ReleaseStore(), defaults: UserDefaults? = .standard, actions: Actions = .live, now: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.defaults = defaults
        self.actions = actions
        self.now = now
        isOn = defaults?.bool(forKey: Self.switchKey) ?? false
        switch store?.load() {
        case .saved(let saved): self.saved = saved
        case .unreadable:
            // Which versions were already digested is lost with the file. Starting over would spend the limit on them again,
            // so that waits for the person to turn it on.
            saved = ReleaseStore.Saved()
            isOn = false
            defaults?.set(false, forKey: Self.switchKey)
        case ReleaseStore.State.none?, nil: saved = ReleaseStore.Saved()
        }
    }

    // MARK: Reading

    func history(_ tool: ReleaseTool) -> ToolHistory { saved.tools[tool.rawValue] ?? ToolHistory() }
    func path(_ tool: ReleaseTool) -> ReleasePath { ReleasePath(history(tool), installed: installed[tool] ?? nil, chosen: chosen[tool]) }
    var selected: ToolRelease? { path(tool).selected }

    /// The list is on its way. Not shown yet means not asked for yet, which is not a failure either.
    var isLoading: Bool { checking.contains(tool) || !isShown }

    /// New versions in both tools, for the sidebar.
    var newCount: Int { ReleaseTool.allCases.reduce(0) { $0 + newCount($1) } }

    /// 0 until the program was asked for its version, so a count does not appear and then shrink.
    func newCount(_ tool: ReleaseTool) -> Int {
        installed[tool].map { ReleaseRules.newCount(history(tool), installed: $0) } ?? 0
    }

    func page(_ release: ToolRelease) -> Page {
        // A digest that is there is shown whatever became of the connection or the switch.
        if let digest = release.digest { return .digest(digest) }
        if writing.contains(Key(tool: tool, version: release.version)) { return .writing }
        switch connection {
        // Not asked yet is not a failure, as in `isLoading`.
        case .unknown: return isAsking || !isShown ? .asking : .failed(.unreadable)
        case .missing, .signedOut, .notSubscription: return .connect(connection)
        case .ready: break
        }
        guard isOn else { return .off }
        if case .failed(_, let problem) = release.summary { return .failed(problem) }
        return saved.halt.map(Page.failed) ?? .writing
    }

    /// The line under a version in the list; nil when there is nothing to say yet.
    func note(_ release: ToolRelease) -> String? {
        if writing.contains(Key(tool: tool, version: release.version)) { return "요약하는 중" }
        return switch release.summary {
        case .digest(let digest): digest.title
        case .failed: "요약하지 못함"
        case .none, .notes: nil
        }
    }

    // MARK: What the screen says

    /// The screen came into view or left it: its window opened, closed, or was covered.
    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        guard shown else { return }
        seenBefore = saved.tools.compactMapValues(\.seen)
        saved.hasOpened = true
        markSeen()
        save()
        askPrograms()
        for tool in ReleaseTool.allCases { check(tool, after: Self.hour) }
    }

    /// Macbak came forward again: the person may have signed in or updated a tool in the meantime.
    func becameActive() {
        if isShown { askPrograms() }
    }

    func show(_ tool: ReleaseTool) {
        guard tool != self.tool else { return }
        self.tool = tool
        if isShown { markSeen(); save() }
        write()
    }

    func select(_ version: String) {
        chosen[tool] = version
        write()
    }

    func selectOlder() { step(1) }
    func selectNewer() { step(-1) }

    /// - Parameter count: along `ReleasePath.choices`, which run from new to old.
    private func step(_ count: Int) {
        let path = path(tool), choices = path.choices
        let index = choices.firstIndex { $0.version == path.selected?.version }.map { $0 + count } ?? 0
        if choices.indices.contains(index) { select(choices[index].version) }
    }

    /// '다시 시도', for a list that did not come or a digest that failed.
    func retry() {
        guard let selected else { return check(tool, after: nil) }
        saved.halt = nil
        save()
        // One being written keeps the mark it was started with, on disk too.
        if case .failed(let notes, _) = selected.summary, !writing.contains(Key(tool: tool, version: selected.version)) {
            change(tool, selected.version, to: .notes(notes))
        }
        ask()
    }

    func setOn(_ on: Bool) {
        isOn = on
        defaults?.set(on, forKey: Self.switchKey)
        if on, saved.halt != nil { saved.halt = nil; save() }
        write()
    }

    // MARK: Checking

    /// Looks every hour whether a day has passed since the last answer, as `GitHubUpdate` does.
    func start() {
        guard hourly == nil else { return }
        hourly = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(Self.hour))
            }
        }
    }

    func tick() {
        for tool in ReleaseTool.allCases {
            check(tool, after: Self.day)
            askInstalledIfCounted(tool)
        }
    }

    /// - Parameter gap: seconds since the last answer before it asks again; nil asks now.
    private func check(_ tool: ReleaseTool, after gap: TimeInterval?) {
        let known = history(tool)
        guard saved.hasOpened, !checking.contains(tool), gap.map({ known.isDue(gap: $0, now: now()) }) ?? true else { return }
        checking.insert(tool)
        saved.tools[tool.rawValue, default: ToolHistory()].triedAt = now()
        save()
        Task {
            let answer = try? await actions.check(tool, known)
            checking.remove(tool)
            // Offline or over the limit: the list from before stays, and the other tool's answer is its own.
            guard let answer else { return }
            // Into what is there now, not into `known`: a digest may have been written meanwhile.
            saved.tools[tool.rawValue, default: ToolHistory()].merge(answer, at: now())
            if isShown, tool == self.tool { markSeen() }
            save()
            askInstalledIfCounted(tool)
            write()
        }
    }

    /// The path is on screen, so its newest version has been shown.
    private func markSeen() {
        saved.tools[tool.rawValue]?.markSeen(visitStart: seenBefore[tool.rawValue])
    }

    @discardableResult
    private func save() -> Bool { store?.save(saved) ?? true }

    // MARK: Asking the programs

    private func askPrograms() {
        ReleaseTool.allCases.forEach(askInstalled)
        ask()
    }

    private func askInstalled(_ tool: ReleaseTool) {
        guard askingInstalled.insert(tool).inserted else { return }
        Task {
            let version = await actions.installedVersion(tool)
            // Updated since: what was chosen before gives way to the version now in use.
            if let before = installed[tool], before != version { chosen[tool] = nil }
            installed[tool] = .some(version)
            askingInstalled.remove(tool)
            write()
        }
    }

    /// Off screen only the sidebar's count needs the installed version, and only when something could be counted: whatever is
    /// newer than what was seen, or anything at all in a tool that was never shown.
    private func askInstalledIfCounted(_ tool: ReleaseTool) {
        if ReleaseRules.newCount(history(tool), installed: "0.0.0") > 0 { askInstalled(tool) }
    }

    private func ask() {
        guard !isAsking else { return }
        isAsking = true
        Task {
            connection = await actions.connection()
            isAsking = false
            write()
        }
    }

    // MARK: Writing digests

    /// Starts what may start: only on screen, switched on and connected, the version shown first and then the newest five
    /// of the path. Where the path ends may be about to change while the program is asked for its version.
    private func write() {
        while isShown, isOn, connection == .ready, !askingInstalled.contains(tool), saved.halt == nil, writing.count < Self.writers, let next = nextToWrite() {
            begin(next.version, notes: next.notes)
        }
    }

    private func nextToWrite() -> (version: String, notes: String)? {
        let path = path(tool), stops = Set(path.stops.map(\.version))
        // One whose text is still to come keeps its place, so that it does not make six when it arrives.
        let newest = history(tool).releases.filter { !$0.isMinor }.prefix(ReleaseRules.recent).filter { stops.contains($0.version) }
        for release in [path.selected].compactMap({ $0 }) + newest {
            if case .notes(let notes) = release.summary { return (release.version, notes) }
        }
        return nil
    }

    private func begin(_ version: String, notes: String) {
        let tool = tool, key = Key(tool: tool, version: version)
        func fail(_ problem: DigestProblem) {
            saved.halt = problem
            change(tool, version, to: .failed(notes: notes, problem: problem))
        }
        // On disk before it starts: once per version, whatever happens to the app or the disk afterwards.
        guard change(tool, version, to: .failed(notes: notes, problem: .interrupted)) else { return fail(.notSaved) }
        writing.insert(key)
        Task {
            let outcome = await actions.digest(tool, version, notes)
            writing.remove(key)
            switch outcome {
            case .digest(let digest): change(tool, version, to: .digest(digest))
            case .refused: fail(.refused)
            case .unreadable: fail(.unreadable)
            case .notConnected(let state):
                connection = state
                change(tool, version, to: .notes(notes))
            }
            write()
        }
    }

    /// - Returns: whether the change is on disk.
    @discardableResult
    private func change(_ tool: ReleaseTool, _ version: String, to summary: ToolRelease.Summary) -> Bool {
        guard let index = saved.tools[tool.rawValue]?.releases.firstIndex(where: { $0.version == version }) else { return false }
        saved.tools[tool.rawValue]!.releases[index].summary = summary
        return save()
    }
}

extension ToolReleases.Actions {
    static let live = Self(
        check: { tool, known in try await ReleaseFeed.live.check(tool, known: known) },
        installedVersion: { tool in await onOwnThread { ToolPrograms().installedVersion(tool) } },
        connection: { await onOwnThread { ToolPrograms().connection() } },
        digest: { tool, version, notes in await onOwnThread { ToolPrograms().digest(tool, version, notes: notes) } })
}

// MARK: - Examples

extension ToolReleases {
    /// The screen's states, for snapshots.
    enum Sample: String, CaseIterable { case ready, missing, signedout, apikey, off, writing, failed, offline, narrow, many, latest }

    /// A model that keeps nothing, reaches nothing and shows example versions.
    static func sample(_ sample: Sample) -> ToolReleases {
        let model = ToolReleases(store: nil, defaults: nil, actions: Actions(
            check: { _, _ in throw ReleaseFeed.Failure.unexpectedAnswer }, installedVersion: { _ in nil }, connection: { .unknown },
            digest: { _, _, _ in .unreadable }))
        model.isShown = true
        model.isOn = sample != .off
        model.connection = switch sample {
        case .missing: .missing
        case .signedout: .signedOut
        case .apikey: .notSubscription
        default: .ready
        }
        guard sample != .offline else { return model }
        model.tool = .gptCLI
        var releases = ToolRelease.samples
        if sample == .many {
            // Thirty in a row, back to the installed one.
            let written = releases.filter { $0.digest != nil }
            releases = (0..<30).map { index in
                ToolRelease(version: "0.\(180 - index).0", publishedAt: written[0].publishedAt?.addingTimeInterval(-86_400 * 3 * Double(index)),
                            isMinor: false, fixCount: 6, summary: written[index % written.count].summary)
            }
        }
        // The newest is in use and only fixed something small.
        if sample == .latest {
            releases.insert(ToolRelease(version: "0.180.1", publishedAt: releases[0].publishedAt, isMinor: true, fixCount: 1, summary: .digest(ReleaseDigest(
                kind: .model, title: "Bedrock에서도 GPT-6.3 Astra를 씁니다", line: "Google Vertex AI에서도 됩니다.",
                fixes: ["지원하지 않는 추론 옵션이 목록에 보이던 문제"]))), at: 0)
        }
        let hasDigests = ![.missing, .signedout, .apikey, .off].contains(sample)
        for index in releases.indices where !hasDigests || (index == 0 && [.writing, .failed].contains(sample)) {
            releases[index].summary = hasDigests ? .failed(notes: "", problem: .refused) : .notes("")
        }
        if sample == .writing { model.writing = [Key(tool: .gptCLI, version: releases[0].version)] }
        model.saved.tools[ReleaseTool.gptCLI.rawValue] = ToolHistory(releases: releases)
        let installed = switch sample {
        case .many: "0.151.0"
        case .latest: "0.180.1"
        default: "0.176.0"
        }
        model.installed = [.gptCLI: installed, .claudeCode: nil]
        // The other kinds of picture: keys here, before and after there.
        if sample == .narrow { model.select("0.177.0") }
        if sample == .many { model.select("0.176.0") }
        return model
    }
}

extension ToolRelease {
    /// Real versions of the GPT CLI, with the digests written for the design.
    static let samples: [ToolRelease] = {
        func day(_ month: Int, _ day: Int) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))! }
        func tag(_ version: String) -> ToolRelease { ToolRelease(version: version, isMinor: true) }
        return [
            ToolRelease(version: "0.180.0", publishedAt: day(12, 23), isMinor: false, fixCount: 6, summary: .digest(ReleaseDigest(
                kind: .command, title: "명령어에서 추론 강도를 바로 정합니다", line: "`codex exec`와 `codex review`에서 씁니다.",
                visual: .init(style: .command, items: [.init(label: "이번 실행만 높게", after: "codex exec --effort high")]),
                details: ["이 Mac에서 돌리면 `--verbosity`와 `--reasoning-summary`도 됩니다"],
                others: [.init(kind: .safety, title: "자동 승인 검토", line: "조건에 맞는 `workspace-write` 세션은 승인 요청을 자동으로 검토합니다."),
                         .init(kind: .display, title: "작업 중에도 이어 가기", line: "답을 만드는 동안 새 세션을 열고, 다른 대화를 잇고, 설정을 엽니다.")],
                fixes: ["대화를 일부만 불러왔을 때 `/export`에서 메시지가 빠지던 문제", "끊긴 클라우드 대화를 다시 열면 보낸 메시지를 또 보내던 문제"]))),
            ToolRelease(version: "0.179.0", publishedAt: day(12, 18), isMinor: false, fixCount: 6, summary: .digest(ReleaseDigest(
                kind: .shortcut, title: "사이드바를 숨기고 대화만 봅니다", line: "쓰던 글은 그대로 남습니다.",
                visual: .init(style: .keys, items: [.init(label: "차례로 누르기", after: "Ctrl+X O")]),
                others: [.init(kind: .shortcut, title: "Vim 동작으로 복사", line: "선택 모드에서 대화를 복사하고 `Enter`로 링크를 엽니다."),
                         .init(kind: .file, title: "사이드바에서 파일 열기", line: "파일을 바로 열거나 Finder에서 보여 줍니다.")],
                fixes: ["일시 오류 뒤 MCP 도구가 돌아오지 않던 문제"]))),
            tag("0.178.1"),
            ToolRelease(version: "0.178.0", publishedAt: day(12, 16), isMinor: false, fixCount: 6, summary: .digest(ReleaseDigest(
                kind: .model, title: "기본 모델이 GPT-6.3 Astra로 바뀝니다", line: "모델을 정해 두지 않은 새 대화에 적용됩니다.",
                visual: .init(style: .value, items: [.init(label: "새 대화의 기본 모델", after: "GPT-6.3 Astra")]),
                details: ["조건에 맞는 개인과 비즈니스 계정만 해당합니다"],
                others: [.init(kind: .safety, title: "지출 알림", line: "한도의 70%와 85%에서 알림을 받습니다."),
                         .init(kind: .command, title: "`/goal`", line: "`/goal`만 먼저 입력하고 할 일을 이어서 보냅니다.")],
                fixes: ["`codex exec resume`이 저장한 모델과 추론 강도를 잊던 문제"]))),
            ToolRelease(version: "0.177.0", publishedAt: day(12, 11), isMinor: false, fixCount: 6, summary: .digest(ReleaseDigest(
                kind: .shortcut, title: "Vim 모드에서 숫자를 붙여 씁니다", line: "`P`, `X`, `S`도 새로 됩니다.",
                visual: .init(style: .keys, items: [.init(label: "세 단어 앞으로", after: "3 w"), .init(label: "두 줄 지우기", after: "2 d d")]),
                others: [.init(kind: .connection, title: "플러그인 찾기", line: "클라우드에서 `/plugins`로 설치한 플러그인을 찾습니다."),
                         .init(kind: .display, title: "대화 오가기", line: "다른 대화에 다녀와도 진행 중인 출력과 쓰던 글이 남습니다.")],
                fixes: ["자동 압축 중에 보낸 말이 다음 요청에 빠지던 문제"]))),
            ToolRelease(version: "0.176.0", publishedAt: day(12, 11), isMinor: false, fixCount: 6, summary: .digest(ReleaseDigest(
                kind: .safety, title: "승인 요청이 사용자에게 바로 옵니다", line: "자동 검토는 `approvals_reviewer`로 다시 켭니다.",
                visual: .init(style: .change, items: [.init(label: "승인 요청을 먼저 보는 쪽", before: "자동 검토", after: "사용자")]),
                others: [.init(kind: .display, title: "보관한 대화 찾기", line: "보관한 대화를 검색하고 `R`을 눌러 되살립니다."),
                         .init(kind: .file, title: "그림 여러 장 붙이기", line: "그림 파일 여러 장을 한 번에 붙여 넣습니다.")],
                fixes: ["대화를 옮기면 답의 일부가 빠지던 문제"]))),
            ToolRelease(version: "0.175.0", publishedAt: day(12, 9), isMinor: false, fixCount: 6, summary: .notes("")),
            ToolRelease(version: "0.174.0", publishedAt: day(12, 4), isMinor: false, fixCount: 6, summary: .notes("")),
        ]
    }()
}
