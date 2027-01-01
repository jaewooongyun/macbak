import Foundation

/// The expanded scan's walk of the home folder for build outputs outside the usual places, within a time and item budget
/// and no depth limit.
/// - Important: It never enters what is personal or not this disk's to walk: `~/Library` (mail, photos, app data; the
///   usual scan reads its caches), the Trash, Desktop, Documents and Downloads (macOS asks the person for each), the
///   media folders, app and package bundles, links, other volumes and company security software. Cloud-synced folders
///   live inside those (`~/Library/Mobile Documents`, `~/Library/CloudStorage`, Desktop and Documents), where listing
///   one can start downloads; asking each folder whether it is synced cost a call to the sync service per folder
///   (2026-11-23: 770 folders a second with it). What it skipped is reported, and so is a walk the budget cut short.
enum ProjectDiscovery {
    /// Measured on a home with 190,000 folders to walk (2026-11-23): 56 s for all of it; 20 s reached 71,000 and found
    /// none of its 8 build caches.
    struct Budget: Sendable {
        var time: Duration = .seconds(90)
        var items = 1_000_000
        /// Kept for git: the walk stops this much before the end, so a slow walk (a busy disk, the usual scan running
        /// beside it) cannot leave the projects it found unlisted. At most half the time. Measured 2026-12-09 on this
        /// kind of home: 322 projects listed in 23 s in all, the slowest 1.3 s.
        var gitReserve: Duration = .seconds(25)
        /// Each project's listing ends by then whatever is left.
        var perProject: Duration = .seconds(10)

        /// When the walk stops, counted from `start`.
        func walkDeadline(start: ContinuousClock.Instant) -> ContinuousClock.Instant {
            start.advanced(by: time - min(gitReserve, time / 2))
        }
    }

    /// A folder git ignores at the top of what it reports, whose name a project's own tool makes again.
    struct Artifact: Sendable, Equatable {
        let project: URL
        let folder: URL
    }

    struct Result: Sendable, Equatable {
        /// Folders shaped like an Xcode build cache: an `info.plist` naming a workspace, and `Build` or `SourcePackages`.
        var derivedData: [URL] = []
        var artifacts: [Artifact] = []
        /// `node_modules` folders beside a `package.json`, links included (their judge refuses them).
        var nodeModules: [URL] = []
        /// Kinds of places it did not walk, for the report.
        var skipped: [String] = []
        /// The budget ran out first: what was not reached is unknown, not empty.
        var partial = false
        var visited = 0
        /// Projects git could not list, and projects left unlisted because no time was left.
        var gitFailed = 0
        var gitUnattempted = 0
        /// Simulator builds of apps (`SimulatorBuild`) outside every git work tree the walk saw.
        var appCopies: [URL] = []
        /// The topmost folders holding only screen captures and recordings (`MediaWalk.isMedia`, and Finder's `.DS_Store`),
        /// outside every git work tree the walk saw. A folder holding anything else, or a folder the walk did not open, is
        /// not one, nor is any folder above it.
        var mediaFolders: [URL] = []
        /// Of those, left out for a change within the Settings age, and reached by the deadline.
        var leftoverRecent = 0
        var leftoverLate = 0
    }

    /// One folder the walk reached, by number: what it saw directly inside, by names alone, for finding folders of captures,
    /// and whether it sits in a git work tree. Its children are numbered after it.
    private struct Node {
        let url: URL
        let parent: Int
        var inTree: Bool
        var media = 0
        /// A file of another kind, a link, a package, or the folder itself skipped or unreadable.
        var other = false
        /// Folders pushed from it; fewer reached means some are unknown.
        var pushed = 0
    }

    /// Top-level folders of the home never entered, with the report's words.
    static let excluded: [(names: [String], reason: String)] = [
        (["Library"], "~/Library(캐시는 기본 검사에서 봄 · 앱 지원 폴더 안 git 작업 트리는 이 검사가 봄)"), ([".Trash"], "휴지통"),
        (["Desktop", "Documents", "Downloads"], "데스크톱·문서·다운로드(접근 권한이 필요해 건너뜀)"),
        (["Pictures"], "사진"), (["Music"], "음악"), (["Movies"], "동영상"), (["Applications"], "~/Applications(설치한 앱)"),
    ]

