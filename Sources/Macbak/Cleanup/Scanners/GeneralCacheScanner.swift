import Foundation

/// Everything the other scanners do not cover, sorted by the cache rules: developer tool folders (Gradle, Android, npm,
/// pip, uv, CocoaPods, ...), caches inside Application Support (Chromium, Electron), sandbox container caches and a
/// few Xcode and simulator folders. One row per folder; its contents are offered and the folder itself stays.
/// - Important: The rules decide alone here. Their "don't know" is protected until the on-device model has looked. Only
///   items inside ``CacheRules/modelAreas`` are shown to the model by themselves (`aiPending`); a folder outside them
///   only when a person asks (`askInput`), and then the model may only propose a rule the person approves.
/// - Note: Rows that the tool says to clean only with its own command (`uv cache prune`) get no targets: the command is
///   shown instead.
enum GeneralCacheScanner {
    /// Folder patterns, relative to the home folder, whose children are candidates.
    static let patterns = [
        ".cache/*", ".cache/huggingface/*", ".[!.]*/*", ".gradle/caches/*", "go/pkg/*", "Library/pnpm/*",
        "Library/Application Support/*/*", "Library/Containers/*/Data/Library/Caches/*", "Library/Group Containers/*/Library/Caches/*",
        "Library/Developer/Xcode/*", "Library/Developer/CoreSimulator/*", "Library/Android/sdk/*",
    ] + handPickedPatterns
    /// Large items of other kinds of work (2026-11-24): Adobe's shared media caches, Unity's and Unreal's caches, Docker's
    /// disk. Every row only these reach waits for a person's tick, whatever the rules call it: a Chromium cache or a
    /// cache-named folder there would otherwise start ticked or join the click-free clean-up.
    static let handPickedPatterns = [
        "Library/Application Support/Adobe/Common/*", "Library/Unity/*", "Library/Application Support/Epic/UnrealEngine/Common/*",
        "Library/Containers/com.docker.docker/Data/vms/*/data/*",
    ]

    /// Whether only a `handPickedPatterns` entry reaches the path: it lies under one's part before the first `*`.
    static func isHandPicked(_ relative: String) -> Bool {
        handPickedPatterns.contains { pattern in relative.hasPrefix(pattern.prefix { $0 != "*" }) }
    }
    /// What other scanners own, so nothing is offered twice: app caches and old logs, Xcode build caches, device support
    /// and simulators.
    static let ownedElsewhere = [
        "Library/Caches/", "Library/Logs/", "Library/Developer/Xcode/DerivedData", "Library/Developer/XcodeBuildMCP",
        "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport",
        "Library/Developer/Xcode/tvOS DeviceSupport", "Library/Developer/Xcode/visionOS DeviceSupport",
        "Library/Developer/CoreSimulator/Devices",
        // The Trash holds what the person deleted; emptying it is its own, separate action.
        ".Trash",
    ]
    /// Folders the tool says must be cleaned with its own command, never by deleting files.
    static let commandOnly = [".cache/uv"]

    struct Found {
        let relative: String
        let url: URL
        let inside: String
        let beside: String
        let rules: CacheRules.Verdict
        let aiPending: Bool
        /// A person's rule decided it, or listed it at all (`ruleOnly`): no pattern reaches it.
        var ruleSourced = false
        var ruleOnly = false
    }

    static func scan(_ context: ScanContext) -> [CleanupCandidate] {
        let found = classify(context)
        let managed = context.managed
        let facts = TreeWalk.inspectAll(found.map(\.url), budget: .seconds(60),
                                        alarm: { CacheRules.isAlarmName($0, isFolder: $1, reprove: false, managed: managed) }, notice: CacheRules.blocksShallow)
        return zip(found, facts).compactMap { candidate($0, $1, context) }
    }

    /// Lists and classifies every candidate (names only), dropping a folder whose own descendant is also listed so the
    /// finer rows win, as with Gradle's build cache beside its dependency cache.
    static func classify(_ context: ScanContext) -> [Found] {
        classify(home: context.home, userRules: context.userRules, managed: context.managed)
    }

    /// What the general scan leaves to others or never looks at: other scanners' folders, security software, the Music and
    /// TV apps' stores, the AI tools' folders (`claimed`, from `aiClaimed`).
    static func isExcluded(_ relative: String, home: URL, claimed: [String], managed: ManagedList = .bundled) -> Bool {
        // The owned folder itself too ("Library/Logs" for "Library/Logs/"): a rule could name it.
        if ownedElsewhere.contains(where: { owned in
            let root = owned.hasSuffix("/") ? String(owned.dropLast()) : owned
            return relative == root || relative.hasPrefix(root + "/")
        }) { return true }
        if CleanupRoots.isManagedSoftware(relative, extra: managed) { return true }
        // No pattern reaches one (`expand`), but a person's rule could name it or a folder inside.
        if SpaceMap.isInMediaStore(relative) { return true }
        let folded = PathKey.fold(home.appending(path: relative).path(percentEncoded: false))
        return claimed.contains(where: { folded == $0 || folded.hasPrefix($0 + "/") })
    }

