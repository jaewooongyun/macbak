import AppKit

/// One release's notes, read from `ReleaseNotes/v<version>.md`: the same file the GitHub release and the update feed
/// carry, so the app shows what was published.
///
/// The file is a title line, a summary paragraph, then `## <name> · <screen> <!-- symbol -->` sections for features and
/// the reserved sections 고친 것, 그 밖에 and 설치, in that order. The app does not read 설치.
struct ReleaseNotes: Equatable {
    struct Feature: Equatable {
        var name: String
        /// The screen the feature lives on; nil for one in Settings.
        var screen: Screen?
        var opensSettings: Bool
        var symbol: String
        var line: String
        var points: [String]
        var note: String?
    }

    var version: String
    var title: String
    var summary: String
    var features: [Feature]
    var fixes: [String]
    var others: [String]

    static let reserved = ["고친 것", "그 밖에", "설치"]
    static let settingsName = "설정"

    /// Every screen name a feature heading may use.
    static var screenNames: [String] { Screen.allCases.map(\.title) + [settingsName] }

    // MARK: Reading

    /// The notes in `markdown`, with whatever does not fit the format left out; `problems(in:)` names what that was.
    static func parse(_ markdown: String, version: String) -> ReleaseNotes {
        var notes = ReleaseNotes(version: version, title: "", summary: "", features: [], fixes: [], others: [])
        var section: String?
        var summary: [String] = []
        for line in lines(markdown) {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("## ") {
                let heading = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                section = heading
                if !reserved.contains(heading), let feature = feature(heading, symbol: line.symbol) {
                    notes.features.append(feature)
                }
            } else if text.hasPrefix("# "), notes.title.isEmpty, section == nil {
                notes.title = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if text.isEmpty {
                continue
            } else if let current = section {
                let item = text.hasPrefix("- ") ? String(text.dropFirst(2)) : nil
                switch current {
                case "고친 것": if let item { notes.fixes.append(item) }
                case "그 밖에": if let item { notes.others.append(item) }
                case "설치": break
                default:
                    guard let index = notes.features.indices.last, notes.features[index].name == name(of: current) else { break }
                    if let item {
                        notes.features[index].points.append(item)
                    } else if text.hasPrefix(">") {
                        notes.features[index].note = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                    } else if notes.features[index].line.isEmpty {
                        notes.features[index].line = text
                    }
                }
            } else if !notes.title.isEmpty {
                summary.append(text)
            }
        }
        notes.summary = summary.joined(separator: " ")
        return notes
    }

    /// What breaks the format, one line each; empty when the notes are fine.
    static func problems(in markdown: String) -> [String] {
        var problems: [String] = []
        var title = false
        var summary = false
        var order = 0
        var current: (name: String, lines: Int, points: Int, notes: Int)?
        func close() {
            guard let feature = current else { return }
            if feature.lines == 0 { problems.append("'\(feature.name)' 에 한 줄 설명이 없습니다") }
            if feature.lines > 1 { problems.append("'\(feature.name)' 의 설명이 \(feature.lines)줄입니다. 앱은 첫 줄만 보여 주니 한 줄로 씁니다") }
            if feature.points > 3 { problems.append("'\(feature.name)' 의 점이 \(feature.points)개입니다. 3개까지 씁니다") }
            if feature.notes > 1 { problems.append("'\(feature.name)' 의 흐린 줄(>)이 \(feature.notes)개입니다. 1개까지 씁니다") }
            current = nil
        }
        var inSection = false
        // The reserved section the lines are under; the app keeps only their '- ' lines, except under 설치.
        var reservedHeading: String?
        var beforeTitle = false
        for line in lines(markdown) {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("## ") {
                close()
                inSection = true
                let heading = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                reservedHeading = reserved.contains(heading) ? heading : nil
                if let rank = reserved.firstIndex(of: heading) {
                    if rank + 1 < order { problems.append("'\(heading)' 의 자리가 틀렸습니다. 순서는 기능들 · 고친 것 · 그 밖에 · 설치입니다") }
                    order = max(order, rank + 1)
                    continue
                }
                if order > 0 { problems.append("기능 '\(heading)' 이 예약 제목 뒤에 있습니다. 기능은 고친 것 앞에 씁니다") }
                let parts = heading.components(separatedBy: " · ")
                if parts.count != 2 {
                    problems.append("'\(heading)' 은 '이름 · 화면이름' 꼴이 아닙니다")
                } else if !screenNames.contains(parts[1]) {
                    problems.append("모르는 화면 이름: \(parts[1]). 쓸 수 있는 이름은 \(screenNames.joined(separator: " · ")) 입니다")
                }
                current = (parts[0], 0, 0, 0)
            } else if text.hasPrefix("# ") {
                if inSection || title { problems.append("제목(#)은 맨 앞에 한 번만 씁니다") }
                title = true
            } else if !text.isEmpty {
                if !inSection {
                    if title {
                        summary = true
                    } else if !beforeTitle {
                        beforeTitle = true
                        problems.append("제목(#) 앞에 글이 있습니다. 앱은 그 글을 버리니 첫 줄을 제목으로 씁니다")
                    }
                } else if let heading = reservedHeading {
                    if heading != "설치", !text.hasPrefix("- ") {
                        problems.append("'\(heading)' 의 '\(text.prefix(20))' 줄은 점(- )으로 시작하지 않아 앱에 보이지 않습니다")
                    }
                } else if current != nil {
                    if text.hasPrefix("- ") { current?.points += 1 }
                    else if text.hasPrefix(">") { current?.notes += 1 }
                    else { current?.lines += 1 }
                }
            }
        }
        close()
        if !title { return ["제목(# 한 문장)이 없습니다"] + problems }
        return (summary ? [] : ["제목 아래 요약 문단이 없습니다"]) + problems
    }

    /// Every note in a folder of `v<version>.md` files, oldest first.
    static func all(in directory: URL) -> [ReleaseNotes] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> ReleaseNotes? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "md", name.hasPrefix("v"), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let version = String(name.dropFirst())
            guard !numbers(version).isEmpty else { return nil }
            return parse(text, version: version)
        }
        .sorted { isOlder($0.version, than: $1.version) }
    }

    /// The notes the app was built with (`Contents/Resources/ReleaseNotes`). A run from the build folder has none;
    /// `MACBAK_RELEASE_NOTES_DIR` points it at the repository's folder instead.
    static func bundled(in bundle: Bundle = .main) -> [ReleaseNotes] {
        if let folder = ProcessInfo.processInfo.environment["MACBAK_RELEASE_NOTES_DIR"] {
            return all(in: URL(fileURLWithPath: folder))
        }
        guard let resources = bundle.resourceURL else { return [] }
        return all(in: resources.appendingPathComponent("ReleaseNotes"))
    }

    // MARK: Versions

    /// `0.10.0` as `[0, 10, 0]`; empty when any part is not a number.
    static func numbers(_ version: String) -> [Int] {
        let parts = version.split(separator: ".").map { Int($0) }
        return parts.contains(nil) || parts.isEmpty ? [] : parts.compactMap { $0 }
    }

    static func isOlder(_ a: String, than b: String) -> Bool {
        var x = numbers(a), y = numbers(b)
        let count = max(x.count, y.count)
        x += Array(repeating: 0, count: count - x.count)
        y += Array(repeating: 0, count: count - y.count)
        return x.lexicographicallyPrecedes(y)
    }

    // MARK: Parts

    /// The lines with comments taken out. A comment at the end of a `## ` heading names its symbol and is kept apart.
    private static func lines(_ markdown: String) -> [(text: String, symbol: String?)] {
        // A file saved with CRLF reads as LF: a stray CR would make an empty line count as text.
        let marked = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacing(/(?m)^(##[^\n]*?)[ \t]*<!--[ \t]*([^\s>]+)[ \t]*-->[ \t]*$/) { "\($0.output.1)\u{1}\($0.output.2)" }
        let plain = marked.replacing(/<!--[\s\S]*?-->/, with: "")
        return plain.components(separatedBy: "\n").map { line in
            let parts = line.split(separator: "\u{1}", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]) : nil)
        }
    }

    private static func name(of heading: String) -> String {
        heading.components(separatedBy: " · ").first ?? heading
    }

    private static func feature(_ heading: String, symbol: String?) -> Feature? {
        let parts = heading.components(separatedBy: " · ")
        guard parts.count == 2, screenNames.contains(parts[1]) else { return nil }
        let screen = Screen.allCases.first { $0.title == parts[1] }
        let fallback = screen?.symbol ?? "gearshape"
        let known = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 }
        return Feature(name: parts[0], screen: screen, opensSettings: screen == nil, symbol: known ?? fallback,
                       line: "", points: [], note: nil)
    }
}

