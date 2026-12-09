import Charts
import SwiftUI

/// AI tools by vendor: live CPU stacked by vendor, one card per vendor with its tools' sessions and jobs, then the processes.
/// Everything here comes from `AITool.catalog`, so a new tool shows up without touching this file.
struct AIActivityScreen: View {
    @Environment(AIMonitor.self) private var monitor
    @Environment(AIUsage.self) private var usage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.gutter) {
                nowCard.riseIn(0)
                LiquidGrid(minimumColumnWidth: 300, maximumColumns: 3) {
                    ForEach(visibleVendors, id: \.self) { vendor in
                        VendorCard(vendor: vendor, tools: tools(of: vendor))
                    }
                }
                .riseIn(1)
                processesCard.riseIn(2)
            }
            .readableColumn()
        }
        .softScrollEdges()
        .onAppear { usage.viewAppeared() }
    }

    /// A tool is worth a row when it runs, or has left logs or jobs behind.
    private func isVisible(_ tool: AITool) -> Bool {
        monitor.usage(of: tool) != nil || (monitor.activity?.sessions[tool.id]?.logs ?? 0) > 0 || monitor.activity?.jobs[tool.id] != nil
    }

    private func tools(of vendor: AIVendor) -> [AITool] {
        AITool.catalog.filter { $0.vendor == vendor && isVisible($0) }
    }

    /// Vendors with a tool worth a row, or an account whose usage is on or can be turned on.
    private var visibleVendors: [AIVendor] {
        AIVendor.allCases.filter { vendor in
            !tools(of: vendor).isEmpty || (usage.shown + usage.offered).contains { $0.tool.vendor == vendor }
        }
    }

    private var nowCard: some View {
        Card {
            CardHeader("지금 AI", symbol: "waveform", info: Self.nowInfo) {
                Freshness(date: monitor.processSampledAt)
            }
            AdaptiveGrid(minimumColumnWidth: 130, maximumColumns: 4, spacing: 12) {
                MetricView(value: "\(monitor.tools.count)개", caption: "실행 중인 도구")
                MetricView(value: "\(monitor.totalSessions)개", caption: "세션")
                MetricView(value: monitor.totalCPU.coreText, caption: "CPU")
                MetricView(value: monitor.totalMemory.memoryText, caption: "메모리")
            }
            VendorCPUChart().frame(height: 140)
            if !offTools.isEmpty {
                Text("꺼진 도구: " + offTools.map(\.name).joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// Tools listed below for what they left behind, though no process of theirs was in the latest complete sample. A
    /// missing usage reading alone does not mean a tool is off: a tool is running once any process of it was seen.
    private var offTools: [AITool] {
        guard let running = monitor.runningToolIDs else { return [] }
        return AITool.catalog.filter { isVisible($0) && !running.contains($0.id) }
    }

    /// The now card's ⓘ: how often it reads, what CPU and "대기" mean, and what it reads.
    static let nowInfo = """
        2초마다 갱신합니다.

        AI 도구의 CPU는 코어 몇 개를 쉬지 않고 쓴 만큼인지로 셉니다. 이 Mac에는 코어가 \(ProcessInfo.processInfo.activeProcessorCount)개 있습니다.

        백그라운드 작업의 대기는 입력이나 사용량 한도를 기다리는 작업입니다.

        대화 내용은 읽지 않습니다. 프로세스 이름과 경로, 세션 파일 이름과 수정 시각, 작업 상태만 읽습니다.
        """

    private var processesCard: some View {
        Card {
            CardHeader("실행 중인 프로세스", symbol: "square.stack.3d.up") {
                Text("메모리 많은 순").font(.callout).foregroundStyle(.secondary)
            }
            if monitor.tools.isEmpty {
                Text(monitor.processSampledAt == nil ? "프로세스를 읽는 중입니다." : "실행 중인 AI 도구가 없습니다.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            } else {
                let largest = Double(monitor.tools.map(\.memory).max() ?? 1)
                // One scale for every row, at least one core, so rows compare and a light tool stays near the floor.
                let cpuCeiling = max(100, monitor.history.flatMap(\.cpuByTool.values).max() ?? 0)
                VStack(spacing: 12) {
                    ForEach(monitor.tools) { usage in
                        AIToolRow(usage: usage, largest: largest, cpuHistory: monitor.history.map { $0.cpuByTool[usage.tool.id] ?? 0 },
                                  cpuCeiling: cpuCeiling, sampleID: monitor.history.last?.id ?? 0)
                    }
                }
                // Animate tools appearing, leaving or reordering; per-sample memory changes would keep rows moving.
                .animation(reduceMotion ? nil : Theme.stateChange, value: monitor.tools.map(\.id))
            }
        }
    }
}

private struct VendorCard: View {
    let vendor: AIVendor
    let tools: [AITool]
    @Environment(AIMonitor.self) private var monitor
    @Environment(AIUsage.self) private var usage

    var body: some View {
        let running = tools.filter { monitor.usage(of: $0) != nil }.count
        let accounts = usage.shown.filter { $0.tool.vendor == vendor }
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(vendor.tint).frame(width: 10, height: 10)
                Text(vendor.name).font(.headline)
                Spacer(minLength: 8)
                if let account = accounts.first {
                    UsageRefresh(account: account)
                } else {
                    Text(running > 0 ? "\(running)개 실행 중" : "실행 중 아님").font(.callout).foregroundStyle(.secondary)
                }
            }
            ForEach(accounts) { account in
                UsageBlock(account: account)
                Divider()
            }
            ForEach(usage.offered.filter { $0.tool.vendor == vendor }) { account in
                UsageOfferBlock(account: account)
                Divider()
            }
            ForEach(tools) { tool in
                ToolActivity(tool: tool)
                if tool.id != tools.last?.id { Divider() }
            }
        }
    }
}

/// Every window of the account, big numbers side by side, 5시간 first, each with its bar and reset.
private struct UsageBlock: View {
    let account: UsageAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let status = account.statusText {
                Text(status).foregroundStyle(.secondary)
                if account.needsSignIn {
                    Text("\(account.tool.name)에 로그인하면 다음 확인 때 보입니다.").font(.callout).foregroundStyle(.secondary)
                }
            }
            UsageWindowGrid(account: account, numberSize: 28)
        }
        .opacity(account.isFaded ? 0.45 : 1)
    }
}