    static func classify(home: URL, userRules: Set<String> = [], managed: ManagedList = .bundled) -> [Found] {
        let claimed = aiClaimed(home: home)
        let excluded = { (relative: String) in isExcluded(relative, home: home, claimed: claimed, managed: managed) }
        var relatives = Set<String>()
        for pattern in patterns {
            for relative in expand(pattern, home: home) where !excluded(relative) {
                relatives.insert(relative)
            }
        }
        // A rule acts only while its path may act (`RulePath`) and its folder neither sits in nor holds a git work tree;
        // one no pattern reaches is listed through the rule alone.
        let rules = Set(userRules.filter { rule in
            !excluded(rule) && RulePath.isActive(rule, home: home) && GitBoundary.state(of: home.appending(path: rule), home: home) == .clear
        })
        let ruleOnly = rules.subtracting(relatives)
        relatives.formUnion(ruleOnly)
        var found: [Found] = []
        let homeReal = PathGuard.realPath(home)
        for relative in relatives.sorted() {
            let url = home.appending(path: relative)
            // A link anywhere on the way, the item or a parent such as ~/.cache, could lead to what the rules never
            // looked at; the deletion root would then be the link's target. Skipped, like a linked clean-up root.
            guard let homeReal, noLink(from: homeReal, through: relative) else { continue }
            let listing = CacheRules.listing(home: home, relative: relative)
            let verdict = CacheRules.tier(path: relative, inside: listing.inside, beside: listing.beside, home: home, userRules: rules)
            let pending = verdict.tier == .model && CacheRules.modelMayOffer(path: relative, inside: listing.inside)
            var item = Found(relative: relative, url: url, inside: listing.inside, beside: listing.beside, rules: verdict, aiPending: pending)
            item.ruleOnly = ruleOnly.contains(relative)
            item.ruleSourced = item.ruleOnly || verdict.why == CacheRules.userRuleWhy
            found.append(item)
        }
        let offered = found.filter { $0.rules.tier != .keep }.map(\.relative)
        let kept = found.filter { $0.rules.tier == .keep }.map(\.relative)
        return found.filter { item in
            // A rule hands over the whole folder, so one holding a folder this scan keeps is not listed at all.
            if item.ruleSourced, item.rules.tier != .keep, kept.contains(where: { $0.hasPrefix(item.relative + "/") }) { return false }
            return item.rules.tier == .keep || !offered.contains(where: { $0.hasPrefix(item.relative + "/") })
        }
    }

