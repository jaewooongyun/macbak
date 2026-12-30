import SwiftUI

/// How the screen is laid out at a width: the versions in a column beside the text, or in a line above it.
enum UpdatesLayout: Equatable {
    case wide(list: CGFloat), narrow

    static func fitting(_ width: CGFloat) -> UpdatesLayout {
        width >= 790 ? .wide(list: 272) : width >= 600 ? .wide(list: 232) : .narrow
    }
}

/// What changed in Claude Code and the GPT CLI: the versions between the one the person has and the newest as a path, and
/// the chosen version's main change as a card. Wide windows put the path in a column of its own, narrow ones in a line.
struct AIUpdatesScreen: View {
    @Environment(ToolReleases.self) private var releases
    @Environment(\.drawnParts) private var drawn
    @State private var isInWindow = false
    /// '자세히' stays open from one version to the next, so a person can read on through them.
    @State private var isOpen: Bool

    /// - Parameter isOpen: Snapshots start with '자세히' open.
    init(isOpen: Bool = false) { _isOpen = State(initialValue: isOpen) }

    var body: some View {
        // Measured before anything is drawn, so the screen does not start in one layout and jump to the other.
        GeometryReader { proxy in
            let path = releases.path(releases.tool)
            switch UpdatesLayout.fitting(proxy.size.width) {
            case .wide(let list):
                VStack(alignment: .leading, spacing: Theme.gutter) {
                    ToolPicker()
                    HStack(alignment: .top, spacing: 0) {
                        if !path.rows.isEmpty {
                            VersionList(path: path).frame(width: list)
                            Divider()
                        }
                        story(path, scrolls: true).padding(.leading, 24).padding(.trailing, 24).padding(.vertical, 20)
                    }
                    .frame(maxHeight: .infinity)
                    .background(CardBackground())
                    .clipShape(Theme.cardShape)
                }
                .readableColumn()
                .onAppear { drawn?.layout = "wide"; drawn?.rows = path.rows.count }
            case .narrow:
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.gutter) {
                        HStack {
                            ToolPicker()
                            Spacer(minLength: 8)
                            // One version alone is no path to step along.
                            if path.rows.count > 1 { StepButtons(path: path) }
                        }
                        Card {
                            if path.rows.count > 1 {
                                VersionLine(path: path)
                                Divider()
                            } else if let release = path.selected, release.digest != nil {
                                // No line to tell which version this is.
                                Text(path.start?.label ?? release.version)
                                    .font(.system(.callout, design: .rounded, weight: .semibold)).monospacedDigit()
                            }
                            story(path, scrolls: false)
                        }
                    }
                    .readableColumn()
                }
                .softScrollEdges()
                .onAppear { drawn?.layout = "narrow"; drawn?.rows = path.rows.count }
            }
        }
        .background(WindowShownReader(shown: $isInWindow, countsCoveredAsHidden: true, reportsInitialState: true))
        .onChange(of: isInWindow) { releases.setShown(isInWindow) }
        .onDisappear { releases.setShown(false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in releases.becameActive() }
    }

    @ViewBuilder
    private func story(_ path: ReleasePath, scrolls: Bool) -> some View {
        if let release = path.selected {
            VStack(alignment: .leading, spacing: 16) {
                if scrolls {
                    ScrollView { page(release).frame(maxWidth: .infinity, alignment: .leading) }
                        .scrollBounceBehavior(.basedOnSize)
                        // Another version starts at its top, however far down the last one was read.
                        .id(release.version)
                } else {
                    page(release)
                }
                StoryFoot(release: release, isOpen: $isOpen)
            }
        } else if path.newest == nil {
            NoVersions()
        } else if path.isUpToDate, let installed = path.installed {
            StoryTitle(title: "최신 버전을 쓰고 있습니다", text: "지금 버전은 \(installed)입니다. GitHub에 올라온 변경 기록은 아직 없습니다.")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            StoryTitle(title: "요약할 버전이 없습니다", text: "작은 수정만 있거나, 변경 기록이 아직 올라오지 않았습니다.")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func page(_ release: ToolRelease) -> some View {
        switch releases.page(release) {
        case .digest(let digest): DigestCard(release: release, digest: digest, isOpen: isOpen)
        case .asking:
            StoryNote(release: release, title: "Claude Code를 확인하는 중입니다", text: "이 Mac에 설치되어 있고 로그인되어 있는지 봅니다.") { ProgressView().controlSize(.small) }
        case .connect(let connection): ConnectSteps(release: release, connection: connection)
        case .off: ConnectSteps(release: release, connection: .ready)
        case .writing:
            StoryNote(release: release, title: "변경 기록을 요약하는 중입니다", text: "보통 20초 안에 끝납니다. 한 번 만든 요약은 저장합니다.") { ProgressView().controlSize(.small) }
        case .failed(let problem):
            StoryNote(release: release, title: "이번에는 요약하지 못했습니다", text: problem.text) {
                Button("다시 시도") { releases.retry() }.glassAction()
            }
        }
    }
}

extension DigestProblem {
    /// What to do about it.
    var text: String {
        switch self {
        case .refused: "Claude 한도를 다 썼을 수 있습니다. 한도가 리셋된 뒤 다시 시도하십시오."
        case .unreadable: "Claude Code를 최신 버전으로 업데이트한 뒤 다시 시도하십시오."
        case .notSaved: "요약을 저장할 수 없어 시작하지 않았습니다. 디스크의 남은 공간을 확인한 뒤 다시 시도하십시오."
        case .interrupted: "지난번에 요약을 끝내지 못했습니다. 다시 시도하십시오."
        }
    }
}

extension ToolRelease {
    /// "12월 23일", in this Mac's time zone; empty when only the tag is known.
    var dateText: String { publishedAt?.formatted(.dateTime.month().day().locale(Locale(identifier: "ko_KR"))) ?? "" }
    var spokenName: String { [version, dateText].filter { !$0.isEmpty }.joined(separator: ", ") }
}

private extension ReleasePath.Start {
    var label: String {
        switch self {
        case .installed(let version): "지금 \(version)"
        case .seen(let version): "지난번에 본 \(version)"
        }
    }
}

// MARK: - Above the card

private struct ToolPicker: View {
    @Environment(ToolReleases.self) private var releases

    var body: some View {
        Picker("도구", selection: Binding(get: { releases.tool }, set: { releases.show($0) })) {
            ForEach(ReleaseTool.allCases) { tool in
                let count = releases.newCount(tool)
                Text(count > 0 ? "\(tool.name)  \(count)" : tool.name)
                    .accessibilityLabel(count > 0 ? "\(tool.name), 새 버전 \(count)개" : tool.name)
                    .tag(tool)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// Older to the left and newer to the right, as the line below runs.
private struct StepButtons: View {
    let path: ReleasePath
    @Environment(ToolReleases.self) private var releases

    var body: some View {
        let chosen = path.selected?.version
        HStack(spacing: 4) {
            Button("이전 버전", systemImage: "chevron.left") { releases.selectOlder() }
                .disabled(chosen == path.choices.last?.version)
            Button("다음 버전", systemImage: "chevron.right") { releases.selectNewer() }
                .disabled(chosen == nil || chosen == path.choices.first?.version)
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .glassAction()
    }
}

// MARK: - The path

/// The path as a column, newest first. Only this list scrolls when there are many versions.
private struct VersionList: View {
    let path: ReleasePath
    @Environment(ToolReleases.self) private var releases
    @FocusState private var focused: Bool

    var body: some View {
        let chosen = path.selected?.version
        ScrollViewReader { list in
            ScrollView {
                // Lazy would lose the row to scroll to; thirty rows at most.
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(path.rows) { row in
                        VersionRow(row: row, isFirst: row == path.rows.first, isChosen: row.release != nil && row.release?.version == chosen) {
                            focused = true
                            releases.select($0)
                        }
                        .id(row.id)
                    }
                    Link("이전 버전은 GitHub에서 볼 수 있습니다", destination: releases.tool.allReleases)
                        .font(.caption)
                        .padding(.leading, 32)
                        .padding(.vertical, 8)
                }
                .padding(12)
                .padding(.bottom, 12)
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { releases.selectOlder(); return .handled }
                .onKeyPress(.upArrow) { releases.selectNewer(); return .handled }
            }
            .scrollBounceBehavior(.basedOnSize)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
                }
            }
            // The arrow keys can move the choice past the visible rows; the list follows it.
            .onChange(of: chosen) { if let chosen { list.scrollTo(chosen) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(releases.tool.name) 버전")
    }
}

private struct VersionRow: View {
    let row: ReleasePath.Row
    let isFirst: Bool
    let isChosen: Bool
    let choose: (String) -> Void
    @Environment(ToolReleases.self) private var releases
    @State private var hovering = false

    var body: some View {
        if let release = row.release {
            Button { choose(release.version) } label: { content.contentShape(Theme.rowShape) }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken(release))
                .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private var tint: Color { releases.tool.vendor.tint }

    private var content: some View {
        HStack(alignment: .top, spacing: 12) {
            dot.frame(width: 12, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                switch row {
                case .release(let release):
                    heading(release)
                    if let note = releases.note(release) {
                        let isTitle = release.digest != nil
                        prose(note, weight: isChosen && isTitle ? .semibold : .regular)
                            .foregroundStyle(isTitle ? .primary : .secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                case .minors(let count, _): Text("작은 수정 버전 \(count)개")
                case .start(let start, _): Text(start.label).monospacedDigit()
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.vertical, isSmall ? 5 : 8)
        .background(alignment: .topLeading) { line }
        .background { if isChosen || hovering { Theme.rowShape.fill(Color.primary.opacity(isChosen ? 0.08 : 0.04)) } }
    }

    private func heading(_ release: ToolRelease) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(release.version)
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(release.dateText)
        }
    }

    private var isSmall: Bool { if case .minors = row { true } else { false } }
    private var isStart: Bool { if case .start = row { true } else { false } }

    @ViewBuilder
    private var dot: some View {
        switch row {
        case .release: Circle().fill(tint).frame(width: 10, height: 10)
        case .minors: Color.clear
        case .start: Circle().strokeBorder(tint, lineWidth: 3).background(Circle().fill(Color(nsColor: .textBackgroundColor))).frame(width: 12, height: 12)
        }
    }

    /// The path behind the dots, joined from row to row. It begins at the newest dot and ends at the start's ring.
    @ViewBuilder
    private var line: some View {
        // A start with nothing after it has nowhere to lead.
        if !(isStart && isFirst) {
            Rectangle().fill(tint.opacity(0.28))
                .frame(width: 4)
                .frame(maxHeight: isStart ? 16 : .infinity)
                .padding(.top, isFirst ? 16 : 0)
                .padding(.bottom, isStart ? 0 : -2)
                .padding(.leading, 12)
        }
    }

    private func spoken(_ release: ToolRelease) -> String {
        var parts = [release.spokenName]
        if case .start(let start, _) = row { parts = [start.label, release.dateText] }
        if let note = releases.note(release) { parts.append(note.replacing("`", with: "")) }
        return parts.joined(separator: ", ")
    }
}

/// The path as a line, oldest first: filled up to the chosen version.
private struct VersionLine: View {
    let path: ReleasePath
    @Environment(ToolReleases.self) private var releases
    @FocusState private var focused: Bool

    /// Small-fix versions take a third of a version's length.
    private static let minorShare = 0.34
    private static let lead: CGFloat = 20

    private struct Stop: Identifiable {
        let release: ToolRelease
        /// 0 at the start, 1 at the end of the line.
        let place: Double
        var id: String { release.version }
    }

    private var stops: [Stop] {
        var length = 0.0, found: [(ToolRelease, Double)] = []
        for row in path.rows.reversed() {
            switch row {
            case .release(let release): length += 1; found.append((release, length))
            case .minors(let count, _): length += Double(count) * Self.minorShare
            case .start: break
            }
        }
        return found.map { Stop(release: $0.0, place: $0.1 / max(length, 1)) }
    }

    var body: some View {
        let stops = stops, chosen = path.selected?.version
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let room = proxy.size.width, width = room - Self.lead - 5
                let x = { (place: Double) in Self.lead + width * place }
                ZStack(alignment: .topLeading) {
                    Capsule().fill(tint.opacity(0.28)).frame(height: 4).offset(y: 14)
                    if let stop = stops.first(where: { $0.id == chosen }) {
                        Capsule().fill(tint).frame(width: x(stop.place), height: 4).offset(y: 14)
                    }
                    if path.start != nil {
                        Circle().strokeBorder(tint, lineWidth: 3).background(Circle().fill(Color(nsColor: .textBackgroundColor)))
                            .frame(width: 12, height: 12).offset(y: 10)
                    }
                    ForEach(stops) { stop in
                        Button {
                            focused = true
                            releases.select(stop.id)
                        } label: {
                            Circle().fill(tint).frame(width: 10, height: 10)
                                .frame(width: min(max(width / Double(max(stops.count, 1)), 12), 44), height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(stop.release.spokenName)
                        .accessibilityLabel(stop.release.spokenName)
                        .accessibilityAddTraits(stop.id == chosen ? .isSelected : [])
                        .position(x: x(stop.place), y: 16)
                    }
                    if let stop = stops.first(where: { $0.id == chosen }) {
                        let middle = x(stop.place)
                        Text(stop.id)
                            .font(.system(.callout, design: .rounded, weight: .semibold)).monospacedDigit()
                            // Dark on both tints in both looks: white on mint does not reach a readable contrast.
                            .foregroundStyle(Color.black.opacity(0.85))
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Capsule().fill(tint))
                            .fixedSize()
                            .alignmentGuide(.leading) { size in -min(max(middle - size.width / 2, 0), room - size.width) }
                            .offset(y: 4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(height: 32)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { releases.selectOlder(); return .handled }
            .onKeyPress(.rightArrow) { releases.selectNewer(); return .handled }
            HStack {
                Text(path.start?.label ?? stops.first?.id ?? "")
                Spacer()
                if path.isUpToDate, let installed = path.installed { Text("지금 \(installed)") } else if let newest = path.newest { Text("최신 \(newest)") }
            }
            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(releases.tool.name) 버전")
    }

    private var tint: Color { releases.tool.vendor.tint }
}

// MARK: - The text side

/// Text with the parts between backticks set as code. Nothing else is read as markup, so no text can bring a link along.
/// Lines wrap between words: on its own `Text` wraps Korean in the middle of one. The size is a number because the joiners
/// do the opposite in a named font: with `.body`, words broken at 143 of 485 line ends, not 7 of 493 (measured 2026-12-30).
/// Not for text that can be selected: a copied command would carry the joiners along.
private func prose(_ text: String, size: CGFloat = 13, weight: Font.Weight = .regular) -> Text {
    // The joiners next to a backtick stay outside the code.
    var result = AttributedString(), rest = joined(text)[...]
    while let match = rest.firstMatch(of: /`\u{2060}?([^`]+?)\u{2060}?`/) {
        result += AttributedString(rest[..<match.range.lowerBound])
        var code = AttributedString(match.1)
        code.inlinePresentationIntent = .code
        code.foregroundColor = .primary
        result += code
        rest = rest[match.range.upperBound...]
    }
    return Text(result + AttributedString(rest)).font(.system(size: size, weight: weight)).accessibilityLabel(text.replacing("`", with: ""))
}

/// The text with a word joiner between all characters of a word, so a line ends only at a space. Joining the Hangul alone
/// was not enough: 35 of 484 line ends still broke a word. One longer than its line still wraps.
private func joined(_ text: String) -> String {
    var result = "", last: Character = " "
    for character in text {
        if !character.isWhitespace, !last.isWhitespace { result.append("\u{2060}") }
        result.append(character)
        last = character
    }
    return result
}

private struct Points: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // By place: the model wrote these, and nothing keeps it from writing one twice.
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(.tertiary).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                    prose(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct StoryTitle: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            prose(title, size: 24, weight: .semibold).accessibilityAddTraits(.isHeader)
            prose(text, size: 15).lineSpacing(4).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One version's digest: the main change, drawn, and the next two. '자세히' adds the conditions and what was fixed.
private struct DigestCard: View {
    let release: ToolRelease
    let digest: ReleaseDigest
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Label(digest.kind.label, systemImage: digest.kind.symbol)
                    Text(release.dateText)
                }
                .foregroundStyle(.secondary)
                StoryTitle(title: digest.title, text: digest.line)
                if isOpen, !digest.details.isEmpty { Points(lines: digest.details) }
            }
            if let visual = digest.visual { VisualPiece(visual: visual) }
            if !digest.others.isEmpty {
                AdaptiveGrid(minimumColumnWidth: 230, maximumColumns: 2, spacing: 20) {
                    ForEach(Array(digest.others.enumerated()), id: \.offset) { _, other in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: other.kind.symbol).foregroundStyle(.secondary).frame(width: 16).accessibilityLabel(other.kind.label)
                            VStack(alignment: .leading, spacing: 2) {
                                prose(other.title, size: 14, weight: .semibold)
                                prose(other.line).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if isOpen, release.fixCount > 0 {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("고친 것 \(release.fixCount)개").font(.system(size: 14, weight: .semibold))
                    Points(lines: digest.fixes)
                }
            }
        }
        .animation(Theme.stateChange, value: isOpen)
    }
}

/// The change itself, large.
private struct VisualPiece: View {
    let visual: ReleaseDigest.Visual

    var body: some View {
        Group {
            if visual.style == .command {
                VStack(spacing: 16) { items }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 40) { items }
                    VStack(spacing: 16) { items }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 128)
        .background(Theme.rowShape.fill(Color.primary.opacity(0.04)))
    }

    private var items: some View {
        ForEach(Array(visual.items.enumerated()), id: \.offset) { _, item in
            VStack(spacing: 8) {
                value(item)
                Text(item.label).font(.callout).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func value(_ item: ReleaseDigest.Visual.Item) -> some View {
        switch visual.style {
        case .change:
            HStack(spacing: 12) {
                Text(item.before).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").font(.system(size: 18, weight: .medium)).foregroundStyle(.tertiary).accessibilityLabel("에서")
                Text(item.after)
            }
            .font(Theme.numeral(30)).lineLimit(1).minimumScaleFactor(0.5)
        case .value: Text(item.after).font(Theme.numeral(30)).lineLimit(1).minimumScaleFactor(0.5)
        case .command: Text(item.after).font(.system(size: 17, weight: .medium, design: .monospaced)).textSelection(.enabled)
        case .keys:
            HStack(spacing: 6) {
                ForEach(Array(item.after.split(separator: " ").enumerated()), id: \.offset) { _, key in
                    Text(key).font(.system(size: 17, weight: .medium))
                        .padding(.horizontal, 12).frame(minWidth: 40, minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlColor)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
                }
            }
        }
    }
}

/// '자세히' and the original, always in reach under the text.
private struct StoryFoot: View {
    let release: ToolRelease
    @Binding var isOpen: Bool
    @Environment(ToolReleases.self) private var releases

    var body: some View {
        HStack {
            if let digest = release.digest, !digest.details.isEmpty || release.fixCount > 0 {
                Button { isOpen.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(isOpen ? "접기" : "자세히")
                        FoldChevron(open: isOpen)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "펼침" : "접힘")
            }
            Spacer(minLength: 8)
            Link("원문 보기 ↗", destination: releases.tool.page(of: release.version)).font(.callout).accessibilityLabel("\(release.version) 원문 보기")
        }
    }
}

/// A version without a digest yet, and what is going on with it.
private struct StoryNote<Action: View>: View {
    let release: ToolRelease
    let title: String
    let text: String
    @ViewBuilder let action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VersionLabel(release: release)
            StoryTitle(title: title, text: text)
            action.padding(.top, 4)
        }
    }
}

private struct VersionLabel: View {
    let release: ToolRelease

    var body: some View {
        HStack(spacing: 14) {
            Text(release.version).font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit()
            Text(release.dateText).foregroundStyle(.secondary)
        }
    }
}

/// How to get digests, one step at a time. The steps before the current one are done.
private struct ConnectSteps: View {
    enum Step: Int { case install = 1, signIn, turnOn }

    let release: ToolRelease
    /// `.ready` leaves only the switch.
    let connection: ClaudeConnection
    @Environment(ToolReleases.self) private var releases
    @Environment(\.openURL) private var openURL

    private static let install = URL(string: "https://code.claude.com/docs/ko/setup")!
    private static let signIn = "claude auth login"

    private var step: Step {
        switch connection {
        case .missing, .unknown: .install
        case .signedOut, .notSubscription: .signIn
        case .ready: .turnOn
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VersionLabel(release: release)
            StoryTitle(title: "Claude를 연결하면 핵심을 한국어로 보여 줍니다",
                       text: "이 Mac의 Claude Code가 공개된 변경 기록을 읽고 요약합니다. 새 버전마다 한 번, 사용자의 Claude 한도를 조금 씁니다.")
            VStack(alignment: .leading, spacing: 16) {
                row(.install, "Claude Code 설치", "설치한 뒤 이 화면으로 돌아오면 다음 단계로 넘어갑니다.") {
                    Button("설치 방법 보기") { openURL(Self.install) }
                }
                row(.signIn, "로그인", connection == .notSubscription
                    ? "지금은 Claude 구독이 아닌 방법으로 로그인되어 있습니다. 쓴 만큼 요금이 나갈 수 있어 요약하지 않습니다. 터미널에서 `\(Self.signIn)`을 실행해 Claude 구독으로 로그인하십시오."
                    : "터미널에서 `\(Self.signIn)`을 실행하십시오.") {
                    Button("명령어 복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.signIn, forType: .string)
                    }
                }
                row(.turnOn, "요약 켜기", "언제든 설정에서 끌 수 있습니다.") { Button("켜기") { releases.setOn(true) } }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.rowShape.fill(Color.primary.opacity(0.04)))
            .padding(.top, 12)
        }
    }

    private func row(_ step: Step, _ title: String, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        let isDone = step.rawValue < self.step.rawValue, isNow = step == self.step
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                if isDone {
                    Circle().fill(.green)
                    Image(systemName: "checkmark").foregroundStyle(.white)
                } else if isNow {
                    Circle().fill(.primary)
                    Text("\(step.rawValue)").foregroundStyle(Color(nsColor: .windowBackgroundColor))
                } else {
                    Circle().strokeBorder(.tertiary, lineWidth: 1.5)
                    Text("\(step.rawValue)").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(isNow ? .primary : .secondary).frame(minHeight: 24)
                if isNow {
                    prose(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    action().glassAction().padding(.top, 6)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(step.rawValue)단계, \(title)\(isDone ? ", 끝남" : isNow ? ", 지금 할 일" : "")")
    }
}

/// No list to show: the first one is on its way, or GitHub could not be reached or has had enough of this address.
private struct NoVersions: View {
    @Environment(ToolReleases.self) private var releases

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if releases.isLoading {
                StoryTitle(title: "버전 목록을 받는 중입니다", text: "GitHub에서 \(releases.tool.name)의 공개된 버전을 찾습니다.")
                ProgressView().controlSize(.small)
            } else {
                StoryTitle(title: "버전 목록을 받지 못했습니다", text: "GitHub에 연결되지 않거나 요청 한도를 넘었습니다. 인터넷 연결을 확인하거나 한 시간 뒤에 다시 시도하십시오.")
                Button("다시 시도") { releases.retry() }.glassAction()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
