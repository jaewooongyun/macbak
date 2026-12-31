import SwiftUI

// The AI usage looks the same wherever it shows (menu bar panel, 한눈에, AI 활동): every window of an account, 5시간
// first, each a bar in the vendor's color, red from 80% with a warning mark beside the number, since color alone must
// not carry the warning. Every number is the share used.

extension UsageWindow {
    var fraction: Double { min(max(used / 100, 0), 1) }

    var symbol: String? { isAtLimit ? "exclamationmark.triangle.fill" : isNearLimit ? "exclamationmark.triangle" : nil }

    func tint(_ vendor: AIVendor) -> Color { isNearLimit ? .red : vendor.tint }

    /// "52분 뒤 리셋", "3시간 10분 뒤 리셋", "2일 4시간 뒤 리셋"; nil without a reset time or once it has passed.
    func resetText(now: Date = .now) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let minutes = Int(resetsAt.timeIntervalSince(now) / 60)
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        let text = days > 0 ? "\(days)일" + (hours > 0 ? " \(hours)시간" : "")
            : hours > 0 ? "\(hours)시간" + (rest > 0 ? " \(rest)분" : "")
            : "\(max(rest, 1))분"
        return text + " 뒤 리셋"
    }

    /// What the menu bar shows: the share used, or the countdown once a short window is used up.
    func menuBarText(now: Date = .now) -> String { countdown(now: now) ?? used.percentText }

    /// "1:40", the time to reset, once a short window (5시간) is used up; nil otherwise.
    /// A longer limit keeps its percent: "4일" with no name beside it does not say what it counts.
    func countdown(now: Date = .now) -> String? {
        guard isAtLimit, isShort, let resetsAt, resetsAt > now else { return nil }
        let minutes = Int(resetsAt.timeIntervalSince(now) / 60)
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
}

extension UsageAccount {
    /// What stands where the numbers would, or nil when there are numbers.
    var statusText: String? {
        if needsSignIn { return "로그인 필요" }
        guard windows.isEmpty else { return nil }
        return problem == nil ? "확인 중" : "읽지 못함"
    }

    /// "5시간 28%, 주간 41%", or the status: what VoiceOver reads for the account.
    var spokenSummary: String {
        windows.isEmpty ? statusText ?? "" : windows.map { "\($0.name) \($0.used.percentText)" }.joined(separator: ", ")
    }

    /// The menu bar's bubble, with a mark while any window of the account is near or at its limit, as the memory symbol
    /// turns into a warning under pressure; a bare triangle would read the same as memory's.
    var menuBarSymbol: String {
        markedWindow.map { $0.isAtLimit ? "exclamationmark.bubble.fill" : "exclamationmark.bubble" } ?? "bubble.left"
    }

    /// The window that mark is about: one at its limit, or else one near it.
    var markedWindow: UsageWindow? { windows.first(where: \.isAtLimit) ?? windows.first(where: \.isNearLimit) }

    /// Numbers that may be behind: the last read failed, or a read is under way after a long gap.
    var isFaded: Bool { isStale || isCatchingUp }
}

/// "⚠︎ 85%": the number with its warning mark.
struct UsagePercent: View {
    let window: UsageWindow
    var font: Font = .body.monospacedDigit()

    var body: some View {
        HStack(spacing: 3) {
            if let symbol = window.symbol { Image(systemName: symbol).foregroundStyle(.red) }
            Text(window.used.percentText)
        }
        .font(font)
    }
}

/// "52분 뒤 리셋", or "5시간 · 52분 뒤 리셋" with the window's name. Updates once a minute, which is all it needs.
struct ResetText: View {
    let window: UsageWindow
    var named = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let text = window.resetText(now: context.date) {
                Text(named ? "\(window.name) · \(text)" : text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The fold mark of a row that opens in place (the disk screen's kind rows).
struct FoldChevron: View {
    let open: Bool

    var body: some View {
        Image(systemName: open ? "chevron.down" : "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .frame(width: 12)
    }
}

/// One window spelled out: name and number, the bar, then the reset.
struct UsageWindowRow: View {
    let window: UsageWindow
    let vendor: AIVendor
    /// A big rolling number, as the screens show it.
    var numberSize: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(window.name).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let symbol = window.symbol { Image(systemName: symbol).foregroundStyle(.red) }
                RollingText(text: window.used.percentText, value: window.used, size: numberSize)
            }
            MeterBar(fraction: window.fraction, tint: window.tint(vendor))
            ResetText(window: window)
        }
        .accessibilityElement(children: .combine)
    }
}

/// An account's windows two to a line, 5시간 first, so the main window and the weekly one read together.
/// - Note: Plain stacks rather than a lazy grid, which snapshots may not draw.
struct UsageWindowGrid: View {
    let account: UsageAccount
    var numberSize: CGFloat = 22

    var body: some View {
        let windows = account.windows
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(stride(from: 0, to: windows.count, by: 2)), id: \.self) { start in
                HStack(alignment: .top, spacing: 24) {
                    ForEach(start..<min(start + 2, windows.count), id: \.self) { index in
                        UsageWindowRow(window: windows[index], vendor: account.tool.vendor, numberSize: numberSize)
                            .frame(maxWidth: .infinity)
                    }
                    // A lone window keeps its half, so columns line up across accounts.
                    if start + 1 == windows.count { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
    }
}

/// The refresh button beside the time the numbers were read: one account's, or the oldest of all.
struct UsageRefresh: View {
    var account: UsageAccount?
    @Environment(AIUsage.self) private var usage

    var body: some View {
        HStack(spacing: 6) {
            if account?.isReading ?? usage.isReading {
                Text("확인 중").font(.callout).foregroundStyle(.secondary)
            } else if let readAt = account.map(\.readAt) ?? usage.readAt {
                // No numbers yet: the account's own line says why, so no age stands here.
                Freshness(date: readAt)
            }
            // Off for 30 seconds after a read; the clock, which nothing observes, turns it back on.
            TimelineView(.periodic(from: .now, by: 5)) { context in
                Button {
                    usage.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(!usage.canRefresh(now: context.date))
                .help("사용량 새로 읽기")
                .accessibilityLabel("사용량 새로 읽기")
            }
        }
    }
}

// Before any account is on, each place keeps the spot the numbers would take: a row per account whose program is on
// this Mac, its bar empty and "꺼짐" where the number goes, and a way to Settings, where the accounts are turned on.

/// An account not turned on yet: name, an empty bar and "꺼짐".
struct UsageOffRow: View {
    let account: UsageAccount
    var nameWidth: CGFloat = 52

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(account.tool.vendor.tint).frame(width: 8, height: 8)
            Text(account.name).frame(width: nameWidth, alignment: .leading)
            // No fill: a zero bar still draws its rounded cap, which reads as a little used.
            MeterBar(fraction: 0, tint: .clear)
            Text("꺼짐").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name) 사용량 꺼짐")
    }
}

/// Opens Settings at the AI usage accounts. It only opens Settings: turning an account on stays the person's choice there.
struct UsageSettingsButton: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("설정에서 켜기…") { navigation.openUsageSettings(openSettings) }
            .glassAction()
            .help("설정의 'AI 사용량'에서 계정을 켭니다")
    }
}