    private static func candidate(_ item: Found, _ facts: TreeFacts, _ context: ScanContext) -> CleanupCandidate? {
        let tier = item.rules.tier
        // A single file would need its parent folder as a deletion root, which opens the whole parent; files are only
        // listed when they are kept, so the person sees why.
        let isFolder = (try? item.url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        if !isFolder && tier != .keep && tier != .model { return nil }
        // Tiny rows only clutter the offer; protected ones are listed whatever their size, so the person sees what is kept.
        if tier != .keep && tier != .model && facts.isComplete && facts.bytes < ScanSupport.minimumBytes { return nil }
        var evidence = Evidence(verified: facts.isComplete && facts.newest != nil ? true : nil,
                                inUse: ScanSupport.isOpen(context, [item.url]), regenerable: true)
        // The user's rule (Settings, three days by default): anything changed within it is being worked on.
        if let idle = facts.idle(at: context.now), idle < context.ages.seconds(.general) { evidence.recentlyUsed = true }
        let id = "general." + PathKey.fold(item.relative)
        // A folder a person handed over as a cache, whose every program seen holding it this session has quit: its recent
        // changes were theirs, so the folder goes whole. Only when the walk read everything and saw no document, key or
        // disk image (a person's file put there lately keeps the recency); a program running again keeps it
        // (`guards.processNames`), and an unnamed holder (`OpenFiles.unnamed`) never lifts it.
        var quit: [String] = []
        if item.ruleSourced, evidence.recentlyUsed, evidence.inUse == false, facts.isComplete, facts.noticed == nil, facts.alarm == nil,
           let names = context.heldBefore[id], !names.isEmpty, !names.contains(OpenFiles.unnamed),
           let running = context.runningNames, !names.contains(where: running.contains),
           CleanupExecutor.liftRefusal(item.url) == nil {
            evidence.recentlyUsed = false
            quit = names
        }
        switch tier {
        case .precheck: break
        case .offer:
            evidence.downloadCost = true
            evidence.costReason = CacheRules.costReason(item.rules)
        case .keep: evidence.protectedReason = CacheRules.protectedReason(item.rules)
        case .model:
            evidence.protectedReason = item.aiPending ? "기기 AI가 확인하기 전까지 지우지 않습니다." : CacheRules.protectedReason(item.rules)
        }
        // A large kept item says how its tool frees it; the row stays protected.
        let tip = tier == .keep || tier == .model ? CacheRules.reclaimTip(item.relative) : nil
        if let tip { evidence.protectedReason = tip.note }
        // A key or disk image deep inside keeps the row whatever the rules said from the first names, and the model
        // never gets to look at it.
        let alarm = tier == .keep ? nil : facts.alarm
        if let alarm { evidence.protectedReason = CacheRules.alarmReason(alarm) }

        let command = commandOnly.contains(item.relative) ? item.rules.devRow?.command : nil
        var targets: [CleanupTarget] = []
        if command == nil, alarm == nil, isFolder, tier == .precheck || tier == .offer || item.aiPending {
            targets = removals(item.url)
        }
        var detail = ["~/" + item.relative, ScanSupport.ago(facts.newest, now: context.now)]
        // Shown, never judged by: the mark names a format, not who wrote it, and uv puts it on installed tools too.
        if isFolder, CacheTag.isTagged(item.url) { detail.append("도구가 캐시로 표시함") }
        if let command { detail.append("터미널에서 `\(command)`로 정리하세요") }
        if !quit.isEmpty { detail.append(quit.joined(separator: "·") + "을(를) 끈 뒤라 통째로 고를 수 있음") }

        var row = CleanupCandidate(
            id: id, name: (item.relative as NSString).lastPathComponent,
            detail: detail.joined(separator: " · "), symbol: symbol(for: item), bytes: facts.bytes, evidence: evidence,
            lowerBound: !facts.isComplete, targets: targets, lastUsed: facts.newest,
            guards: CleanupGuards(watchPaths: [item.url]))
        row.toolCommand = command ?? tip?.command ?? (item.rules.devRow?.command.isEmpty == false ? item.rules.devRow?.command : nil)
        row.trusted = (CacheRules.rebuildsLocally(item.rules, path: item.relative) || isAppCache(item)) && facts.noticed == nil
        row.manualOnly = isHandPicked(item.relative)
        row.holders = ScanSupport.holders(context, [item.url], limit: item.ruleSourced ? nil : 3)
        row.holderPIDs = item.ruleSourced ? ScanSupport.holderPIDs(context, [item.url]) : []
        row.holderStarts = Dictionary(uniqueKeysWithValues: row.holderPIDs.compactMap { pid in context.processStarts[pid].map { (pid, $0) } })
        row.guards.processNames = quit
        row.place = item.url
        if isAppCache(item) { row.kind = .appCaches }
        // A rule hands a whole folder over: never vouched for, never ticked, never in a run nobody chose; the executor asks
        // about git work trees again before each target.
        if item.ruleSourced {
            row.ruleSourced = true
            row.manualOnly = true
            row.trusted = false
        }
        if item.aiPending, alarm == nil {
            row.exploreInput = ExploreInput(url: item.url, relative: item.relative, inside: item.inside, beside: item.beside)
        }
        // Outside the cache areas the model looks only when a person asks, and only at a folder a rule could name whose
        // names could be read: an empty or unreadable one gives the model nothing to look at.
        if tier == .model, !item.aiPending, alarm == nil, tip == nil, isFolder, !item.inside.hasPrefix("(") {
            row.askInput = ExploreInput(url: item.url, relative: item.relative, inside: item.inside, beside: item.beside)
        }
        return row
    }

    /// The folder's contents; the folder stays, since tools expect it to exist. The folder is the deletion root, which
    /// the executor accepts only if the rules still accept it then (`CleanupRoots.ruleRoots`).
    private static func removals(_ url: URL) -> [CleanupTarget] {
        guard let real = PathGuard.realPath(url).map({ URL(fileURLWithPath: $0, isDirectory: true) }),
              let inside = ScanSupport.children(of: real) else { return [] }
        return ScanSupport.removals(of: inside, root: real)
    }

    private static func symbol(for item: Found) -> String {
        if item.aiPending { return "sparkle.magnifyingglass" }
        let path = item.relative
        if path.hasPrefix(".gradle") || path.hasPrefix(".android") || path.hasPrefix("Library/Android") { return "hammer" }
        if path.hasPrefix("Library/Developer") { return "hammer" }
        if path.hasPrefix(".npm") || path.hasPrefix(".yarn") || path.hasPrefix(".bun") || path.hasPrefix("Library/pnpm") { return "shippingbox" }
        if path.hasPrefix(".cache") { return "archivebox" }
        if path.contains("/Logs") || path.hasSuffix("logs") { return "doc.text" }
        return "folder"
    }

    /// A glob with `*` (and the `.[!.]*` dot-folder form) over folder names, one level per component.
    static func expand(_ pattern: String, home: URL) -> [String] {
        var denied = Set<String>()
        return expand(pattern, home: home, denied: &denied)
    }

    /// The same, adding to `denied` each folder (relative to the home) macOS refused to list. A folder that does not
    /// exist is not one: it simply has nothing to offer.
    static func expand(_ pattern: String, home: URL, denied: inout Set<String>) -> [String] {
        var current = [""]
        for component in pattern.split(separator: "/").map(String.init) {
            var next: [String] = []
            for prefix in current {
                if !component.contains("*") {
                    next.append(prefix.isEmpty ? component : prefix + "/" + component)
                    continue
                }
                let folder = home.appending(path: prefix)
                // A link may lead into a store under any name.
                guard !SpaceMap.leadsIntoMediaStore(folder) else { continue }
                let names: [String]
                do {
                    names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
                } catch {
                    if isDenial(error) { denied.insert(prefix) }
                    continue
                }
                let parent = (prefix as NSString).lastPathComponent
                for name in names where matches(name, component) && !SpaceMap.isMediaStore(name, in: parent) {
                    next.append(prefix.isEmpty ? name : prefix + "/" + name)
                }
            }
            current = next
        }
        return current.filter { FileManager.default.fileExists(atPath: home.appending(path: $0).path(percentEncoded: false)) }
    }

    /// The folders, relative to the home, where macOS refused to list what the patterns look into: what they hold is
    /// unknown, not absent.
    static func denied(home: URL) -> [String] {
        var denied = Set<String>()
        for pattern in patterns { _ = expand(pattern, home: home, denied: &denied) }
        // Places the scan would skip even if it could read them (the Trash, other scanners' folders, anything reached
        // through a link) are not counted.
        let claimed = aiClaimed(home: home)
        guard let homeReal = PathGuard.realPath(home) else { return [] }
        return denied.filter { !$0.isEmpty && !isExcluded($0, home: home, claimed: claimed) && noLink(from: homeReal, through: $0) }.sorted()
    }

    /// Whether a listing failed for lack of permission, read from the error itself (Foundation's code, or the POSIX
    /// error underneath it), never from the global `errno`.
    static func isDenial(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM)].contains(error.code) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error { return isDenial(underlying) }
        return false
    }

    private static func matches(_ name: String, _ component: String) -> Bool {
        switch component {
        case "*": !name.hasPrefix(".")
        case ".[!.]*": name.hasPrefix(".") && !name.hasPrefix("..") && name.count > 1
        default: false
        }
    }

    /// An app's own cache folder, where the platform's convention is that it comes back by itself: a sandboxed app's
    /// Caches (its Library/Caches) and a Chromium or Electron app's cache folders. A ready one joins the shallow
    /// clean-up like the app caches. Not ~/.cache: an unknown tool's folder there may hold downloads it cannot rebuild.
    static func isAppCache(_ item: Found) -> Bool {
        isContainerCache(item.relative) || item.rules.why == "chromium cache"
    }

    /// `Library/Containers/<app>/Data/Library/Caches/<name>` or `Library/Group Containers/<group>/Library/Caches/<name>`.
    static func isContainerCache(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        if parts.count == 7, parts[0] == "Library", parts[1] == "Containers", parts[3] == "Data", parts[4] == "Library", parts[5] == "Caches" { return true }
        return parts.count == 6 && parts[0] == "Library" && parts[1] == "Group Containers" && parts[3] == "Library" && parts[4] == "Caches"
    }

    /// Every component below `root` exists and none is a link. Checked one by one with `lstat`, not by comparing the
    /// resolved path: compared case-folded, a link to a name that differs only in case on a case-sensitive volume
    /// would pass.
    private static func noLink(from root: String, through relative: String) -> Bool {
        var path = root
        for part in relative.split(separator: "/") {
            path += "/" + part
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return false }
        }
        return true
    }

    /// Folders the AI tools' catalog reports or cleans; `AIStorage` owns them.
    static func aiClaimed(home: URL) -> [String] {
        let paths = AITool.catalog.flatMap { $0.footprint + $0.cleanable.flatMap(\.paths) } + AITool.sharedCaches.flatMap(\.paths)
        return paths.map { PathKey.fold(PathGuard.realPath($0.url(home: home)) ?? $0.url(home: home).path(percentEncoded: false)) }
    }
}