/// What the app knows about its own release notes: this version's, the ones skipped by the update that brought it, and
/// whether the sidebar still shows the card for it.
///
/// - `news.lastSeen` is the newest version whose news was opened or dismissed; it only moves up.
/// - `news.lastLaunched` is the version that ran last; `news.skipped` the versions between it and this one, kept so that
///   quitting before reading the news does not lose them.
@MainActor
@Observable
final class ReleaseNews {
    /// Read in `Entry.main` before Sparkle starts: true when an earlier version already ran.
    static var launchedBefore = false

    let version: String
    /// This version's notes; nil when the bundle has none.
    let notes: ReleaseNotes?
    /// Versions installed over without running, oldest first.
    let skipped: [ReleaseNotes]
    private(set) var showsCard: Bool
    private let defaults: UserDefaults?

    init(version: String, bundled: [ReleaseNotes], launchedBefore: Bool, defaults: UserDefaults?) {
        self.version = version
        self.defaults = defaults
        notes = bundled.first { $0.version == version }
        let lastLaunched = defaults?.string(forKey: Keys.lastLaunched)
        var skippedVersions = defaults?.stringArray(forKey: Keys.skipped) ?? []
        if lastLaunched != version {
            skippedVersions = lastLaunched.map { last in
                bundled.map(\.version).filter { ReleaseNotes.isOlder(last, than: $0) && ReleaseNotes.isOlder($0, than: version) }
            } ?? []
            defaults?.set(skippedVersions, forKey: Keys.skipped)
            defaults?.set(version, forKey: Keys.lastLaunched)
        }
        skipped = bundled.filter { skippedVersions.contains($0.version) }
        let lastSeen = defaults?.string(forKey: Keys.lastSeen)
        if lastSeen == nil, !launchedBefore { defaults?.set(version, forKey: Keys.lastSeen) }
        let unseen = lastSeen.map { ReleaseNotes.isOlder($0, than: version) } ?? launchedBefore
        showsCard = notes != nil && unseen
    }

