import SwiftUI

// MARK: - Sidebar foot

/// The bottom of the sidebar: the update card while this version's news is unread, then a glass capsule with Settings,
/// the news and the issue report, and the version.
/// - Note: When the window is too short for the card, only a dot on the news button is left (`ViewThatFits`). The sidebar
///   has no ScrollView (see `LiquidSidebar`), so nothing here may push the rows out of reach.
struct SidebarFoot: View {
    @Binding var selection: Screen

    @Environment(ReleaseNews.self) private var news
    @Environment(\.sidebarFit) private var report

    var body: some View {
        ViewThatFits(in: .vertical) {
            if news.showsCard {
                VStack(spacing: 8) {
                    UpdateCard(selection: $selection)
                    FootCapsule(dot: false)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarFit.space)) } action: { report?("card", $0) }
            }
            FootCapsule(dot: news.showsCard)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarFit.space)) } action: { report?(news.showsCard ? "dot" : "plain", $0) }
        }
    }
}

/// Settings, the news and the issue report, then the version.
private struct FootCapsule: View {
    /// Marks the news button: the card did not fit.
    let dot: Bool

    @Environment(ReleaseNews.self) private var news
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                button("gearshape", "설정", help: "설정 (⌘,)") { openSettings() }
                button("newspaper", "업데이트 소식", help: "업데이트 소식") { navigation.requestSheet(.news) }
                    .overlay(alignment: .topTrailing) { if dot { NewDot().offset(x: -5, y: 5) } }
                button("exclamationmark.bubble", "문제 보고", help: "문제 보고", tint: .orange) { navigation.requestSheet(.report) }
            }
            .padding(3)
            .floatingGlass(in: Capsule())
            Spacer(minLength: 0)
            Button { navigation.requestSheet(.news) } label: {
                HStack(spacing: 5) {
                    if news.showsCard { NewDot() }
                    Text(news.version).font(.caption.monospacedDigit())
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("업데이트 소식")
            .accessibilityLabel(news.showsCard ? "업데이트 소식, 버전 \(news.version), 새로 받음" : "업데이트 소식, 버전 \(news.version)")
        }
    }

    private func button(_ symbol: String, _ label: String, help: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .frame(width: 30, height: 26)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The accent dot for news not yet read.
private struct NewDot: View {
    var body: some View {
        Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityHidden(true)
    }
}

/// What changed in this version, right after an update. Clicking it opens the short version in a popover; × puts it away.
private struct UpdateCard: View {
    @Binding var selection: Screen

    @Environment(ReleaseNews.self) private var news
    @State private var open = false

    private static let shown = 3

    var body: some View {
        if let notes = news.notes {
            Button { open = true } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        NewDot()
                        Text("\(notes.version)에서 바뀐 것").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    if notes.features.isEmpty {
                        Text(notes.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(notes.features.prefix(Self.shown), id: \.name) { feature in
                                HStack(spacing: 7) {
                                    Image(systemName: feature.symbol)
                                        .foregroundStyle(feature.screen?.tint ?? .secondary)
                                        .frame(width: 18)
                                    Text(feature.name).lineLimit(1)
                                }
                                .font(.callout)
                            }
                        }
                    }
                    HStack(spacing: 3) {
                        Text(more(notes))
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .padding(.trailing, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(CardBackground(highlighted: open))
            .overlay(alignment: .topTrailing) {
                Button { news.markSeen() } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .help("닫기")
                .accessibilityLabel("업데이트 소식 닫기")
            }
            .popover(isPresented: $open, arrowEdge: .trailing) {
                NewsPopover(notes: notes, skipped: news.skipped.map(\.version)) { screen in
                    open = false
                    if let screen { selection = screen }
                } finish: {
                    open = false
                    news.markSeen()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("업데이트 소식")
        }
    }

    /// '외 1개 · 그사이 버전 2개 · 자세히', leaving out what is zero.
    private func more(_ notes: ReleaseNotes) -> String {
        var parts: [String] = []
        let rest = notes.features.count - Self.shown
        if rest > 0 { parts.append("외 \(rest)개") }
        if !news.skipped.isEmpty { parts.append("그사이 버전 \(news.skipped.count)개") }
        parts.append("자세히")
        return parts.joined(separator: " · ")
    }
}

/// The short news from the card: the summary and one line per feature. A feature opens its screen.
private struct NewsPopover: View {
    let notes: ReleaseNotes
    let skipped: [String]
    /// A feature was clicked: its screen, or nil for one in Settings (already opened).
    let go: (Screen?) -> Void
    let finish: () -> Void

    @Environment(AppNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(notes.version) 업데이트 소식").font(.headline)
                if let date = AppInfo.buildDateText { Text(date).font(.caption).foregroundStyle(.secondary) }
            }
            Text(notes.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !notes.features.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(notes.features, id: \.name) { feature in
                        Button {
                            if feature.opensSettings {
                                openSettings()
                                go(nil)
                            } else {
                                go(feature.screen)
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: feature.symbol)
                                    .foregroundStyle(feature.screen?.tint ?? .secondary)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(feature.name).font(.callout.weight(.medium))
                                    Text(feature.line).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(feature.opensSettings ? "설정 열기" : "\(feature.screen?.title ?? "") 화면 열기")
                    }
                }
            }
            if !skipped.isEmpty {
                Text("그사이 \(skipped.joined(separator: ", "))에서 바뀐 것도 있습니다").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("업데이트 소식 열기") {
                    finish()
                    navigation.requestSheet(.news)
                }
                .buttonStyle(.link)
                Spacer()
                Button("확인", action: finish)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

// MARK: - Measuring

/// Where the sidebar's parts sit, for the snapshot runner's fit check.
enum SidebarFit {
    static let space = "sidebarFit"
}

extension EnvironmentValues {
    /// Told each part's frame in `SidebarFit.space`: "column", "rows", and the foot as "card", "dot" or "plain" (no
    /// news). Nil outside the snapshot runner.
    @Entry var sidebarFit: ((String, CGRect) -> Void)? = nil
}

// MARK: - Main window sheets

/// The sheet the main window shows for a request.
struct MainSheet: View {
    let kind: SheetRequest.Kind
    /// Closes the sheet and shows a screen.
    let go: (Screen) -> Void

    var body: some View {
        switch kind {
        case .news:
            NewsSheet(go: go)
        case .report:
            IssueSheet()
        }
    }
}

// MARK: - News sheet

/// This version's news: a list of what changed on the left and the chosen item on the right, or one column when the
/// sheet is narrow or the version only fixed things. Versions skipped by the update follow as one line each; older
/// versions are on GitHub.
struct NewsSheet: View {
    let go: (Screen) -> Void
    /// Narrower than the two columns need, for the one-column picture.
    var width: CGFloat?

    @Environment(ReleaseNews.self) private var news
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let items = news.notes.map { NewsItem.all(in: $0, skipped: news.skipped) } ?? []
        let split = news.notes.map { !$0.features.isEmpty } ?? false
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(eyebrow: "\(news.version) 업데이트", title: news.notes?.title ?? "업데이트 소식") {
                if let date = AppInfo.buildDateText { Text(date) }
            }
            // Notes with only a title and summary are valid; the summary is then this version's news, shown whether or
            // not skipped versions follow.
            if let lone = news.notes.flatMap({ $0.features.isEmpty && $0.fixes.isEmpty && $0.others.isEmpty && !$0.summary.isEmpty ? $0.summary : nil }) {
                Text(lone).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if items.isEmpty {
                if news.notes?.summary.isEmpty ?? true { Text("이 버전의 소식이 없습니다").foregroundStyle(.secondary) }
            } else if split {
                ViewThatFits(in: .horizontal) {
                    NewsSplit(items: items, open: open).frame(minWidth: 640)
                    NewsFlow(items: items, open: open)
                }
            } else {
                NewsFlow(items: items, open: open)
            }
            HStack {
                if let releases = AppInfo.repository.flatMap({ URL(string: "https://github.com/\($0)/releases") }) {
                    Link(destination: releases) {
                        HStack(spacing: 3) {
                            Text("지난 업데이트 소식")
                            Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                        }
                    }
                    .help(releases.absoluteString)
                }
                Spacer()
                Button("확인") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        // A fixed width: with only an ideal width the sheet measured taller than its content and showed a blank band.
        .frame(width: width ?? (split ? 720 : 560))
        .onAppear { news.markSeen() }
    }

    /// Where a feature lives: its screen, or Settings.
    private func open(_ feature: ReleaseNotes.Feature) {
        dismiss()
        if feature.opensSettings {
            openSettings()
        } else if let screen = feature.screen {
            go(screen)
        }
    }
}

/// One entry in the news sheet's list, in the order the list shows them.
private enum NewsItem: Identifiable {
    case feature(ReleaseNotes.Feature)
    case fixes([String])
    case others([String])
    case skipped([ReleaseNotes])

    static func all(in notes: ReleaseNotes, skipped: [ReleaseNotes]) -> [NewsItem] {
        var items = notes.features.map(NewsItem.feature)
        if !notes.fixes.isEmpty { items.append(.fixes(notes.fixes)) }
        if !notes.others.isEmpty { items.append(.others(notes.others)) }
        if !skipped.isEmpty { items.append(.skipped(skipped.reversed())) }
        return items
    }

    var id: String { name }

    var name: String {
        switch self {
        case .feature(let feature): feature.name
        case .fixes: "고친 것"
        case .others: "그 밖에"
        case .skipped: "함께 받은 업데이트"
        }
    }

    var feature: ReleaseNotes.Feature? {
        if case .feature(let feature) = self { feature } else { nil }
    }
}

/// The feature's symbol in its screen's colour, in a fixed box so names line up.
private struct FeatureGlyph: View {
    let feature: ReleaseNotes.Feature?

    var body: some View {
        // A ZStack, not a Group: an empty Group takes no frame, and names without a symbol moved left.
        ZStack {
            if let feature { Image(systemName: feature.symbol).foregroundStyle(feature.screen?.tint ?? .secondary) }
        }
        .font(.system(size: 17))
        .frame(width: 28, height: 28)
    }
}

/// The list on the left, the chosen item on the right. ↑ and ↓ move through the list.
private struct NewsSplit: View {
    let items: [NewsItem]
    let open: (ReleaseNotes.Feature) -> Void

    @State private var selected = 0
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            // Scrolls too: a version with many features would otherwise run past the 320 points.
            ScrollViewReader { list in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0, item.feature == nil, items[index - 1].feature != nil {
                                Divider().padding(.horizontal, 8).padding(.vertical, 6)
                            }
                            Button { selected = index } label: {
                                HStack(spacing: 10) {
                                    FeatureGlyph(feature: item.feature)
                                    Text(item.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 36)
                                .background {
                                    if index == selected { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(index == selected ? .isSelected : [])
                            .id(index)
                        }
                    }
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onAppear { focused = true }
                }
                .scrollBounceBehavior(.basedOnSize)
                // The arrow keys can move the choice past the visible rows; the list follows it.
                .onChange(of: selected) { list.scrollTo(selected) }
            }
            .frame(width: 196)
            ScrollView {
                NewsDetail(item: items[min(selected, items.count - 1)], open: open)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(height: 320)
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        selected = min(max(selected + offset, 0), items.count - 1)
        return .handled
    }
}

/// The right side of the split sheet.
private struct NewsDetail: View {
    let item: NewsItem
    let open: (ReleaseNotes.Feature) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let feature = item.feature {
                HStack(spacing: 6) {
                    Circle().fill(feature.screen?.tint ?? .secondary).frame(width: 6, height: 6)
                    Text(feature.screen.map { "\($0.title) 화면" } ?? ReleaseNotes.settingsName)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Text(item.name).font(.title3.weight(.semibold)).padding(.top, 4).padding(.bottom, 8)
            NewsItemBody(item: item)
            if let feature = item.feature {
                Button { open(feature) } label: {
                    HStack(spacing: 4) {
                        Text("\(feature.screen?.title ?? ReleaseNotes.settingsName)에서 보기")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                }
                .padding(.top, 20)
            }
        }
    }
}

/// An item's text: a feature's line, points and note, or the list of fixes, other changes or skipped versions.
private struct NewsItemBody: View {
    let item: NewsItem

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch item {
            case .feature(let feature):
                Text(feature.line).fixedSize(horizontal: false, vertical: true)
                if !feature.points.isEmpty { Points(lines: feature.points) }
                if let note = feature.note {
                    Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            case .fixes(let lines), .others(let lines):
                Points(lines: lines)
            case .skipped(let versions):
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(versions, id: \.version) { notes in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(notes.version).font(.callout.monospacedDigit().weight(.medium))
                            Text(notes.summary.isEmpty ? notes.title : notes.summary).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private struct Points: View {
        let lines: [String]

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(.tertiary).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                        Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

/// Every item one after another, for a narrow sheet or a version without features.
private struct NewsFlow: View {
    let items: [NewsItem]
    let open: (ReleaseNotes.Feature) -> Void

    var body: some View {
        // A version without features has no symbols, so no column for them either.
        let glyphs = items.contains { $0.feature != nil }
        CappedScrollView(maxHeight: 420) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    HStack(alignment: .top, spacing: 14) {
                        if glyphs { FeatureGlyph(feature: item.feature) }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.name).font(.headline)
                                Spacer(minLength: 8)
                                if let feature = item.feature {
                                    Button("\(feature.screen?.title ?? ReleaseNotes.settingsName)에서 보기") { open(feature) }
                                        .buttonStyle(.link)
                                }
                            }
                            NewsItemBody(item: item)
                        }
                    }
                }
            }
        }
    }
}