    /// Folders whose insides are another tool's store, never a project: walking them costs much and finds nothing. A build
    /// cache holding `SourcePackages` is told one level up, before the walk would enter it.
    static let opaque: Set<String> = [".git", "node_modules", "SourcePackages", ".build", ".swiftpm", "Pods"]

    /// Build outputs by name, and the files at the project root (or beside the output) that say which tool makes them.
    /// Anything else git ignores is left alone: `.terraform` keeps the chosen workspace, `.idea` a person's settings.
    static let outputs: [String: [String]] = {
        let gradle = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
        let python = ["pyproject.toml", "setup.py", "setup.cfg"]
        return ["build": gradle, ".gradle": gradle, ".cxx": gradle, "target": ["Cargo.toml", "pom.xml"], ".build": ["Package.swift"],
                ".dart_tool": ["pubspec.yaml"], ".next": ["package.json"], ".turbo": ["turbo.json"], "__pycache__": python,
                ".pytest_cache": python, ".mypy_cache": python, ".tox": ["tox.ini"], "Pods": ["Podfile"]]
    }()

    /// A folder's path folded, without the "/" a listed folder ends in.
    static func key(_ url: URL) -> String {
        let path = PathKey.fold(url.path(percentEncoded: false))
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Whether a marker for `name` sits in the project root or beside the output.
    static func hasMarker(_ name: String, project: URL, folder: URL) -> Bool {
        guard let markers = outputs[name] else { return false }
        return [project, folder.deletingLastPathComponent()].contains { place in
            markers.contains { FileManager.default.fileExists(atPath: place.appending(path: $0).path(percentEncoded: false)) }
        }
    }

    /// The topmost folders whose whole subtree the walk opened and found holding captures only, at least one, outside git
    /// work trees. Children are numbered after their parents, so one pass from the end settles each before its parent.
    private static func mediaOnly(_ nodes: [Node]) -> [URL] {
        // `allowed`: nothing but captures and `.DS_Store` below, empty folders included; `only`: and at least one capture.
        var allowed = [Bool](repeating: false, count: nodes.count), only = allowed, media = nodes.map(\.media)
        var reached = [Int](repeating: 0, count: nodes.count), kidsAllowed = [Bool](repeating: true, count: nodes.count)
        for id in nodes.indices.reversed() {
            let node = nodes[id]
            allowed[id] = !node.other && reached[id] == node.pushed && kidsAllowed[id]
            only[id] = allowed[id] && media[id] > 0
            guard node.parent >= 0 else { continue }
            media[node.parent] += media[id]
            reached[node.parent] += 1
            kidsAllowed[node.parent] = kidsAllowed[node.parent] && allowed[id]
        }
        return nodes.indices.filter { id in
            only[id] && !nodes[id].inTree && (nodes[id].parent < 0 || !only[nodes[id].parent])
        }.map { nodes[$0].url }
    }

    /// Git work trees an app keeps in its support folder, as a coding tool keeps one per task: found by folder names alone,
    /// at most `depth` levels below `~/Library/Application Support` and `limit` folders in all, past no link, package, other
    /// volume, security software, hidden folder or Apple's own and privacy-protected stores (`SpaceMap.isPrivateSupport`).
    /// The walk skips `~/Library` otherwise, so the build outputs in them went unseen; it walks these like the home's projects.
    static func supportWorkTrees(home: URL, depth: Int = 6, limit: Int = 20_000,
                                 until deadline: ContinuousClock.Instant? = nil) -> (trees: [URL], cut: Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .volumeIdentifierKey]
        let support = home.appending(path: "Library/Application Support")
        // Not reached through a link: `~/Library` pointing at a person's folder would walk it.
        guard SpaceMap.isUnlinked(support) else { return ([], false) }
        let volume = (try? support.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        var queue: [(folder: URL, level: Int)] = [(support, 0)]
        var next = 0
        var found: [URL] = []
        while next < queue.count {
            if next >= limit || deadline.map({ ContinuousClock.now >= $0 }) == true { return (found, true) }
            let (folder, level) = queue[next]
            next += 1
            // What listing a folder leaves behind goes before the next is listed.
            autoreleasepool {
                guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
                if level > 0, children.contains(where: { $0.lastPathComponent == ".git" }) {
                    found.append(folder)
                    return
                }
                guard level < depth else { return }
                for child in children {
                    let name = child.lastPathComponent
                    guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isDirectory == true, values.isSymbolicLink != true,
                          values.isPackage != true, let volume, (values.volumeIdentifier as? NSObject)?.isEqual(volume) == true,
                          !name.hasPrefix("."), !opaque.contains(name), !CleanupRoots.isManagedSoftware(name),
                          level > 0 || !SpaceMap.isPrivateSupport(name), !SpaceMap.isMediaStore(name, in: folder.lastPathComponent) else { continue }
                    queue.append((child, level + 1))
                }
            }
        }
        return (found, false)
    }

    /// Whether a folder sits in an app's support folder, as the work trees `supportWorkTrees` finds do.
    static func isInSupport(_ url: URL, home: URL) -> Bool {
        key(url).hasPrefix(key(home) + "/library/application support/")
    }

    /// The nearest folder above `folder`, below the home, that holds a `.git`: the work tree it sits in. The home's own
    /// `.git` (a dotfiles repository) is not one, as for the person's rules.
    static func workTreeRoot(of folder: URL, home: URL) -> URL? {
        let top = key(home)
        var place = folder.deletingLastPathComponent()
        while key(place).hasPrefix(top + "/") {
            if FileManager.default.fileExists(atPath: place.appending(path: ".git").path(percentEncoded: false)) { return place }
            place = place.deletingLastPathComponent()
        }
        return nil
    }

    static func walk(home: URL, budget: Budget = Budget(),
                     ignored: (URL, Duration) -> [String]? = { Git.ignoredFolders($0, timeout: $1) }) -> Result {
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: budget.time)
        let walkEnd = budget.walkDeadline(start: start)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .volumeIdentifierKey, .isRegularFileKey]
        let homeVolume = (try? home.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        var result = Result(skipped: excluded.map(\.reason))
        var counts: [String: Int] = [:]
        let skipNames = Set(excluded.flatMap(\.names).map(PathKey.fold))
        var stack: [(url: URL, parent: Int)] = []
        var gitRoots: [URL] = []
        var nodes: [Node] = []
        // Hidden folders at the top of the home are tools' own stores (`~/.cache`, `~/.npm`), which the usual scan reads. A
        // link is counted and never followed.
        for child in (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: keys)) ?? []
        where !skipNames.contains(PathKey.fold(child.lastPathComponent)) && !child.lastPathComponent.hasPrefix(".") {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { counts["링크", default: 0] += 1 } else if values?.isDirectory == true { stack.append((child, -1)) }
        }
        // Below everything else on the stack, so walked after the home's own folders.
        let support = supportWorkTrees(home: home, until: walkEnd)
        stack = support.trees.map { ($0, -1) } + stack
        if support.cut {
            result.partial = true
            counts["다 보지 못한 앱 지원 폴더", default: 0] += 1
        }

