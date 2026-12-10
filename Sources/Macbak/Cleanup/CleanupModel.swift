import Foundation

/// One thing a clean-up deletes, as it was when scanned. The executor checks it again, item by item, right before deleting.
struct CleanupTarget: Hashable, Sendable {
    enum Action: Hashable, Sendable {
        /// The item and everything inside it. Links inside are removed as links; what they point to is untouched.
        case removeItem
        /// Exactly these files, fixed at scan time. A file that changed, moved or opened since is skipped, and files that
        /// appeared later are never touched.
        case removeFiles([FileStamp])
        /// `xcrun simctl delete`, only while the device is still shut down. `path` is its data folder, for the open-files check.
        case deleteSimulator(udid: String)
        /// `xcrun simctl runtime delete`, only while every simulator of that OS is shut down. `path` is its disk image.
        case deleteRuntime(identifier: String)
    }

    /// The item to delete, or the folder holding the listed files.
    let path: URL
    /// The allowed root `path` must sit strictly inside.
    let root: URL
    let identity: FileIdentity?
    let action: Action
    /// Set for a folder outside every allowed root: deleted only as exactly this folder, after the grant is judged again.
    var grant: TargetGrant?
}

/// What else, besides its own files, must be idle when a row is deleted. The executor checks these again right before.
struct CleanupGuards: Hashable, Sendable {
    /// Folders where an open file protects the row too, such as a workspace's own folder.
    var watchPaths: [URL] = []
    /// Apps whose running protects it.
    var bundleIDs: [String] = []
    /// AI tools whose running protects it.
    var toolIDs: [String] = []
    /// Programs, by process name, whose running protects it: those seen holding a rule's folder before they were quit.
    var processNames: [String] = []
}

/// A file as it was when listed for deletion.
struct FileStamp: Hashable, Sendable {
    let path: String
    let identity: FileIdentity
    let modified: Date
    let bytes: Int64
}

extension CleanupCandidate {
    /// How long a scan result may be acted on. Past it, the executor refuses the row; a clean-up started from a screen
    /// then scans again and tries the row once more, if the new scan still judges it as the confirmation showed it
    /// (`CleanupRunner.start`). The menu's and the loop's clean-ups do not try again.
    /// - Note: This bounds how old the "untouched for three days" judgement can be; it does not re-check it. A cache
    ///   used a few minutes after the scan is caught only through its open files.
    ///   ponytail: a ten-minute ceiling; re-walk each target's newest date at deletion if that window ever matters.
    static let resultLifetime: TimeInterval = 600

    /// Whether a person may tick it: only ready or needs-a-choice rows that have something to delete. Rows shown for
    /// information only (old conversation logs, finished job files) have no targets.
    var isSelectable: Bool {
        !targets.isEmpty && (verdict.status == .ready || verdict.status == .review)
    }

    /// Ticked to begin with: only rows that passed every check, need no choice, and may go without being picked.
    var isPreselected: Bool { !manualOnly && !targets.isEmpty && verdict.status == .ready }

    /// In the menu bar's immediate clean-up: ticked, and vouched for by a curated source. Never a folder only its grant
    /// lets go, nor a runtime: those the dashboard deletes, a person looking.
    var isShallow: Bool {
        trusted && isPreselected && !targets.contains { target in
            if target.grant != nil { return true }
            if case .deleteRuntime = target.action { return true }
            return false
        }
    }

    /// The confirmed rows that the latest scan still offers unchanged: a rescan while the confirmation was open may have
    /// protected or replaced some, and those are dropped rather than deleted on the old verdict.
    static func stillCurrent(_ confirmed: [CleanupCandidate], in latest: [CleanupCandidate]) -> [CleanupCandidate] {
        let byID = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return confirmed.compactMap { old in
            guard let now = byID[old.id], now.isSelectable, now.targets == old.targets else { return nil }
            return now
        }
    }
}

/// What a row is, in the names a person knows: the disk screen folds each verdict group by it. Read from the id prefix
/// each scanner gives its rows unless the scanner set the row's `kind`; whatever else reaches the board is an AI tool's
/// storage row.
enum CleanupKind: CaseIterable, Sendable {
    case xcodeBuild, projectOutput, appCopies, media, simulators, aiTools, appCaches, devTools

    init(id: String) {
        let prefixes: [(String, CleanupKind)] = [
            ("xcode.", .xcodeBuild), ("project.derivedData.", .xcodeBuild),
            ("project.artifact.", .projectOutput), ("project.nodeModules.", .projectOutput),
            ("work.app.", .appCopies), ("work.media.", .media),
            ("simulator.", .simulators), ("devicesupport.", .simulators), ("runtime.", .simulators),
            ("caches.", .appCaches), ("logs.", .appCaches),
            ("general.", .devTools),
        ]
        self = prefixes.first { id.hasPrefix($0.0) }?.1 ?? .aiTools
    }

    var title: String {
        switch self {
        case .xcodeBuild: "Xcode 빌드 캐시"
        case .projectOutput: "프로젝트 빌드 산출물"
        case .appCopies: "작업 폴더의 앱 사본"
        case .media: "오래된 화면·녹화"
        case .simulators: "시뮬레이터·기기"
        case .aiTools: "AI 도구"
        case .appCaches: "앱 캐시·로그"
        case .devTools: "개발 도구 캐시"
        }
    }

    var symbol: String {
        switch self {
        case .xcodeBuild: "hammer"
        case .projectOutput: "shippingbox"
        case .appCopies: "app.badge"
        case .media: "photo.on.rectangle"
        case .simulators: "iphone"
        case .aiTools: "sparkles"
        case .appCaches: "app.dashed"
        case .devTools: "wrench.and.screwdriver"
        }
    }

    /// The rows by kind, in the kinds' order, each largest first; kinds with no rows are left out.
    static func grouped(_ rows: [CleanupCandidate]) -> [(kind: CleanupKind, rows: [CleanupCandidate])] {
        let byKind = Dictionary(grouping: rows) { $0.kind ?? CleanupKind(id: $0.id) }
        // Largest first: a long kind shows its first rows only, and those should be the ones worth deleting.
        return allCases.compactMap { kind in byKind[kind].map { (kind, $0.sorted { $0.bytes > $1.bytes }) } }
    }
}
