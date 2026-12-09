import SwiftUI

struct AIStorageScreen: View {
    @Environment(AIStorage.self) private var storage
    @Environment(AIMonitor.self) private var monitor
    @Environment(CleanupCoordinator.self) private var cleanup

    var body: some View {
        CleanupBoard(
            // Its own rows, with the finished jobs as the later of the two job scans saw them: what a run checks.
            candidates: CleanupCandidate.merged(cleanup.all.filter(\.isJobScratch), storage.report?.candidates ?? [],
                                                jobsRead: (cleanup.projectsScannedAt, storage.report?.scannedAt)),
            title: "정리 후보",
            origin: .aiStorage,
            scanning: storage.scanning,
            // A second try's scan: finished jobs' rows come from whichever scan read them later, so this one renews them.
            refresh: { _ in
                if storage.isStale {
                    await monitor.wake()
                    await storage.scan(using: monitor)
                }
            },
            onFinished: { Task { await storage.scan(using: monitor) } }
        ) { _ in
            summaryCard
        }
        .task {
            if storage.isStale { await storage.scan(using: monitor) }
        }
    }

    private var summaryCard: some View {
        Card {
            CardHeader("AI 데이터", symbol: Screen.aiStorage.symbol, info: Self.info) {
                if storage.scanning {
                    ProgressView().controlSize(.small)
                    Text("검사하는 중…").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("다시 검사") { Task { await storage.scan(using: monitor) } }
                        .glassAction()
                }
            }
            if let report = storage.report {
                let total = report.totals.reduce(0) { $0 + $1.bytes }
                let partial = report.totals.contains(where: \.partial)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text((partial ? "≥ " : "") + total.diskText).font(Theme.numeral(40)).monospacedDigit()
                    Text("AI 도구가 쓰는 공간").font(.title3).foregroundStyle(.secondary)
                }
                SegmentBar(segments: report.totals.map { BarSegment($0.id, Double($0.bytes), $0.tint) }, height: 22)
                AdaptiveGrid(minimumColumnWidth: 220, maximumColumns: 3, spacing: 12, fillsRows: false) {
                    ForEach(report.totals) { total in
                        let size = (total.partial ? "≥ " : "") + total.bytes.diskText
                        LegendRow(total.tint, title: total.name, value: size)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(total.name), \(total.vendor?.name ?? "여러 도구가 함께 씀")")
                            .accessibilityValue(size)
                    }
                }
                HStack(spacing: 14) {
                    Text("검사 \(report.scannedAt.formatted(.relative(presentation: .named)))")
                    Spacer(minLength: 8)
                    // The bars' colours are the vendors'; one key instead of a vendor name under every tool.
                    ForEach(Self.vendorKey(report.totals), id: \.name) { entry in
                        HStack(spacing: 4) {
                            Circle().fill(entry.tint).frame(width: 7, height: 7)
                            Text(entry.name)
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Text("AI 도구 폴더의 크기를 재고 있습니다.").font(.body).foregroundStyle(.secondary)
            }
        }
    }

    /// The card's ⓘ: what the scan reads, and what "≥" means.
    static let info = """
        AI 도구 폴더 안 파일의 이름, 크기, 날짜와 백그라운드 작업의 상태 값만 읽습니다. 대화 내용은 읽지 않습니다.

        끝난 백그라운드 작업의 임시 파일은 작업마다 한 줄씩 보여 주고 직접 골라야 지웁니다. 디스크 화면과 같은 목록입니다. \
        진행 중이거나 최근에 끝난 작업은 목록에 없습니다.

        ≥는 크기를 끝까지 재지 못해 실제로는 그보다 크다는 뜻입니다.
        """

    /// Each vendor's colour once, in the bars' order; shared stores have no vendor.
    static func vendorKey(_ totals: [AIStorageReport.Total]) -> [(name: String, tint: Color)] {
        var seen = Set<String>()
        return totals.compactMap { total in
            let name = total.vendor?.name ?? "여러 도구 공용"
            return seen.insert(name).inserted ? (name, total.tint) : nil
        }
    }
}