        func look(in folder: URL, parent: Int) {
            let id = nodes.count
            nodes.append(Node(url: folder, parent: parent, inTree: parent >= 0 && nodes[parent].inTree))
            // Skipped or unreadable: not known to hold captures only.
            nodes[id].other = true
            guard let values = try? folder.resourceValues(forKeys: Set(keys)) else { return }
            // Before anything inside is read: another volume, then security software by its own name (every folder above
            // was checked when the walk reached it).
            if let homeVolume, (values.volumeIdentifier as? NSObject).map({ !$0.isEqual(homeVolume) }) ?? true {
                counts["다른 볼륨", default: 0] += 1
                return
            }
            if CleanupRoots.isManagedSoftware(folder.lastPathComponent) { counts["보안 소프트웨어", default: 0] += 1; return }
            if values.isPackage == true {
                // Nothing inside a work tree: its files may be a person's source, tracked or not.
                if SimulatorBuild.isBuild(folder) {
                    if !nodes[id].inTree { result.appCopies.append(folder) }
                } else {
                    counts["앱 번들", default: 0] += 1
                }
                return
            }
            if opaque.contains(folder.lastPathComponent) || SpaceMap.isMediaStore(folder) { return }
            guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else {
                counts["읽지 못한 폴더", default: 0] += 1
                return
            }
            nodes[id].other = false
            let names = Set(children.map(\.lastPathComponent))
            // A worktree has a `.git` file, a clone a `.git` folder.
            if names.contains(".git") {
                gitRoots.append(folder)
                nodes[id].inTree = true
            }
            if names.contains("node_modules"), names.contains("package.json") { result.nodeModules.append(folder.appending(path: "node_modules")) }
            if names.contains("info.plist"), names.contains("Build") || names.contains("SourcePackages"),
               XcodeCacheScanner.workspacePath(of: folder) != nil {
                result.derivedData.append(folder)
                nodes[id].other = true
                return
            }
            // Folders go on the stack, as the walk always did. Files are told apart by name for the captures, only while the
            // folder may still hold captures only and sits in no work tree: everywhere else this costs nothing more.
            if nodes[id].inTree { nodes[id].other = true }
            for child in children {
                let kind = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if kind?.isSymbolicLink == true {
                    counts["링크", default: 0] += 1
                    nodes[id].other = true
                } else if kind?.isDirectory == true {
                    stack.append((child, id))
                    nodes[id].pushed += 1
                    if !nodes[id].other, (try? child.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { nodes[id].other = true }
                } else if !nodes[id].other {
                    let name = child.lastPathComponent
                    if name == ".DS_Store" { continue }
                    if MediaWalk.isMedia(name), (try? child.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                        nodes[id].media += 1
                    } else {
                        nodes[id].other = true
                    }
                }
            }
        }
        while let (folder, parent) = stack.popLast() {
            result.visited += 1
            if result.visited > budget.items || clock.now >= walkEnd {
                result.partial = true
                break
            }
            // What listing a folder leaves behind goes before the next is listed.
            autoreleasepool { look(in: folder, parent: parent) }
        }
        result.mediaFolders = mediaOnly(nodes)
        // What git ignores in each project, while time is left; a project it cannot list offers nothing.
        for root in gitRoots {
            let left = deadline - clock.now
            guard left > .zero else {
                result.gitUnattempted += 1
                result.partial = true
                continue
            }
            guard let listed = ignored(root, min(left, budget.perProject)) else {
                // A listing the end of the whole budget cut short ran out of time; it did not fail.
                if clock.now >= deadline {
                    result.gitUnattempted += 1
                    result.partial = true
                } else {
                    result.gitFailed += 1
                }
                continue
            }
            for relative in listed {
                let folder = root.appending(path: relative)
                guard hasMarker(folder.lastPathComponent, project: root, folder: folder) else { continue }
                // A build cache inside is a row of its own; the folder holding it is not one.
                let path = key(folder)
                if result.derivedData.contains(where: { (key($0) + "/").hasPrefix(path + "/") }) { continue }
                result.artifacts.append(Artifact(project: root, folder: folder))
            }
        }
        if result.gitFailed > 0 { counts["git 목록을 못 읽은 프로젝트", default: 0] += result.gitFailed }
        if result.gitUnattempted > 0 { counts["시간이 모자라 git 목록을 못 본 프로젝트", default: 0] += result.gitUnattempted }
        result.skipped += counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)곳" }
        return result
    }
}

