import SwiftUI

/// The first screen: what the Mac is busy with now, then one tile per area, two to a row. Every tile opens its own screen.
struct GlanceScreen: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(AIMonitor.self) private var ai
    @Environment(AIUsage.self) private var usage
    @Environment(AIStorage.self) private var storage
    @Environment(CleanupCoordinator.self) private var cleanup
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    /// Opens a screen, growing it out of the tapped tile's frame.
    let open: (Screen, CGRect) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gutter) {
                VitalsCard().riseIn(0)
                // Two columns at most, so the AI limits get half the width; the scheduled clean-up is a line below.
                LiquidGrid(minimumColumnWidth: 240, maximumColumns: 2) {
                    if let memory = system.memory { memoryTile(memory).riseIn(1) }
                    if let disk = system.disk { diskTile(disk).riseIn(2) }
                    if !usage.shown.isEmpty { usageTile.riseIn(3) } else if !usage.offered.isEmpty { usageOfferTile.riseIn(3) }
                    aiTile.riseIn(4)
                    appsTile.riseIn(5).gridSpan(.max)
                }
                LoopStrip(open: open).riseIn(6)
            }
            .readableColumn()
        }
        .softScrollEdges()
    }

    private func memoryTile(_ memory: MemoryUsage) -> some View {
        Tile(help: "메모리 화면 열기", action: { open(.memory, $0) }) {
            CardHeader("메모리", symbol: "memorychip") { OpenHint() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RollingText(text: memory.used.memoryText, value: Double(memory.used), size: 28)
                Text("/ \(memory.physical.memoryText)").font(.callout).foregroundStyle(.secondary)
            }
            MeterBar(fraction: memory.usedFraction, tint: memory.pressure?.tint ?? .blue)
            // What fills it: the compressed share is memory macOS squeezed, swap is what went to disk.
            Text(["사용 \((memory.usedFraction * 100).percentText)", "압축 \(memory.compressed.memoryText)",
                  memory.swapUsed > 0 ? "스왑 \(memory.swapUsed.memoryText)" : nil].compactMap(\.self).joined(separator: " · "))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func diskTile(_ disk: DiskUsage) -> some View {
        Tile(help: "디스크 화면 열기", action: { open(.disk, $0) }) {
            CardHeader(disk.name, symbol: "internaldrive") { OpenHint() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RollingText(text: disk.available.diskText, value: Double(disk.available), size: 28)
                Text("남음 · 전체 \(disk.total.diskText)").font(.callout).foregroundStyle(.secondary)
            }
            MeterBar(fraction: disk.usedFraction, tint: .blue)
            Text("사용 \((disk.usedFraction * 100).percentText)").font(.callout).foregroundStyle(.secondary)
            if let ready = readyBytes {
                Text("\(CleanupStatus.ready.title) \(ready.diskText)").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// The disk screen's "지워도 되는 것" total, from the same rows its group head counts; nil before a scan or when none.
    private var readyBytes: Int64? {
        // Either scan alone counts: the AI storage scan runs apart from the disk's, as the sidebar's number reads both.
        let bytes = CleanupCandidate.merged(cleanup, storage)
            .filter { $0.verdict.status == .ready && !$0.targets.isEmpty }
            .reduce(Int64(0)) { $0 + $1.bytes }
        return bytes > 0 ? bytes : nil
    }

    private var aiTile: some View {
        Tile(help: "AI 활동 화면 열기", action: { open(.aiActivity, $0) }) {
            CardHeader("AI", symbol: Screen.aiActivity.symbol) { OpenHint() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RollingText(text: "\(ai.totalSessions)", value: Double(ai.totalSessions), size: 28)
                Text("세션 · 도구 \(ai.tools.count)개 실행 중").font(.callout).foregroundStyle(.secondary)
            }
            if ai.tools.isEmpty {
                Text(ai.processSampledAt == nil ? "프로세스를 읽는 중입니다." : "실행 중인 AI 도구가 없습니다.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                SegmentBar(segments: AIVendor.allCases.map { vendor in
                    BarSegment(vendor.rawValue, Double(ai.tools.filter { $0.tool.vendor == vendor }.reduce(0) { $0 + $1.memory }), vendor.tint)
                }, height: 8)
                VStack(spacing: 6) {
                    ForEach(ai.tools.prefix(3)) { usage in
                        HStack(spacing: 8) {
                            Circle().fill(usage.tool.vendor.tint).frame(width: 8, height: 8)
                            Text(usage.tool.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(usage.memory.memoryText).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    /// Each account with every window, 5시간 first, two to a line: the numbers big enough to read at a glance.
    private var usageTile: some View {
        Tile(help: "AI 활동 화면 열기", action: { open(.aiActivity, $0) }) {
            CardHeader("AI 사용량", symbol: "bubble.left") { OpenHint() }
            ForEach(usage.shown) { account in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(account.tool.vendor.tint).frame(width: 8, height: 8)
                        Text(account.name).font(.body.weight(.medium))
                        Spacer(minLength: 8)
                        if let status = account.statusText { Text(status).font(.callout).foregroundStyle(.secondary) }
                    }
                    UsageWindowGrid(account: account, numberSize: 28)
                }
                .opacity(account.isFaded ? 0.45 : 1)
            }
        }
        .onAppear { usage.viewAppeared() }
    }

    /// No account on yet: the same card with each account's bar empty. The whole card opens Settings, where the accounts
    /// are turned on, so its trailing mark names that instead of the chevron that opens a screen.
    private var usageOfferTile: some View {
        Tile(help: "설정의 'AI 사용량'에서 계정을 켭니다", action: { _ in navigation.openUsageSettings(openSettings) }) {
            CardHeader("AI 사용량", symbol: "bubble.left") {
                Text("설정에서 켜기").font(.callout).foregroundStyle(.tint)
            }
            ForEach(usage.offered) { account in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(account.tool.vendor.tint).frame(width: 8, height: 8)
                        Text(account.name).font(.body.weight(.medium))
                        Spacer(minLength: 8)
                        Text("꺼짐").font(.callout).foregroundStyle(.secondary)
                    }
                    MeterBar(fraction: 0, tint: .clear)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(account.name) 사용량 꺼짐")
            }
            Text("켜면 각 프로그램에 로그인한 계정의 한도를 얼마나 썼는지 보여 줍니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var appsTile: some View {
        Tile(help: "메모리 화면 열기", action: { open(.memory, $0) }) {
            CardHeader("메모리를 많이 쓰는 앱", symbol: "square.stack.3d.up") { OpenHint() }
            AppUsageList(apps: Array(system.apps.prefix(4)))
        }
    }
}

/// The scheduled clean-up as one line under the grid: it is looked at now and then, so it does not take a tile from the
/// numbers.
private struct LoopStrip: View {
    @Environment(LoopScheduler.self) private var loop
    let open: (Screen, CGRect) -> Void

    var body: some View {
        Tile(help: "정기 정리 화면 열기", action: { open(.loop, $0) }) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: Screen.loop.symbol).foregroundStyle(.secondary)
                Text("정기 정리").font(.headline)
                Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                OpenHint()
            }
        }
        .accessibilityLabel("정기 정리, \(status)")
    }

    private var status: String {
        var parts = [loop.nextRun.map { "다음 정리 \($0.formatted(.relative(presentation: .named)))" } ?? "꺼짐"]
        if let last = loop.lastRun {
            parts.append("마지막 실행 \(last.date.formatted(.relative(presentation: .named))) · \(last.readySummary)")
        }
        return parts.joined(separator: " · ")
    }
}

/// CPU, GPU and memory pressure right now: a ring and a number each, read every two seconds.
struct VitalsCard: View {
    @Environment(SystemMonitor.self) private var system

    static let info = """
        CPU는 이 Mac의 코어 \(ProcessInfo.processInfo.activeProcessorCount)개를 모두 합친 값이라, 100%면 모든 코어가 쉬지 않고 일한다는 뜻입니다. \
        GPU는 그래픽 처리기가 바쁜 정도입니다.

        메모리 압력은 macOS가 남은 메모리를 얼마나 빠듯하게 보는지입니다. 높아지면 압축과 스왑이 늘고 색이 노랑, 빨강으로 바뀝니다. \
        2초마다 다시 잽니다.
        """

    /// Below this width the three cells put the value under the ring, so they stay on one row.
    nonisolated private static let sideBySideWidth: CGFloat = 3 * 170 + 2 * 16
    @State private var stacked = false

    var body: some View {
        let sample = system.vitals
        let pressure = system.memory?.pressure
        Card {
            CardHeader("활동", symbol: "gauge.with.dots.needle.50percent", info: Self.info)
            AdaptiveGrid(minimumColumnWidth: 100, maximumColumns: 3, spacing: 16, fillsRows: false) {
                ForEach(VitalSample.Vital.allCases, id: \.self) { vital in
                    cell(vital, sample: sample, pressure: pressure)
                }
            }
            // Decided by width alone: a layout that followed the text would flip when a value grows a digit.
            .onGeometryChange(for: Bool.self) { $0.size.width < Self.sideBySideWidth } action: { stacked = $0 }
        }
    }

    private func cell(_ vital: VitalSample.Vital, sample: VitalSample?, pressure: MemoryPressure?) -> some View {
        let value = sample?.value(of: vital)
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            ActivityRing(value: value, tint: vital.ringTint(pressure: pressure), lineWidth: 9)
                .frame(width: 64, height: 64)
            VStack(alignment: stacked ? .center : .leading, spacing: 2) {
                Text(vital.title).font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // Plain text: the value changes every two seconds, and rolling digits would never rest.
                    Text(value.map { ($0 * 100).percentText } ?? "–").font(Theme.numeral(28)).monospacedDigit()
                    if vital == .memory, value != nil, let pressure {
                        Text(pressure.shortTitle).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: stacked ? .center : .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vital.title)
        .accessibilityValue(sample == nil ? "재는 중" : vital.spokenValue(value, pressure: pressure))
    }
}
