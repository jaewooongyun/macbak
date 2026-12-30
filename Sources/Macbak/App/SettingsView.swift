import SwiftUI

enum SettingsTab: String, CaseIterable, Hashable { case general, menuBar, cleanupAges, rules, updates, help

    var title: String {
        switch self {
        case .general: "일반"
        case .menuBar: "메뉴 막대"
        case .cleanupAges: "정리 기준"
        case .rules: "기기 AI 규칙"
        case .updates: "업데이트"
        case .help: "도움"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .cleanupAges: "clock.arrow.circlepath"
        case .rules: "sparkles"
        case .updates: "newspaper"
        case .help: "exclamationmark.bubble"
        }
    }
}

/// Settings in two columns: the list of panes on the left, the chosen pane on the right. The content is a fixed
/// 720×560; a pane taller than that scrolls, so the window never runs past a laptop screen.
struct SettingsView: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(AppUpdater.self) private var updater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.settingsFit) private var reportFit
    @FocusState private var listFocused: Bool

    static let size = CGSize(width: 720, height: 560)

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(eyebrow: "Macbak \(updater.version)", title: "설정")
            HStack(alignment: .top, spacing: 28) {
                list.frame(width: 180)
                ScrollView {
                    // One stack: a pane's body is several sections, and modifiers on it would go to each section.
                    VStack(alignment: .leading, spacing: 0) { pane }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 4)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reportFit?(navigation.settingsTab, $0, nil) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reportFit?(navigation.settingsTab, nil, $0) }
            }
        }
        .padding(24)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .toggleStyle(TrailingSwitch())
        // Settings can open before the main window or the menu bar panel has: let a sheet request from here open it.
        .onAppear { if MainWindow.open == nil { MainWindow.open = openWindow } }
    }

    private var list: some View {
        @Bindable var navigation = navigation
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                if tab == .help { Divider().padding(.horizontal, 8).padding(.vertical, 6) }
                Button { navigation.settingsTab = tab } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 15))
                            .foregroundStyle(tab == .help ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .frame(width: 24)
                        Text(tab.title)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background {
                        if tab == navigation.settingsTab {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == navigation.settingsTab ? .isSelected : [])
            }
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.upArrow) { step(-1) }
    }

    @ViewBuilder
    private var pane: some View {
        switch navigation.settingsTab {
        case .general: GeneralSettingsView()
        case .menuBar: MenuBarSettingsView()
        case .cleanupAges: CleanupAgesView()
        case .rules: UserRulesView()
        case .updates: UpdateSettingsView()
        case .help: HelpSettingsView()
        }
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        let tabs = SettingsTab.allCases
        guard let index = tabs.firstIndex(of: navigation.settingsTab) else { return .ignored }
        navigation.settingsTab = tabs[min(max(index + offset, 0), tabs.count - 1)]
        return .handled
    }
}

extension EnvironmentValues {
    /// Told a pane's content height or its viewport height as they change; nil outside the snapshot runner.
    @Entry var settingsFit: ((SettingsTab, CGFloat?, CGFloat?) -> Void)? = nil
}

// MARK: - Pane parts

/// Every switch in Settings sits at the row's trailing edge, after its label.
private struct TrailingSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.label
            Spacer(minLength: 8)
            // No label of its own: VoiceOver already names the switch from the row's label (measured with AX), and giving
            // it the label too made it read twice.
            Toggle("", isOn: configuration.$isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}

/// A titled group of rows split by hairlines, the shape of every pane.
struct SettingsSection<Content: View>: View {
    var title: String?
    var info: String?
    @ViewBuilder let content: Content
    @Environment(\.drawnParts) private var drawn

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    if let info { InfoButton(text: info) }
                }
                .padding(.bottom, 6)
            }
            // A Group hands its modifiers to each row, so every row gets the height and the hairline under it.
            Group { content }
                .frame(minHeight: 34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Divider() }
        }
        .padding(.bottom, 22)
        .onAppear { if let title { drawn?.sections.insert(title) } }
    }
}

/// Settings that are not about one screen: the AI accounts whose usage Macbak reads, and the digests of new versions.
struct GeneralSettingsView: View {
    @Environment(AIUsage.self) private var usage
    @Environment(ToolReleases.self) private var releases