/// Rows for the build outputs the walk found outside the usual places, one per folder. Each is judged by its grant, the
/// same function the executor asks again before deleting it. Never in the shallow clean-up: a granted folder is the
/// dashboard's only (`isShallow`).
enum ProjectOutputScanner {
    typealias Judge = @Sendable (TargetGrant, TargetGrant.Inputs) -> (refusal: String?, facts: TreeFacts)

    /// The refusal of a folder reached after the expanded scan's deadline; the coordinator counts these rather than list them.
    static let outOfTime = "시간이 다 돼 확인하지 못했습니다"

    /// Each cache is judged as the usual scan would first. Only when an alarm kept it, and the caller allows re-proving,
    /// it is judged again with the package proof re-proven. One that passes the first way is ticked to begin with in the
    /// dashboard; one only the re-proof cleared, and every one while the borrower memory does not read, a person picks.
    static func rows(_ found: [URL], context: ScanContext, lending: XcodeCacheScanner.Lending, reprove: Bool,
                     judge: Judge = TargetGrant.evaluate) -> [CleanupCandidate] {
        found.compactMap { folder in
            let grant = TargetGrant(kind: .derivedData, path: folder)
            let inputs = TargetGrant.Inputs(now: context.now, ages: context.ages, open: context.openFiles,
                                            borrowers: Array(lending.outside(folder, row: [folder])), reprove: false, home: context.home,
                                            deadline: context.deadline)
            var judged = judge(grant, inputs)
            var reproved = false
            if reprove, judged.facts.alarm != nil {
                var again = inputs
                again.reprove = reprove
                judged = judge(grant, again)
                reproved = true
            }
            guard judged.facts.bytes >= ScanSupport.minimumBytes || !judged.facts.isComplete else { return nil }
            var evidence = Evidence(verified: true, inUse: false, regenerable: true)
            evidence.protectedReason = judged.refusal
            let workspace = XcodeCacheScanner.workspacePath(of: folder).map { URL(fileURLWithPath: $0) }
            let project = workspace?.deletingLastPathComponent().lastPathComponent ?? folder.lastPathComponent
            let path = folder.path(percentEncoded: false)
            var row = CleanupCandidate(
                id: "project.derivedData." + PathKey.fold(path),
                name: "\(project) · \(workspace?.deletingPathExtension().lastPathComponent ?? folder.lastPathComponent) (프로젝트 안 Xcode 캐시)",
                detail: ScanSupport.display(path, home: context.home) + " · Xcode 기본 위치 밖 · " + ScanSupport.ago(judged.facts.newest, now: context.now),
                symbol: "hammer", bytes: judged.facts.bytes, evidence: evidence, lowerBound: !judged.facts.isComplete,
                targets: [CleanupTarget(path: folder, root: folder.deletingLastPathComponent(), identity: FileIdentity.of(path),
                                        action: .removeItem, grant: grant)],
                lastUsed: judged.facts.newest)
            // One an app keeps in its support folder is the app's: a person picks it.
            row.manualOnly = reproved || lending.memoryCorrupt || ProjectDiscovery.isInSupport(folder, home: context.home)
            row.reproved = reproved
            // The judge read open files under the workspace's folder too; the executor asks it again from a fresh snapshot.
            if let workspace { row.guards.watchPaths = [workspace.deletingLastPathComponent()] }
            return row
        }
    }

