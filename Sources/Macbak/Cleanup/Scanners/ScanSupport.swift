import Foundation

/// What every scanner reads besides the disk, collected once per scan. AppKit facts are gathered on the main actor
/// first, so scanners stay plain functions that run off it.
struct ScanContext: Sendable {
    let home: URL
    let now: Date
    /// nil when `lsof` failed: then nothing counts as unused.
    let openFiles: OpenFiles?
    let runningBundleIDs: Set<String>
    /// Bundle ids, among the cache folder names, that LaunchServices knows an installed app for.
    let installedBundleIDs: Set<String>
    /// The ages picked in Settings when the scan started; the whole scan judges by them.
    var ages = CleanupAges()
    /// Where borrowers between build caches are remembered; nil keeps none (tests, snapshots).
    var borrowerMemory: BorrowerMemory?
    /// When the expanded scan stops judging: every walk and git call it makes ends by then. nil for the usual scan.
    var deadline: ContinuousClock.Instant?
    /// What this Mac is used for, for what the screens show; no scanner judges by it.
    var environment = WorkEnvironment()
    /// The folders a person approved as choices (`UserRuleStore`), as read when the scan started.
    var userRules: Set<String> = []
    /// The programs an earlier scan this session saw holding a rule's folder open, by row id (`CleanupCoordinator.heldBy`).
    var heldBefore: [String: [String]] = [:]
    /// The names of the processes running when the scan started; nil when they could not be read.
    var runningNames: Set<String>?
    /// When each process running at the scan started, from the same reading: a holder's pid is tied to its launch by it.
    var processStarts: [Int32: Date] = [:]
    /// The names this build's edition protects besides the built-in ones; tests hand in their own to the general scan.
    var managed = ManagedList.bundled
}

enum ScanSupport {
    static let minimumBytes: Int64 = 1_048_576

    /// `fixed`, cut to what is left before `deadline` and zero once it has passed; `fixed` alone without one.
    static func budget(_ fixed: Duration, until deadline: ContinuousClock.Instant?, clock: ContinuousClock = ContinuousClock()) -> Duration {
        guard let deadline else { return fixed }
        return max(.zero, min(fixed, deadline - clock.now))
    }

    /// The folder with every link resolved, which is the form the path guard accepts; nil when it does not exist.
    /// - Important: nil also when the folder is reached through a link (say `~/Library/Caches` pointing elsewhere), so a
    ///   linked root is never scanned, let alone cleaned.
    static func resolved(_ home: URL, _ relative: String) -> URL? {
        let url = home.appending(path: relative)
        guard let real = PathGuard.realPath(url), PathGuard.isTrusted(url, resolvedTo: real) else { return nil }
        return URL(fileURLWithPath: real, isDirectory: true)
    }

    /// nil, which is not empty, when the folder cannot be listed or leads into the Music or TV app's store. A caller that
    /// judges by the list keeps what it judges; one that only looks for items finds none there.
    static func children(of folder: URL) -> [URL]? {
        SpaceMap.leadsIntoMediaStore(folder) ? nil : try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    /// A folder's entries as targets, links left out. The path guard refuses a link anywhere on a target's path, so one
    /// link among the entries (Homebrew keeps one beside each download) made every run skip the whole row. A
    /// link is a few bytes; it stays, dangling, until its tool tidies up.
    static func removals(of children: [URL], root: URL) -> [CleanupTarget] {
        children.filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true }.map { removal($0, root: root) }
    }

    static func removal(_ item: URL, root: URL) -> CleanupTarget {
        CleanupTarget(path: item, root: root, identity: FileIdentity.of(item.path(percentEncoded: false)), action: .removeItem)
    }

    /// Whether a process has anything open below any of `paths`; nil without a snapshot.
    static func isOpen(_ context: ScanContext, _ paths: [URL]) -> Bool? {
        guard let open = context.openFiles else { return nil }
        return paths.contains { open.anyOpen(under: $0.path(percentEncoded: false)) }
    }

    /// The programs holding any of `paths` open, for a row's reason: each once, sorted, at most `limit`. With no limit,
    /// every one, a nameless one as `OpenFiles.unnamed`: what a guard is built from must leave none out.
    static func holders(_ context: ScanContext, _ paths: [URL], limit: Int? = 3) -> [String] {
        guard let open = context.openFiles else { return [] }
        let names = Set(paths.flatMap { open.holders(under: $0.path(percentEncoded: false), keepUnnamed: limit == nil) }).sorted()
        return limit.map { Array(names.prefix($0)) } ?? names
    }

    /// The processes holding any of `paths` open, each once.
    static func holderPIDs(_ context: ScanContext, _ paths: [URL]) -> [Int32] {
        guard let open = context.openFiles else { return [] }
        return Set(paths.flatMap { open.holderPIDs(under: $0.path(percentEncoded: false)) }).sorted()
    }

    /// "~/dev/project" for row details.
    static func display(_ path: String, home: URL) -> String {
        let homePath = home.path(percentEncoded: false)
        let trimmed = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        return path.hasPrefix(trimmed + "/") ? "~" + path.dropFirst(trimmed.count) : path
    }

    static func ago(_ date: Date?, now: Date) -> String {
        guard let date else { return "사용 시각 모름" }
        let days = Int(now.timeIntervalSince(date) / 86_400)
        return days < 1 ? "오늘 사용" : "\(days)일 전 사용"
    }
}