/// An account not turned on yet: its row with the bar empty, what turning it on shows, and the way to Settings.
private struct UsageOfferBlock: View {
    let account: UsageAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            UsageOffRow(account: account, nameWidth: 60)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("켜면 이 계정의 한도를 얼마나 썼는지 보여 줍니다.").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                UsageSettingsButton().controlSize(.small)
            }
        }
    }
}

/// A tool on one line, whether it runs and its sessions; opened, its recent conversations and background jobs.
private struct ToolActivity: View {
    let tool: AITool
    @Environment(AIMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false

    var body: some View {
        let usage = monitor.usage(of: tool)
        let stats = monitor.activity?.sessions[tool.id]
        let jobs = monitor.activity?.jobs[tool.id]
        VStack(alignment: .leading, spacing: 10) {
            if stats == nil && jobs == nil {
                header(usage, opens: false)
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : Theme.stateChange) { open.toggle() }
                } label: {
                    header(usage, opens: true).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(open ? "펼침" : "접힘")
            }
            if open, let stats {
                ActivityLadder(stats: stats)
            }
            if open, let jobs {
                // One line when it fits; then the title above the dots; in a narrow card, one dot per line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        jobsTitle
                        dots(jobs)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        jobsTitle
                        HStack(spacing: 12) { dots(jobs) }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        jobsTitle
                        dots(jobs)
                    }
                }
                .font(.callout)
            }
        }
    }

    private func header(_ usage: AIToolUsage?, opens: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: tool.symbol).foregroundStyle(.secondary).frame(width: 20)
            Text(tool.name).font(.body.weight(.semibold))
            Spacer(minLength: 8)
            if let usage {
                StatusTag(title: usage.sessions > 0 ? "세션 \(usage.sessions)개" : "실행 중", symbol: "circle.fill", tint: .green)
                    .font(.callout)
                    .imageScale(.small)
            }
            if opens { FoldChevron(open: open) }
        }
    }

    private var jobsTitle: some View { Text("백그라운드 작업").foregroundStyle(.secondary) }

    /// Job counts by state. Each dot keeps its text on one line (`fixedSize`), so a tight layout moves whole dots
    /// rather than wrapping "실행 3" in two.
    @ViewBuilder
    private func dots(_ jobs: JobStats) -> some View {
        LegendDot(color: .green, text: "실행 \(jobs.running)").fixedSize()
        if jobs.waiting > 0 {
            LegendDot(color: .yellow, text: "대기 \(jobs.waiting)").fixedSize()
        }
        LegendDot(color: .gray, text: "끝남 \(jobs.finished)").fixedSize()
        if jobs.unknown > 0 {
            LegendDot(color: .orange, text: "확인 못 함 \(jobs.unknown)").fixedSize()
        }
    }
}

