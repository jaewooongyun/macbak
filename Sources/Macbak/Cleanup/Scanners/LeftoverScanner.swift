import Darwin
import Foundation
import os

/// An app built for a simulator: an iOS-family bundle (`Info.plist` at its top, no `Contents/`) whose platforms are all
/// simulators and whose executable is there. No device or Mac can install it, and the next build makes it again; a device
/// build, a Mac app, an `.ipa`, `.apk` or `.aab` may be a release kept on purpose and is never one.
enum SimulatorBuild {
    static let platforms: Set<String> = ["iPhoneSimulator", "AppleTVSimulator", "WatchSimulator", "XRSimulator"]
    /// Mach-O and universal binary magic numbers, as the first four bytes read on this Mac.
    static let magics: Set<UInt32> = [0xfeedfacf, 0xfeedface, 0xcafebabe, 0xbebafeca, 0xcffaedfe, 0xcefaedfe]

    static func isBuild(_ bundle: URL) -> Bool {
        guard bundle.pathExtension.lowercased() == "app" else { return false }
        let path = bundle.path(percentEncoded: false).hasSuffix("/") ? String(bundle.path(percentEncoded: false).dropLast()) : bundle.path(percentEncoded: false)
        var info = stat()
        if lstat(path + "/Contents", &info) == 0 { return false }
        guard lstat(path + "/Info.plist", &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size < 4_000_000,
              let data = FileManager.default.contents(atPath: path + "/Info.plist"),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let platforms = plist["CFBundleSupportedPlatforms"] as? [String], !platforms.isEmpty,
              platforms.allSatisfy(Self.platforms.contains),
              let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty, !executable.contains("/"),
              executable != ".", executable != "..",
              lstat(path + "/" + executable, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let handle = FileHandle(forReadingAtPath: path + "/" + executable) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        return magics.contains(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    }
}

/// A folder of screen captures and recordings only, walked for the files a deletion may take.
enum MediaWalk {
    /// What screenshot and screen-recording tools write. A camera's originals (`.heic`, `.jpg`, `.dng`) are not here: a
    /// folder of them is a person's photos.
    static let extensions: Set<String> = ["png", "gif", "webp", "mp4", "mov", "m4v", "webm"]

    static func isMedia(_ name: String) -> Bool { extensions.contains((name as NSString).pathExtension.lowercased()) }

    /// The folder's media files as stamps (`listed`), their size and newest change; `alarm` names the first item that is
    /// not one (a link, a package, another volume, any other kind of file), and `gap` says why it was not read in full.
    /// Finder's `.DS_Store` is allowed and never listed. A package or another volume is named before it is entered.
    static func inspect(_ folder: URL, budget: Duration = .seconds(60), until: ContinuousClock.Instant? = nil) -> TreeFacts {
        var facts = TreeFacts()
        let clock = ContinuousClock()
        if let until, clock.now >= until {
            facts.gap = "시간 초과"
            return facts
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .volumeIdentifierKey,
                                         .contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let top = try? folder.resourceValues(forKeys: keys), top.isSymbolicLink != true, top.isDirectory == true else {
            facts.gap = "폴더가 아닙니다"
            return facts
        }
        if top.isPackage == true || SpaceMap.leadsIntoMediaStore(folder) {
            facts.alarm = folder.lastPathComponent
            return facts
        }
        let volume = top.volumeIdentifier as? NSObject
        var failure: String?
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [],
                                                          errorHandler: { item, _ in failure = item.lastPathComponent; return false })
        else {
            facts.gap = "열 수 없음"
            return facts
        }
        let limit = clock.now.advanced(by: budget)
        let deadline = until.map { min(limit, $0) } ?? limit
        let done = walker.forEachItem { item in
            if clock.now >= deadline {
                facts.gap = "시간 초과"
                return false
            }
            guard let values = try? item.resourceValues(forKeys: keys) else {
                facts.gap = "읽을 수 없음: \(item.lastPathComponent)"
                return false
            }
            let name = item.lastPathComponent
            if values.isSymbolicLink == true || CleanupRoots.isManagedSoftware(name) {
                facts.alarm = name
                return false
            }
            if values.isDirectory == true {
                // Returned before the walk would list it.
                if values.isPackage == true || SpaceMap.isMediaStore(item) || (values.volumeIdentifier as? NSObject).map({ !$0.isEqual(volume) }) ?? true {
                    facts.alarm = name
                    return false
                }
                return true
            }
            if name == ".DS_Store", values.isRegularFile == true { return true }
            let path = item.path(percentEncoded: false)
            guard values.isRegularFile == true, isMedia(name), let modified = values.contentModificationDate,
                  let identity = FileIdentity.of(path) else {
                facts.alarm = name
                return false
            }
            let bytes = Int64(values.totalFileAllocatedSize ?? 0)
            facts.bytes += bytes
            facts.files += 1
            facts.newest = max(facts.newest ?? .distantPast, modified)
            facts.listed.append(FileStamp(path: path, identity: identity, modified: modified, bytes: bytes))
            return true
        }
        guard done else { return facts }
        if let failure { facts.gap = "읽을 수 없음: \(failure)" }
        // The same list whatever order the disk gave it in, so a later scan of the same files reads as the same row.
        facts.listed.sort { $0.path < $1.path }
        return facts
    }
}

/// What the expanded scan finds left in work folders besides build outputs: simulator builds of apps, and folders of
/// screen captures and recordings. A person picks each; nothing here is ticked or goes in a run nobody chose.
enum LeftoverScanner {
    static let recentReason = "최근에 바뀌었습니다"
    static let appReason = "다시 빌드해야 합니다. 같은 코드가 남아 있지 않으면 똑같이 만들 수 없습니다."
    static let mediaReason = "직접 찍은 화면·녹화일 수 있습니다. 경로를 열어 보고 고르세요."
    /// Smaller folders of pictures are not worth a row.
    static let mediaMinimum: Int64 = 10 * 1_048_576

    struct Found: Sendable {
        var rows: [CleanupCandidate] = []
        /// Left out for a change within the Settings age.
        var recent = 0
        /// Reached, or cut short, by the expanded scan's deadline.
        var late = 0
    }

    /// Why a simulator build or a folder of captures may not go now, or nil; and its walk, for the row's size, last use and
    /// (for captures) the files a deletion takes. The scan, the report and the executor all ask this.
    static func refusal(_ grant: TargetGrant, _ inputs: TargetGrant.Inputs) -> (refusal: String?, facts: TreeFacts) {
        let url = grant.path
        let deadline = inputs.deadline
        let late = { deadline.map { ContinuousClock.now >= $0 } ?? false }
        guard let home = inputs.home else { return ("홈 폴더를 몰라 확인하지 못했습니다", TreeFacts()) }
        // Where it is, before anything inside it is read.
        if let reason = placeRefusal(url, home: home) { return (reason, TreeFacts()) }
        switch GitBoundary.state(of: url, home: home, budget: ScanSupport.budget(.seconds(5), until: deadline)) {
        case .clear: break
        case .workTree: return (GitBoundary.workTreeReason, TreeFacts())
        case .unknown: return (late() ? ProjectOutputScanner.outOfTime : GitBoundary.unknownReason, TreeFacts())
        }
        if let reason = homeRepositoryRefusal(home) { return (reason, TreeFacts()) }
        let facts: TreeFacts
        switch grant.kind {
        case .appCopy:
            guard SimulatorBuild.isBuild(url) else { return ("시뮬레이터 빌드 모양이 아닙니다", TreeFacts()) }
            // A document put into the bundle is a person's, not the build's.
            facts = TreeWalk.inspect(url, budget: .seconds(60), until: deadline,
                                     notice: { url in CacheRules.shallowBlockerExtensions.contains(where: url.lastPathComponent.lowercased().hasSuffix) })
            if let name = facts.noticed { return ("앱 묶음 안에 문서가 있습니다: \(name)", facts) }
        case .mediaFolder:
            facts = MediaWalk.inspect(url, until: deadline)
            if let name = facts.alarm { return ("화면·녹화가 아닌 항목이 있습니다: \(name)", facts) }
            if facts.isComplete, facts.files == 0 { return ("화면·녹화 파일이 없습니다", facts) }
        default:
            return ("판정할 수 없는 종류입니다", TreeFacts())
        }
        guard let idle = facts.idle(at: inputs.now) else {
            return (late() ? ProjectOutputScanner.outOfTime : "다 훑지 못해 마지막 사용 시각을 모릅니다", facts)
        }
        if idle < inputs.ages.seconds(.workCopies) { return (recentReason, facts) }
        guard let open = inputs.open else { return ("열린 파일을 확인하지 못했습니다", facts) }
        if open.anyOpen(under: url.path(percentEncoded: false)) { return ("지금 쓰는 파일이 있습니다", facts) }
        return (nil, facts)
    }

    /// Inside the home, below a top folder the walk enters, and the path guard's exact check: no link from the home down,
    /// nothing forbidden or of security software on the way, no volume mounted inside, and there.
    static func placeRefusal(_ url: URL, home: URL) -> String? {
        let homeKey = ProjectDiscovery.key(home), key = ProjectDiscovery.key(url)
        guard key.hasPrefix(homeKey + "/") else { return "홈 폴더 밖입니다" }
        let top = String(key.dropFirst(homeKey.count + 1).prefix { $0 != "/" })
        let skipped = Set(ProjectDiscovery.excluded.flatMap(\.names).map(PathKey.fold))
        if skipped.contains(top) || top.hasPrefix(".") { return "검사하지 않는 곳입니다" }
        let path = url.path(percentEncoded: false)
        let identity = FileIdentity.of(path)
        if let refusal = PathGuard.checkExact(url, grant: url, identity: identity, home: home,
                                              forbidden: CleanupRoots.forbidden(home: home), mounts: PathGuard.mountPoints()) {
            return CleanupExecutor.describe(refusal)
        }
        // Below a volume mounted inside the home: the check above sees only mounts inside the item.
        guard let identity, let homeIdentity = FileIdentity.of(home.path(percentEncoded: false)), identity.device == homeIdentity.device else {
            return "다른 볼륨에 있습니다"
        }
        return nil
    }

    static let homeRepositoryReason = "홈 폴더가 git 저장소라 그 안의 것은 지우지 않습니다"

    /// A home that is itself a git work tree (a dotfiles repository) holds everything below it, so nothing goes; nor when
    /// that cannot be told.
    static func homeRepositoryRefusal(_ home: URL) -> String? {
        var info = stat()
        guard lstat(home.appending(path: ".git").path(percentEncoded: false), &info) != 0 else { return homeRepositoryReason }
        return errno == ENOENT ? nil : GitBoundary.unknownReason
    }

    /// Rows for what the walk found, judged in parallel by `judge`. Those changed within the Settings age and those the
    /// deadline reached are counted, not listed.
    static func rows(apps: [URL], media: [URL], context: ScanContext, judge: ProjectOutputScanner.Judge = TargetGrant.evaluate) -> Found {
        let items = apps.map { ($0, TargetGrant.Kind.appCopy) } + media.map { ($0, TargetGrant.Kind.mediaFolder) }
        let judged = OSAllocatedUnfairLock(initialState: [(refusal: String?, facts: TreeFacts)?](repeating: nil, count: items.count))
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            let grant = TargetGrant(kind: items[index].1, path: items[index].0)
            let result = autoreleasepool {
                judge(grant, .init(now: context.now, ages: context.ages, open: context.openFiles, borrowers: [], reprove: false,
                                   home: context.home, deadline: context.deadline))
            }
            judged.withLock { $0[index] = result }
        }
        var found = Found()
        for (index, result) in judged.withLock({ $0 }).enumerated() {
            guard let result else { continue }
            let (url, kind) = items[index]
            // Counted only when it would have been a row: a folder too small to list is not "left out".
            if result.refusal == recentReason {
                if result.facts.bytes >= (kind == .appCopy ? ScanSupport.minimumBytes : mediaMinimum) { found.recent += 1 }
                continue
            }
            if result.refusal == ProjectOutputScanner.outOfTime { found.late += 1; continue }
            if let row = row(url, kind: kind, result, context: context) { found.rows.append(row) }
        }
        return found
    }

    private static func row(_ url: URL, kind: TargetGrant.Kind, _ judged: (refusal: String?, facts: TreeFacts), context: ScanContext) -> CleanupCandidate? {
        let facts = judged.facts
        let isApp = kind == .appCopy
        guard facts.bytes >= (isApp ? ScanSupport.minimumBytes : mediaMinimum) || !facts.isComplete else { return nil }
        var evidence = Evidence(verified: true, inUse: false, regenerable: true)
        evidence.userData = true
        evidence.userDataReason = isApp ? appReason : mediaReason
        evidence.protectedReason = judged.refusal
        let path = url.path(percentEncoded: false)
        let grant = TargetGrant(kind: kind, path: url)
        let action: CleanupTarget.Action = isApp ? .removeItem : .removeFiles(facts.listed)
        let root = isApp ? url.deletingLastPathComponent() : url
        let place = ScanSupport.display(path.hasSuffix("/") ? String(path.dropLast()) : path, home: context.home)
        var row = CleanupCandidate(
            id: (isApp ? "work.app." : "work.media.") + ProjectDiscovery.key(url),
            name: isApp ? "\(url.deletingLastPathComponent().lastPathComponent) · \(url.lastPathComponent)"
                : "\(url.lastPathComponent) · 화면·녹화 \(facts.files)개",
            detail: ([place] + (isApp ? ["시뮬레이터 빌드"] : []) + [ScanSupport.ago(facts.newest, now: context.now)]).joined(separator: " · "),
            symbol: isApp ? "app.badge" : "photo.on.rectangle", bytes: facts.bytes, evidence: evidence, lowerBound: !facts.isComplete,
            // A folder of captures keeps no identity of its own: Finder writes `.DS_Store` into it when a person opens it to
            // look, which changes its modification date. Each file carries its own, checked before it goes.
            targets: [CleanupTarget(path: url, root: root, identity: isApp ? FileIdentity.of(path) : nil, action: action, grant: grant)],
            lastUsed: facts.newest)
        row.manualOnly = true
        row.kind = isApp ? .appCopies : .media
        row.place = url
        return row
    }
}