    var body: some View {
        SettingsSection(title: "AI 사용량", info: Self.usageInfo) {
            ForEach(usage.accounts) { account in
                Toggle(isOn: Binding(get: { account.isOn }, set: { usage.setOn($0, for: account.id) })) {
                    HStack(spacing: 8) {
                        Text(account.name)
                        Spacer(minLength: 8)
                        if let status = usageStatus(account) { Text(status).foregroundStyle(.secondary) }
                    }
                }
                .disabled(!account.isOn && UsageReader.installed(account.source).isEmpty)
            }
        }
        SettingsSection(title: Screen.aiUpdates.title, info: Self.updatesInfo) {
            Toggle(isOn: Binding(get: { releases.isOn }, set: { releases.setOn($0) })) {
                HStack(spacing: 8) {
                    Text("새 버전을 한국어로 요약")
                    Spacer(minLength: 8)
                    if let status = updatesStatus { Text(status).foregroundStyle(.secondary) }
                }
            }
        }
    }

    /// Only what the screen has already found out; Settings asks no program itself.
    private var updatesStatus: String? {
        switch releases.connection {
        case .missing: "Claude Code가 설치되지 않음"
        case .signedOut: "로그인 필요"
        case .notSubscription: "Claude 구독 로그인 필요"
        case .unknown, .ready: nil
        }
    }

    static let updatesInfo = """
        AI 업데이트 화면을 보는 동안 이 Mac의 Claude Code가 공개된 변경 기록을 읽고 핵심을 한국어로 요약합니다. \
        버전마다 한 번, 사용자의 Claude 한도를 조금 씁니다. 자동으로는 도구마다 최신 다섯 버전까지만 요약하고, 그 밖의 버전은 고를 때 요약합니다.

        Claude 구독으로 로그인했을 때만 요약합니다. 쓴 만큼 요금을 내는 API 키로는 요약하지 않습니다.

        끄면 새로 요약하지 않습니다. 이미 만든 요약은 그대로 볼 수 있습니다. 화면을 한 번 연 뒤에는 꺼 두어도 하루에 한 번 GitHub에서 새 버전이 있는지 확인합니다.
        """

    private func usageStatus(_ account: UsageAccount) -> String? {
        guard account.isOn else { return UsageReader.installed(account.source).isEmpty ? "설치되지 않음" : nil }
        if account.problem == .missing { return "설치되지 않음" }
        if account.needsSignIn { return "로그인 필요" }
        if let readAt = account.readAt { return readAt.formatted(.relative(presentation: .numeric)) + " 확인" }
        return account.problem == nil ? "확인 중" : "읽지 못함"
    }

    static let usageInfo = """
        Claude Code와 GPT CLI에 로그인한 계정을 그대로 씁니다. Macbak에서 계정을 따로 입력하지 않습니다.

        켠 계정은 Macbak이 그 도구의 프로그램(Claude Code · GPT CLI)을 잠깐 실행해 회사 서버에 남은 한도를 묻습니다. \
        Macbak은 로그인 정보와 대화 내용을 읽지 않습니다. 묻는 동안 대화 기록도 남지 않습니다.

        창이나 패널이 열려 있거나 이 Mac에서 대화 중이면 2분마다, 그 밖에는 15분마다 묻습니다. 화면이 잠겼거나 잠자는 동안에는 묻지 않습니다.
        """
}

/// The menu bar item: whether it shows, what it shows and how, with a live preview.
struct MenuBarSettingsView: View {
    @Environment(MenuBarSettings.self) private var settings
    @Environment(AIUsage.self) private var usage
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        @Bindable var settings = settings
        SettingsSection {
            Toggle(isOn: $settings.isShown) {
                HStack(spacing: 6) {
                    Text("메뉴 막대에 Macbak 보기")
                    InfoButton(text: "보이는 동안에는 Dock이나 ⌘Q로 종료해도 창만 닫히고 메뉴 막대에 남습니다. 완전히 끝내려면 패널의 '종료'를 누릅니다. 숨기면 Dock에 늘 있고 평소처럼 종료됩니다.")
                }
            }
        }

        SettingsSection(title: "보이는 항목") {
            item("CPU (Mac 전체)", "gauge.with.dots.needle.50percent", $settings.content.cpu)
            item("메모리 사용률", "memorychip", $settings.content.memory)
            item("디스크 남은 공간", "internaldrive", $settings.content.disk)
            // Needs an account turned on in 일반; once on, it can always be turned off.
            let noAccount = !settings.content.ai && !usage.accounts.contains(where: \.isOn)
            // Not one Toggle: disabling it would disable the button in its label too.
            HStack(spacing: 8) {
                Label("AI 사용량", systemImage: "bubble.left")
                InfoButton(text: Self.usageInfo)
                Spacer(minLength: 8)
                if noAccount {
                    Button("일반 칸 열기") { navigation.settingsTab = .general }
                        .help("일반 칸에서 AI 계정을 켜면 고를 수 있습니다")
                }
                Toggle("AI 사용량", isOn: $settings.content.ai).labelsHidden().toggleStyle(.switch).disabled(noAccount)
            }
            if settings.content.ai, usage.shown.count > 1 {
                Picker("AI 계정", selection: Binding(get: { usage.menuBarAccount(settings.content.aiAccount)?.id },
                                                   set: { settings.content.aiAccount = $0 })) {
                    ForEach(usage.shown) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.segmented)
            }
        }
        .disabled(!settings.isShown)