private struct LegendDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).monospacedDigit()
        }
    }
}

/// Conversations updated within 5 minutes, an hour, a day and a week, as four numbers; an empty period reads quieter.
private struct ActivityLadder: View {
    let stats: SessionStats

    var body: some View {
        let steps = [("5분", stats.within5m), ("1시간", stats.within1h), ("24시간", stats.within24h), ("7일", stats.within7d)]
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ForEach(steps, id: \.0) { label, count in
                VStack(spacing: 4) {
                    Text("\(count)").font(Theme.numeral(15)).monospacedDigit().contentTransition(.numericText())
                        .foregroundStyle(count > 0 ? .primary : .tertiary)
                    Text(label).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("최근 갱신된 대화")
        .accessibilityValue(steps.map { "\($0.0) 안 \($0.1)개" }.joined(separator: ", "))
    }
}

struct AIToolRow: View {
    let usage: AIToolUsage
    let largest: Double
    let cpuHistory: [Double]
    /// The top of the CPU line, shared by every row.
    let cpuCeiling: Double
    let sampleID: Int

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(usage.tool.vendor.tint).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(usage.tool.name).font(.body.weight(.medium)).lineLimit(1)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 140, maxWidth: 220, alignment: .leading)
            Sparkline(values: cpuHistory, sampleID: sampleID, ceiling: cpuCeiling, capacity: AIMonitor.historyCapacity, tint: usage.tool.vendor.tint)
                .frame(width: 96, height: 24)
                .help("최근 2분 CPU")
            MeterBar(fraction: Double(usage.memory) / max(largest, 1), tint: usage.tool.vendor.tint)
            Text(usage.memory.memoryText)
                .font(.body.monospacedDigit())
                .frame(width: 76, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = ["프로세스 \(usage.processes)개"]
        if usage.sessions > 0 { parts.append("세션 \(usage.sessions)개") }
        parts.append(usage.cpu.coreText)
        return parts.joined(separator: " · ")
    }
}

/// AI CPU over the last two minutes, stacked by vendor. It steps once per sample instead of scrolling.
struct VendorCPUChart: View {
    @Environment(AIMonitor.self) private var monitor

    var body: some View {
        let history = monitor.history
        let vendors = AIVendor.allCases.filter { vendor in history.contains { $0.cpu(of: vendor) > 0.05 } }
        let last = history.last?.id ?? 0
        let ceiling = max(100, (history.map(\.cpu).max() ?? 0) * 1.2)
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(vendors, id: \.self) { vendor in
                    ForEach(history) { sample in
                        AreaMark(x: .value("시점", sample.id), y: .value("CPU", sample.cpu(of: vendor)), stacking: .standard)
                            .foregroundStyle(by: .value("제조사", vendor.name))
                            .interpolationMethod(.monotone)
                    }
                }
            }
            .chartForegroundStyleScale(domain: vendors.map(\.name), range: vendors.map(\.tint))
            .chartLegend(.hidden)
            .chartXScale(domain: (last - AIMonitor.historyCapacity + 1)...max(last, 1))
            .chartYScale(domain: 0...ceiling)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let cpu = value.as(Double.self) { Text(cpu.coreText).font(.callout) }
                    }
                }
            }
            HStack(spacing: 14) {
                ForEach(vendors, id: \.self) { vendor in
                    LegendDot(color: vendor.tint, text: vendor.name)
                }
                Spacer()
                Text("최근 2분").foregroundStyle(.secondary)
            }
            .font(.callout)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("제조사별 AI CPU 사용량 변화")
        .accessibilityValue("현재 \(monitor.totalCPU.coreText)")
    }
}
