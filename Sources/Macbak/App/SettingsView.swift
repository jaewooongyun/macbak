import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("일반", systemImage: "gearshape") }
            CleanupAgesView()
                .tabItem { Label("정리 기준", systemImage: "clock.arrow.circlepath") }
            UserRulesView()
                .tabItem { Label("기기 AI 규칙", systemImage: "sparkles") }
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The menu bar item and updates.
struct GeneralSettingsView: View {
    @Environment(MenuBarSettings.self) private var settings
    @Environment(AppUpdater.self) private var updater

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle(isOn: $settings.isShown) {
                    HStack(spacing: 6) {
                        Text("메뉴 막대에 Macbak 보기")
                        InfoButton(text: "숨겨도 앱은 계속 실행됩니다. Dock 아이콘을 누르면 창이 다시 열립니다.")
                    }
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Toggle(isOn: $settings.content.pulse) {
                    Label("맥박 (CPU·GPU·메모리 부하)", systemImage: "heart")
                }
                Toggle(isOn: $settings.content.memory) {
                    Label("메모리 사용률", systemImage: "memorychip")
                }
                Toggle(isOn: $settings.content.disk) {
                    Label("디스크 남은 공간", systemImage: "internaldrive")
                }
            } header: {
                Text("보이는 항목")
            }
            .disabled(!settings.isShown)

            Section {
                Toggle("숫자", isOn: $settings.content.value)
                Toggle("움직이는 그래프", isOn: $settings.content.graph)
            } header: {
                Text("표시 방식")
            }
            .disabled(!settings.isShown || (!settings.content.pulse && !settings.content.memory && !settings.content.disk))

            Section("미리 보기") {
                MenuBarPreview()
            }
            .opacity(settings.isShown ? 1 : 0.4)

            Section {
                LabeledContent("현재 버전", value: updater.version)
                Toggle("자동으로 확인", isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.setAutomaticallyChecks($0) }))
                Toggle("새 버전을 자동으로 받아 설치",
                       isOn: Binding(get: { updater.automaticallyInstalls }, set: { updater.setAutomaticallyInstalls($0) }))
                    .disabled(!updater.automaticallyChecks)
                Button("지금 확인") { updater.checkNow() }
                    .disabled(!updater.canCheck)
            } header: {
                HStack(spacing: 6) {
                    Text("업데이트")
                    InfoButton(text: (updater.automaticallyChecks
                        ? "하루에 한 번 새 버전을 확인하고 있으면 설치할지 묻습니다."
                        : "자동 확인이 꺼져 있어 '지금 확인'을 누를 때만 새 버전을 확인합니다.")
                        + " 업데이트를 확인하고 내려받을 때만 GitHub의 배포 위치에 접속합니다.")
                }
            } footer: {
                // Why updates cannot be checked at all, a state and not an explanation.
                if let reason = updater.disabledReason {
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .disabled(updater.disabledReason != nil)
        }
        .formStyle(.grouped)
    }
}

/// How long each kind of item waits before a clean-up may take it.
struct CleanupAgesView: View {
    @Environment(CleanupSettings.self) private var settings

    var body: some View {
        Form {
            Section {
                ForEach(CleanupAges.Item.allCases, id: \.self) { item in
                    Picker(item.title, selection: Binding(get: { settings.ages[item] }, set: { settings.set(item, $0) })) {
                        ForEach(item.choices, id: \.self) { value in
                            Text("\(value)\(item.unit)").tag(value)
                        }
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    Text("이만큼 쓰지 않은 것만 정리합니다")
                    InfoButton(text: "짧게 고르면 정기 정리와 즉시 정리가 자동으로 지우는 범위도 넓어집니다. 열려 있는 파일과 실행 중인 앱은 기간과 상관없이 건드리지 않습니다. 값을 바꾸면 다시 검사해야 합니다.")
                }
            }

            Section {
                Button("기본값으로") { settings.resetToDefaults() }
                    .disabled(settings.ages == CleanupAges())
            }
        }
        .formStyle(.grouped)
    }
}

/// The folders the person approved after the on-device model proposed them, each with a way to take it back.
struct UserRulesView: View {
    @Environment(CleanupCoordinator.self) private var cleanup
    @State private var state = UserRuleStore.State.none
    @State private var working = false
    @State private var refused = false

    var body: some View {
        Form {
            Section {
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
            } header: {
                HStack(spacing: 6) {
                    Text("골라서 지울 것으로 바꾼 폴더")
                    InfoButton(text: "디스크 화면에서 \"골라서 지울 것으로 바꾸기\"를 누른 폴더가 여기 남습니다. 이 폴더는 미리 체크하지 않고 자동 정리에서도 뺍니다. 되돌리면 다시 \"지우면 안 되는 것\"이 됩니다.")
                }
            } footer: {
                if refused {
                    Text("정리하는 중에는 바꿀 수 없습니다. 끝난 뒤 다시 누르세요.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
        // Read again when a rule is approved or taken away anywhere, the disk window included.
        .task(id: cleanup.rulesChanged) { state = cleanup.rules() }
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

/// The live menu bar glyph on a light and a dark strip, with its width.
struct MenuBarPreview: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(MenuBarSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let image = MenuBarGlyph.image(for: settings.content, system: system)
        VStack(alignment: .leading, spacing: 10) {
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