    /// Rows for the build outputs git ignores in a project, one per folder, judged by their grant like the caches above.
    static func artifactRows(_ found: [ProjectDiscovery.Artifact], context: ScanContext, judge: Judge = TargetGrant.evaluate) -> [CleanupCandidate] {
        found.compactMap { artifact in
            let grant = TargetGrant(kind: .projectArtifact(project: artifact.project), path: artifact.folder)
            let judged = judge(grant, .init(now: context.now, ages: context.ages, open: context.openFiles, borrowers: [], reprove: false,
                                            home: context.home, deadline: context.deadline))
            guard judged.facts.bytes >= ScanSupport.minimumBytes || !judged.facts.isComplete else { return nil }
            var evidence = Evidence(verified: true, inUse: false, regenerable: true)
            evidence.protectedReason = judged.refusal
            evidence.downloadCost = true
            evidence.costReason = "다음 빌드에서 다시 만들거나 내려받습니다."
            let path = artifact.folder.path(percentEncoded: false)
            var row = CleanupCandidate(
                id: "project.artifact." + ProjectDiscovery.key(artifact.folder),
                name: "\(artifact.project.lastPathComponent) · \(artifact.folder.lastPathComponent)",
                detail: ScanSupport.display(path, home: context.home) + " · " + ScanSupport.ago(judged.facts.newest, now: context.now)
                    + (judged.refusal != outOfTime && context.deadline.map { ContinuousClock.now < $0 } ?? true && CacheTag.marks(artifact.folder)
                        ? " · 도구가 캐시로 표시함" : ""),
                symbol: "shippingbox", bytes: judged.facts.bytes, evidence: evidence, lowerBound: !judged.facts.isComplete,
                targets: [CleanupTarget(path: artifact.folder, root: artifact.folder.deletingLastPathComponent(), identity: FileIdentity.of(path),
                                        action: .removeItem, grant: grant)],
                lastUsed: judged.facts.newest)
            row.manualOnly = true
            return row
        }
    }