    convenience init(bundle: Bundle, defaults: UserDefaults?) {
        self.init(version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                  bundled: ReleaseNotes.bundled(in: bundle), launchedBefore: Self.launchedBefore, defaults: defaults)
    }

    /// For pictures and previews: fixed values, nothing saved.
    init(fixture notes: ReleaseNotes?, skipped: [ReleaseNotes] = [], showsCard: Bool) {
        version = notes?.version ?? "0.11.0"
        self.notes = notes
        self.skipped = skipped
        self.showsCard = showsCard
        defaults = nil
    }

    /// The news was opened or dismissed: the card goes, and this version counts as seen from now on.
    func markSeen() {
        showsCard = false
        guard let defaults else { return }
        let lastSeen = defaults.string(forKey: Keys.lastSeen)
        if lastSeen.map({ ReleaseNotes.isOlder($0, than: version) }) ?? true { defaults.set(version, forKey: Keys.lastSeen) }
    }

    private enum Keys {
        static let lastSeen = "news.lastSeen"
        static let lastLaunched = "news.lastLaunched"
        static let skipped = "news.skipped"
    }
}

/// Facts about this build that build-app.sh writes into Info.plist.
enum AppInfo {
    /// `owner/repo` on GitHub; a run from the build folder reads `MACBAK_REPOSITORY`.
    static func repository(in info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        ProcessInfo.processInfo.environment["MACBAK_REPOSITORY"] ?? info?["MacbakRepository"] as? String
    }

    static func releasesURL(in info: [String: Any]? = Bundle.main.infoDictionary) -> URL? {
        repository(in: info).flatMap { URL(string: "https://github.com/\($0)/releases") }
    }

    /// Where problem reports go: an edition (scripts/edition.sh) names its own repository, any other build uses the one above.
    static func issueRepository(in info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        info?["MacbakIssues"] as? String ?? repository(in: info)
    }

    /// Whether only the repository's members can read those reports.
    static func issuesArePrivate(in info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
        info?["MacbakIssuesPrivate"] as? Bool ?? false
    }

    /// The day this app was built, as the news sheet shows it ("2026년 12월 17일"); nil for a run from the build folder.
    static var buildDateText: String? {
        guard let text = Bundle.main.infoDictionary?["MacbakBuildDate"] as? String else { return nil }
        return dateText(text)
    }

    static func dateText(_ isoDay: String) -> String? {
        guard let date = try? Date(isoDay, strategy: .iso8601.year().month().day()) else { return nil }
        // Read as midnight UTC, so shown in UTC too: in local time it was the day before west of UTC.
        var style = Date.FormatStyle.dateTime.year().month().day().locale(Locale(identifier: "ko_KR"))
        style.timeZone = .gmt
        return date.formatted(style)
    }
}