        SettingsSection(title: "표시 방식") {
            Toggle("숫자", isOn: $settings.content.value)
            Toggle("움직이는 그래프", isOn: $settings.content.graph)
        }
        .disabled(!settings.isShown
                  || (!settings.content.cpu && !settings.content.memory && !settings.content.disk && !settings.content.ai))

        SettingsSection(title: "미리 보기") {
            MenuBarPreview().padding(.vertical, 8)
        }
        .opacity(settings.isShown ? 1 : 0.4)
    }

    static let usageInfo = """
        고른 계정의 5시간 한도를 쓴 비율입니다. 다 쓰면 '1:40'처럼 리셋까지 남은 시간으로 바뀝니다. 5시간 한도가 없는 GPT 계정은 그 계정의 한도를 보여 줍니다.

        느낌표는 그 계정의 한도가 주간까지 하나라도 80% 이상 찼다는 뜻이고, 100%면 말풍선이 채워집니다. 다른 계정의 한도는 메뉴 막대를 누르면 나옵니다.
        """

    private func item(_ title: String, _ symbol: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Label(title, systemImage: symbol) }
    }
}

/// How long each kind of item waits before a clean-up may take it.
struct CleanupAgesView: View {
    @Environment(CleanupSettings.self) private var settings

    var body: some View {
        SettingsSection(title: "이만큼 쓰지 않은 것만 정리합니다",
                        info: "짧게 고르면 정기 정리와 즉시 정리가 자동으로 지우는 범위도 넓어집니다. 열려 있는 파일과 실행 중인 앱은 기간과 상관없이 건드리지 않습니다. 값을 바꾸면 다시 검사해야 합니다.") {
            ForEach(CleanupAges.Item.allCases, id: \.self) { item in
                HStack {
                    Text(item.title)
                    Spacer(minLength: 8)
                    Picker(item.title, selection: Binding(get: { settings.ages[item] }, set: { settings.set(item, $0) })) {
                        ForEach(item.choices, id: \.self) { value in
                            Text("\(value)\(item.unit)").tag(value)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
        Button("기본값으로") { settings.resetToDefaults() }
            .disabled(settings.ages == CleanupAges())
    }
}

/// The folders the person approved after the on-device model proposed them, each with a way to take it back.
struct UserRulesView: View {
    @Environment(CleanupCoordinator.self) private var cleanup
    @State private var state = UserRuleStore.State.none
    @State private var working = false
    @State private var refused = false

    var body: some View {
        SettingsSection(title: "골라서 지울 것으로 바꾼 폴더",
                        info: "디스크 화면에서 \"골라서 지울 것으로 바꾸기\"를 누른 폴더가 여기 남습니다. 이 폴더는 미리 체크하지 않고 자동 정리에서도 뺍니다. 되돌리면 다시 \"지우면 안 되는 것\"이 됩니다.") {
            if state == .unreadable {
                Text("규칙 파일을 읽을 수 없어 규칙을 쓰지 않습니다. 파일은 그대로 둡니다.")
            } else if state.paths.isEmpty {
                Text("승인한 규칙이 없습니다.").foregroundStyle(.secondary)
            }
            ForEach(state.paths.sorted(), id: \.self) { folder in
                HStack {
                    Text("~/" + folder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("되돌리기") { revoke(folder) }
                        .disabled(working)
                }
            }
        }
        if refused {
            Text("정리하는 중에는 바꿀 수 없습니다. 끝난 뒤 다시 누르면 됩니다.").foregroundStyle(.secondary)
        }
        // Read again when a rule is approved or taken away anywhere, the disk window included.
        Color.clear.frame(height: 0).task(id: cleanup.rulesChanged) { state = cleanup.rules() }
    }

    private func revoke(_ folder: String) {
        working = true
        Task {
            refused = !(await cleanup.revoke(folder))
            state = cleanup.rules()
            working = false
        }
    }
}

/// Sparkle's update checks, or an edition's from GitHub, and the news bundled with this version.
struct UpdateSettingsView: View {
    @Environment(AppUpdater.self) private var updater
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        SettingsSection(title: "업데이트", info: info) {
            HStack {
                Text("현재 버전")
                Spacer(minLength: 8)
                Text(updater.version).monospacedDigit().foregroundStyle(.secondary)
                // The notes come with the app, so this works with updates off too.
                Button("업데이트 소식") { MainWindow.showSheet(.news, navigation: navigation) }
            }
            if let github = updater.github {
                if github.hasNews { GitHubUpdateRow(update: github).padding(.vertical, 6) }
            } else {
                Group {
                    Toggle("자동으로 확인", isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.setAutomaticallyChecks($0) }))
                    Toggle("새 버전을 자동으로 받아 설치",
                           isOn: Binding(get: { updater.automaticallyInstalls }, set: { updater.setAutomaticallyInstalls($0) }))
                        .disabled(!updater.automaticallyChecks)
                }
                .disabled(updater.disabledReason != nil)
            }
        }
        HStack(spacing: 8) {
            Button("지금 확인") { updater.checkNow() }
                .disabled(!updater.canCheck || updater.disabledReason != nil)
            if let github = updater.github {
                if github.step == .checking {
                    ProgressView().controlSize(.small)
                } else if !github.hasNews, github.checkedAt != nil {
                    Text("최신 버전입니다").foregroundStyle(.secondary)
                }
            }
        }
        // Why updates cannot be checked at all: a state, not an explanation.
        if let reason = updater.disabledReason {
            Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
        }
    }

    private var info: String {
        guard updater.github == nil else {
            return "하루에 한 번 GitHub에서 새 버전을 확인합니다. '설치'를 누르면 받아서 확인한 뒤 앱을 끝내고 새 버전으로 다시 엽니다. 정리하는 중이면 끝난 뒤에 설치합니다. 이 Mac의 gh에 로그인한 계정을 쓰고, 확인하고 내려받을 때만 GitHub에 접속합니다."
        }
        return (!updater.automaticallyChecks
            ? "자동 확인이 꺼져 있어 '지금 확인'을 누를 때만 새 버전을 확인합니다."
            : updater.automaticallyInstalls
            // Sparkle installs a downloaded update on a real quit, and asks after a week without one.
            ? "하루에 한 번 새 버전을 확인해 미리 받아 두고 앱을 완전히 끝낼 때(패널의 '종료' 등) 설치합니다. 일주일 넘게 끝내지 않으면 설치할지 묻습니다."
            : "하루에 한 번 새 버전을 확인하고 있으면 설치할지 묻습니다.")
            + " 업데이트를 확인하고 내려받을 때만 GitHub의 배포 위치에 접속합니다."
    }
}

/// Where to report a problem.
struct HelpSettingsView: View {
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        SettingsSection {
            HStack(spacing: 6) {
                Text("문제 보고")
                InfoButton(text: IssueWording.current.settings)
                Spacer(minLength: 8)
                Button("보고하기…") { MainWindow.showSheet(.report, navigation: navigation) }
            }
        }
    }
}

extension EnvironmentValues {
    /// Snapshots read the glyph's width here, and whether the preview warns about it.
    @Entry var glyphFit: ((_ width: CGFloat, _ warns: Bool) -> Void)? = nil
}

/// The live menu bar glyph on a light and a dark strip, with a warning when it grows wide.
struct MenuBarPreview: View {
    /// Wider than this, the item may sit under the notch on a MacBook with a full menu bar.
    static let wideGlyph: CGFloat = 200
    @Environment(SystemMonitor.self) private var system
    @Environment(MenuBarSettings.self) private var settings
    @Environment(AIUsage.self) private var usage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.glyphFit) private var glyphFit

    var body: some View {
        let image = MenuBarGlyph.image(for: settings.content, system: system, usage: usage)
        let width = image.size.width
        let wide = width > Self.wideGlyph
        VStack(alignment: .leading, spacing: 10) {
            // Above the strips, so it shows without scrolling the pane.
            if wide {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("폭 \(Int(width))pt · 노치에 가려질 수 있습니다").foregroundStyle(.secondary)
                    InfoButton(text: "노치가 있는 Mac에서는 메뉴 막대 아이콘이 가려질 수 있습니다. 항목이나 그래프를 줄이면 폭이 줄어듭니다.")
                }
                .font(.callout)
            }
            // Side by side while the item is narrow; stacked once both strips no longer fit the window (every metric
            // with values and graphs is about 270pt), so the preview cannot widen the whole form past the window.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    strip(image, scheme: .light)
                    strip(image, scheme: .dark)
                }
                VStack(spacing: 8) {
                    strip(image, scheme: .light)
                    strip(image, scheme: .dark)
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.stateChange, value: settings.content)
        .onChange(of: width, initial: true) { glyphFit?(width, wide) }
    }

    private func strip(_ image: NSImage, scheme: ColorScheme) -> some View {
        Image(nsImage: image)
            .renderingMode(.template)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.background))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
            .environment(\.colorScheme, scheme)
            .accessibilityHidden(true)
    }
}