    /// Rows for `node_modules` of projects left alone long, one per folder, judged by their grant.
    static func nodeModulesRows(_ found: [URL], context: ScanContext, judge: Judge = TargetGrant.evaluate) -> [CleanupCandidate] {
        found.compactMap { folder in
            let grant = TargetGrant(kind: .nodeModules, path: folder)
            let judged = judge(grant, .init(now: context.now, ages: context.ages, open: context.openFiles, borrowers: [], reprove: false,
                                            home: context.home, deadline: context.deadline))
            guard judged.facts.bytes >= ScanSupport.minimumBytes || !judged.facts.isComplete else { return nil }
            var evidence = Evidence(verified: true, inUse: false, regenerable: true)
            evidence.protectedReason = judged.refusal
            evidence.downloadCost = true
            evidence.costReason = "npm install로 다시 받습니다. 직접 고친 내용은 사라집니다."
            let path = folder.path(percentEncoded: false)
            var row = CleanupCandidate(
                id: "project.nodeModules." + ProjectDiscovery.key(folder),
                name: "\(folder.deletingLastPathComponent().lastPathComponent) · node_modules",
                detail: ScanSupport.display(path, home: context.home) + " · 프로젝트 마지막 변경 " + ScanSupport.ago(judged.facts.newest, now: context.now),
                symbol: "shippingbox", bytes: judged.facts.bytes, evidence: evidence, lowerBound: !judged.facts.isComplete,
                targets: [CleanupTarget(path: folder, root: folder.deletingLastPathComponent(), identity: FileIdentity.of(path),
                                        action: .removeItem, grant: grant)],
                lastUsed: judged.facts.newest)
            row.manualOnly = true
            row.guards.watchPaths = [folder.deletingLastPathComponent()]
            return row
        }
    }
}

/// A project's installed packages, gone only when the project has been left alone long and nothing about them is the
/// person's own work: not a workspace member (its root installs for it), no hand-patched package, no recent install.
enum NodeModules {
    /// Written by npm, Yarn and pnpm on every install.
    static let installRecords = [".package-lock.json", ".yarn-integrity", ".modules.yaml"]
    static let patchFolders = ["patches", ".yarn/patches", ".patches"]

