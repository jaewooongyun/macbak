import SwiftUI

/// The first screen: the Mac's pulse, then one tile per area. Every tile opens its own screen.
struct GlanceScreen: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(AIMonitor.self) private var ai
    @Environment(AIUsage.self) private var usage
    @Environment(AIStorage.self) private var storage
    @Environment(CleanupCoordinator.self) private var cleanup
    @Environment(LoopScheduler.self) private var loop
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    /// Opens a screen, growing it out of the tapped tile's frame.
    let open: (Screen, CGRect) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gutter) {
                PulseHero().riseIn(0)
                LiquidGrid(minimumColumnWidth: 240, maximumColumns: 3) {
                    if let memory = system.memory { memoryTile(memory).riseIn(1) }
                    if let disk = system.disk { diskTile(disk).riseIn(2) }
                    aiTile.riseIn(3)
                    if !usage.shown.isEmpty { usageTile.riseIn(4) } else if !usage.offered.isEmpty { usageOfferTile.riseIn(4) }
                    loopTile.riseIn(5)
                    appsTile.riseIn(6).gridSpan(.max)
                }
            }
            .readableColumn()
        }
        .softScrollEdges()
    }

    private func memoryTile(_ memory: MemoryUsage) -> some View {
        Tile(help: "메모리 화면 열기", action: { open(.memory, $0) }) {
            CardHeader("메모리", symbol: "memorychip") { OpenHint() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RollingText(text: memory.used.memoryText, value: Double(memory.used), size: 22)
                Text("/ \(memory.physical.memoryText)").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let pressure = memory.pressure { StatusTag(pressure).font(.callout) }
            }
            MeterBar(fraction: memory.usedFraction, tint: memory.pressure?.tint ?? .blue)
            Text("사용 \((memory.usedFraction * 100).percentText)").font(.callout).foregroundStyle(.secondary)
            Sparkline(values: system.history.map { Double($0.used) }, sampleID: system.history.last?.id ?? 0, ceiling: Double(memory.physical),
                      capacity: SystemMonitor.historyCapacity, tint: memory.pressure?.tint ?? .blue)
                .frame(height: 30)
        }
    }

    private func diskTile(_ disk: DiskUsage) -> some View {
        Tile(help: "디스크 화면 열기", action: { open(.disk, $0) }) {
            CardHeader(disk.name, symbol: "internaldrive") { OpenHint() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RollingText(text: disk.available.diskText, value: Double(disk.available), size: 22)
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
        let bytes = (cleanup.all + (storage.report?.candidates ?? []))
            .filter { $0.verdict.status == .ready && !$0.targets.isEmpty }
            .reduce(Int64(0)) { $0 + $1.bytes }
        return bytes > 0 ? bytes : nil
    }

    private var aiTile: some View {
        Tile(help: "AI 활동 화면 열기", action: { open(.aiActivity, $0) }) {
            CardHeader("AI", symbol: Screen.aiActivity.symbol) { OpenHint() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                RollingText(text: "\(ai.totalSessions)", value: Double(ai.totalSessions), size: 34)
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
                    UsageWindowGrid(account: account)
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

    private var loopTile: some View {
        Tile(help: "정기 정리 화면 열기", action: { open(.loop, $0) }) {
            CardHeader("정기 정리", symbol: Screen.loop.symbol) { OpenHint() }
            if let next = loop.nextRun {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(next.formatted(.dateTime.hour().minute())).font(Theme.numeral(30)).monospacedDigit()
                    Text(next.formatted(.dateTime.weekday(.wide))).font(.callout).foregroundStyle(.secondary)
                }
                Text("다음 정리 \(next.formatted(.relative(presentation: .named)))").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("꺼짐").font(.title3.weight(.semibold))
            }
            if let last = loop.lastRun {
                Text("마지막 실행 \(last.date.formatted(.relative(presentation: .named))) · \(last.readySummary)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var appsTile: some View {
        Tile(help: "메모리 화면 열기", action: { open(.memory, $0) }) {
            CardHeader("메모리를 많이 쓰는 앱", symbol: "square.stack.3d.up") { OpenHint() }
            AppUsageList(apps: Array(system.apps.prefix(4)))
        }
    }
}

/// The Mac's pulse: a heart beating at the rate set by the busiest of CPU, GPU and memory, and the three as activity
/// rings, each with its peak over the last minute.
struct PulseHero: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    /// Each ring's peak over the last minute, from the samples this card saw arrive.
    @State private var peaks = PeakWindow()

    var body: some View {
        let reading = system.vitals.isEmpty ? nil : PulseReading(loads: system.vitals.map(\.load))
        let sample = system.vitals.last
        let wide = width == 0 || width >= 620
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 32)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        Card {
            layout {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Label {
                            Text("맥박").font(.headline)
                        } icon: {
                            BeatingHeart(bpm: reading?.bpm).frame(width: 16, height: 16)
                        }
                        InfoButton(text: PulseReading.info)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // The column has a fixed width, so rolling digits never push the rings beside them.
                        RollingText(text: reading.map { "\($0.bpm)" } ?? "–", value: Double(reading?.bpm ?? 0), size: 60)
                        Text("BPM").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(reading?.mood.title ?? "재는 중").font(.title2.weight(.semibold))
                }
                .frame(width: wide ? 210 : nil, alignment: .leading)

                AdaptiveGrid(minimumColumnWidth: 96, maximumColumns: 3, spacing: 16) {
                    ForEach(VitalSample.Vital.allCases, id: \.self) { vital in
                        ring(vital, sample: sample, bpm: reading?.bpm)
                    }
                }
            }
        }
        // The heart column and the rings flow between side by side and stacked as the window crosses 620pt.
        .animation(reduceMotion ? nil : Theme.morph, value: wide)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Samples held from before the card appeared are not dated: a sleep or a throttled timer can lie between them,
        // and an old spike would pass for a recent peak. Only the newest is stamped, so the peak builds up from here.
        .onAppear { stampNewest() }
        .onChange(of: system.vitals.last?.id) { stampNewest() }
    }

    private func ring(_ vital: VitalSample.Vital, sample: VitalSample?, bpm: Int?) -> some View {
        let value = sample?.value(of: vital)
        let pressure = system.memory?.pressure
        return VStack(spacing: 8) {
            ActivityRing(value: value, peak: peaks.peak(of: vital, in: system.vitals), tint: vital.ringTint(pressure: pressure), bpm: bpm)
                .frame(width: 96, height: 96)
            HStack(spacing: 4) {
                Text(vital.title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                if sample?.leader == vital, value != nil {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink)
                        .accessibilityLabel("맥박을 정하는 항목")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value.map { ($0 * 100).percentText } ?? "–").font(Theme.numeral(18)).monospacedDigit()
                if vital == .memory, value != nil, let pressure {
                    Text(pressure.shortTitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vital.title)
        .accessibilityValue(sample == nil ? "재는 중" : vital.spokenValue(value, pressure: pressure, leads: sample?.leader == vital))
    }

    private func stampNewest() {
        if let newest = system.vitals.last { peaks.stamp(newest.id) }
    }
}