    /// The project and the folders above it, up to the repository root (a folder holding `.git`) or the home.
    static func chain(_ project: URL, home: URL?) -> [URL] {
        guard let home else { return [project] }
        let top = ProjectDiscovery.key(home)
        var chain: [URL] = []
        var folder = project
        while ProjectDiscovery.key(folder).hasPrefix(top + "/") {
            chain.append(folder)
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path(percentEncoded: false)) { break }
            folder = folder.deletingLastPathComponent()
        }
        return chain.isEmpty ? [project] : chain
    }

    /// A folder's `package.json`: none, one that does not read as a JSON object, or its object.
    enum Manifest { case missing, unreadable, object([String: Any]) }
    static func manifest(_ folder: URL) -> Manifest {
        let url = folder.appending(path: "package.json")
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return .missing }
        guard let data = try? Data(contentsOf: url), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreadable }
        return .object(object)
    }

    static func refusal(_ folder: URL, _ inputs: TargetGrant.Inputs) -> (String?, TreeFacts) {
        let deadline = inputs.deadline
        var facts = TreeWalk.inspect(folder, budget: .seconds(60), until: deadline,
                                     alarm: { CacheRules.isAlarmName($0, isFolder: $1, reprove: false, until: deadline) })
        let project = folder.deletingLastPathComponent()
        var info = stat()
        if lstat(folder.path(percentEncoded: false), &info) != 0 || info.st_mode & S_IFMT == S_IFLNK { return ("링크이거나 읽을 수 없습니다", facts) }
        guard case .object = manifest(project) else { return ("package.json을 읽지 못했습니다", facts) }
        let has = { (folder: URL, name: String) in FileManager.default.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false)) }
        for (index, place) in chain(project, home: inputs.home).enumerated() {
            if patchFolders.contains(where: { has(place, $0) }) { return ("직접 고친 패키지 기록이 있습니다", facts) }
            let pnpm = (try? String(contentsOf: place.appending(path: "pnpm-workspace.yaml"), encoding: .utf8)) ?? ""
            if pnpm.contains("patchedDependencies") { return ("직접 고친 패키지 기록이 있습니다", facts) }
            switch manifest(place) {
            case .unreadable: return ("package.json을 읽지 못했습니다", facts)
            case .object(let object):
                if object["patchedDependencies"] != nil || (object["pnpm"] as? [String: Any])?["patchedDependencies"] != nil {
                    return ("직접 고친 패키지 기록이 있습니다", facts)
                }
                if index > 0, object["workspaces"] != nil { return ("워크스페이스 멤버라 루트에서 함께 설치합니다", facts) }
            case .missing: break
            }
            if index > 0, has(place, "pnpm-workspace.yaml") || has(place, "lerna.json") { return ("워크스페이스 멤버라 루트에서 함께 설치합니다", facts) }
        }
        if let alarm = facts.alarm { return (CacheRules.alarmReason(alarm), facts) }
        guard facts.isComplete, let activity = lastActivity(project, until: deadline) else { return ("다 훑지 못해 마지막 사용 시각을 모릅니다", facts) }
        facts.newest = activity
        if inputs.now.timeIntervalSince(activity) < inputs.ages.seconds(.nodeModules) { return ("최근에 쓰거나 설치했습니다.", facts) }
        guard let open = inputs.open else { return ("열린 파일을 확인하지 못했습니다", facts) }
        if open.anyOpen(under: folder.path(percentEncoded: false)) || open.anyOpen(under: project.path(percentEncoded: false)) {
            return ("지금 쓰는 파일이 있습니다", facts)
        }
        return (nil, facts)
    }

    /// The latest change to the project outside `node_modules`, to `node_modules`' top entries (an install moves them;
    /// package files themselves carry the dates their authors packed) and to the install records; nil when a part cannot
    /// be read in time, or `until` has passed.
    static func lastActivity(_ project: URL, until: ContinuousClock.Instant? = nil) -> Date? {
        if let until, ContinuousClock.now >= until { return nil }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        var newest = Date.distantPast
        guard let entries = try? FileManager.default.contentsOfDirectory(at: project, includingPropertiesForKeys: Array(keys)) else { return nil }
        for entry in entries where entry.lastPathComponent != ".git" {
            guard let values = try? entry.resourceValues(forKeys: keys), let modified = values.contentModificationDate else { return nil }
            if entry.lastPathComponent == "node_modules" {
                guard let top = try? FileManager.default.contentsOfDirectory(at: entry, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
                for item in top {
                    guard let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
                    newest = max(newest, date)
                }
                newest = max(newest, modified)
            } else if values.isDirectory == true, values.isSymbolicLink != true {
                let facts = TreeWalk.inspect(entry, budget: .seconds(30), until: until)
                guard facts.isComplete else { return nil }
                newest = max(newest, facts.newest ?? modified)
            } else {
                newest = max(newest, modified)
            }
        }
        return newest
    }
}

/// The few read-only git questions the expanded scan asks about a project. No locks taken, no hooks, no filesystem
/// monitor started, nothing fetched.
enum Git {
    /// Options every git call takes, so a repository's own configuration starts no program: no hooks, no filesystem monitor.
    static let options = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]

    /// The whole environment of a git call. Of the app's own only the temporary folder, `DEVELOPER_DIR` (the toolchain
    /// `DeveloperTools.available` asked about, so `/usr/bin/git` runs the same one) and what decides the person's own git
    /// configuration (`HOME`, `XDG_CONFIG_HOME`, every `GIT_CONFIG_*`, so "ignored" means what it means to them) are kept;
    /// no other `GIT_*` variable picks another repository or object store. The options above and the empty transport list
    /// still win over any configuration, inherited `-c` ones included (measured 2026-12-18). An empty `GIT_ALLOW_PROTOCOL` allows no transport whatever a repository asks for, including a fetch
    /// of missing objects from a partial clone's remote, which could otherwise start a command the repository names; a
    /// `protocol.<name>.allow` setting cannot lift it (measured 2026-12-18).
    static func environment(adding extra: [String: String] = [:],
                            inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": inherited["HOME"] ?? NSHomeDirectory(),
                           "TMPDIR": inherited["TMPDIR"] ?? NSTemporaryDirectory(),
                           "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""]
        for (name, value) in inherited where ["DEVELOPER_DIR", "XDG_CONFIG_HOME"].contains(name) || name.hasPrefix("GIT_CONFIG_") {
            environment[name] = value
        }
        return environment.merging(extra) { $1 }
    }

    static func run(_ root: URL, _ arguments: [String], timeout: Duration) -> Command.Output? {
        guard DeveloperTools.available else { return nil }
        return Command.run("/usr/bin/git", ["-C", root.path(percentEncoded: false)] + options + arguments, timeout: timeout,
                           environment: environment(), inheritsEnvironment: false, maxBytes: 4_000_000)
    }

    /// Folders git ignores whole, relative to the root, each ending in "/"; nil when git fails, times out or says too much.
    static func ignoredFolders(_ root: URL, timeout: Duration) -> [String]? {
        guard let output = run(root, ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], timeout: timeout),
              output.status == 0 else { return nil }
        return output.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasSuffix("/") }
    }

    /// Whether git ignores `folder` whole; nil when it cannot tell. A folder with any file git tracks inside is not
    /// ignored: `check-ignore` consults the index (measured 2026-11-23: a tracked file deep inside turns 0 into 1).
    /// nil too once `until` has passed.
    static func isIgnored(_ folder: URL, project: URL, until: ContinuousClock.Instant? = nil) -> Bool? {
        let relative = String(folder.path(percentEncoded: false).dropFirst(project.path(percentEncoded: false).count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let timeout = ScanSupport.budget(.seconds(10), until: until)
        // "./" keeps a name starting with ":" from being read as pathspec magic; `--literal-pathspecs` would do it too, but
        // check-ignore refuses that option (exit 128, measured 2026-12-18).
        guard !relative.isEmpty, timeout > .zero,
              let check = run(project, ["check-ignore", "-q", "--", "./" + relative], timeout: timeout) else { return nil }
        // 0 ignored, 1 not ignored, anything else an error.
        guard check.status == 0 || check.status == 1 else { return nil }
        return check.status == 0
    }
}
