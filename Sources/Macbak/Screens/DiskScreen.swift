import SwiftUI

/// Everything on this Mac that may be cleaned: Xcode caches, app caches and logs, device files and simulators, and AI
/// tool caches. Only rows that passed every check start ticked.
struct DiskScreen: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(CleanupCoordinator.self) private var cleanup
    @Environment(AIStorage.self) private var storage
    @Environment(AIMonitor.self) private var ai
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmingTrash = false
    @State private var emptyingTrash = false
    /// What the last emptying reported.
    @State private var trashResult: String?

    private var candidates: [CleanupCandidate] { CleanupCandidate.merged(cleanup, storage) }

    var body: some View {
        CleanupBoard(
            candidates: candidates,
            title: "정리 후보",
            origin: .disk,
            scanning: !cleanup.scanning.isEmpty || storage.scanning,
            refresh: rescan(for:),
            onFinished: refresh
        ) { selectedBytes in
            VStack(alignment: .leading, spacing: 20) {
                if let disk = system.disk {
                    capacityCard(disk, projected: min(selectedBytes, disk.used))
                }
                if showsExplorer {
                    ExploreCard(phase: cleanup.explorer.phase)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                trashRow
            }
            // Only the card's arrival and departure animate; its progress changes every few seconds and snaps, so the
            // cards around it are not re-laid out and redrawn for each item the model looks at.
            .animation(reduceMotion ? nil : Theme.stateChange, value: showsExplorer)
        }
        // The usual and the expanded scan together, when either result is old; the coordinator decides.
        .task {
            await cleanup.scanEverything()
        }
        .task {
            if storage.isStale {
                await ai.wake()
                await storage.scan(using: ai)
            }
        }
    }

    /// The explorer's card while it looks or cannot run; what it found shows in the list.
    private var showsExplorer: Bool {
        switch cleanup.explorer.phase {
        case .exploring, .unavailable: true
        case .idle, .finished: false
        }
    }

    /// The Trash, emptied by Finder on request. Its size stays unknown beforehand: macOS keeps the Trash private.
    private var trashRow: some View {
        Card {
            HStack(spacing: 10) {
                Label("휴지통", systemImage: "trash").font(.headline)
                if let trashResult {
                    Text(trashResult).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                if emptyingTrash { ProgressView().controlSize(.small) }
                Button("비우기…") { confirmingTrash = true }
                    .glassAction()
                    .disabled(emptyingTrash)
            }
        }
        .confirmationDialog("휴지통을 비울까요?", isPresented: $confirmingTrash) {
            Button("비우기", role: .destructive, action: emptyTrash)
            Button("취소", role: .cancel) {}
        } message: {
            Text("휴지통의 파일이 모두 지워지고 되돌릴 수 없습니다. 처음 한 번은 macOS가 Macbak의 Finder 제어를 허락할지 묻습니다.")
        }
    }

    private func emptyTrash() {
        emptyingTrash = true
        trashResult = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { TrashEmptier.live().run() }.value
            trashResult = result.message
            emptyingTrash = false
            system.refreshAll()
        }
    }

    private func capacityCard(_ disk: DiskUsage, projected: Int64) -> some View {
        Card {
            CardHeader(disk.name, symbol: "internaldrive", info: Self.volumeInfo(disk, environment: cleanup.environment, discovery: cleanup.discovery)) {
                scanStatus
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(disk.available.diskText).font(Theme.numeral(40)).monospacedDigit()
                Text(Self.headline(disk)).font(.title3).foregroundStyle(.secondary)
            }
            SegmentBar(segments: [
                BarSegment("used", Double(disk.used - projected), .blue),
                BarSegment("projected", Double(projected), .blue.opacity(0.45), striped: true),
                BarSegment("free", Double(disk.available), .fillQuaternary),
            ], height: 22)
            AdaptiveGrid(minimumColumnWidth: 220, maximumColumns: 3, spacing: 12, fillsRows: false) {
                LegendRow(.blue, title: "사용 중", value: disk.used.diskText)
                LegendRow(.blue.opacity(0.45), striped: true, title: "고른 항목", value: projected.diskText)
                LegendRow(.quaternary, title: "사용 가능", value: disk.available.diskText)
            }
            if let text = Self.discoveryText(scanningProjects: cleanup.scanning.contains(.projects), discovery: cleanup.discovery) {
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if let text = Self.denialText(cleanup.readFailures) {
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    /// The volume card's ⓘ: what its numbers mean, where the scan does not look and what the last walk passed by, and
    /// what it found this Mac is used for.
    static func volumeInfo(_ disk: DiskUsage, environment: WorkEnvironment?, discovery: ProjectDiscovery.Result?) -> String {
        let fixed = ProjectDiscovery.excluded.map(\.reason)
        // What the last walk passed by, read failures included: a folder it could not read may hold rows it never saw.
        let passed = (discovery?.skipped ?? []).filter { !fixed.contains($0) }
        return [
            "고른 항목은 폴더 크기를 더한 값입니다. 실제로 늘어나는 공간은 더 작을 수 있습니다.",
            disk.purgeable > 0 ? "사용 가능 공간 중 \(disk.purgeable.diskText)는 macOS가 필요할 때 비웁니다." : nil,
            "사이드바의 디스크 숫자는 처음에 체크해 두는 항목의 크기입니다.",
            "검사하지 않은 곳: " + fixed.joined(separator: ", "),
            passed.isEmpty ? nil : "지난 검사에서 건너뛴 곳: " + passed.joined(separator: ", "),
            environmentText(environment),
        ].compactMap(\.self).joined(separator: "\n\n")
    }

    /// The words beside the big number, which is the space left: said with the space used on the same line, so the
    /// number is not read as what the disk holds (a person read "449 GB" as taken, 2026-12-09). "남음" as on the glance.
    static func headline(_ disk: DiskUsage) -> String {
        "남음 · 사용 중 \(disk.used.diskText) · 전체 \(disk.total.diskText)"
    }

    /// Where macOS refused the scan a listing, so what is there is unknown rather than absent; nil when it refused none.
    static func denialText(_ failures: [String]) -> String? {
        guard !failures.isEmpty else { return nil }
        return "권한이 없어 읽지 못한 곳 \(failures.count)곳 · macOS 개인정보 보호 때문이면 전체 디스크 접근 권한을 줄 때 봅니다"
    }

    /// What the scan found this Mac is used for, in one line; nil before a scan or when nothing was found.
    static func environmentText(_ environment: WorkEnvironment?) -> String? {
        guard let environment, !environment.kinds.isEmpty else { return nil }
        return "이 Mac에서 찾은 작업: " + environment.summary
    }

    @ViewBuilder
    private var scanStatus: some View {
        if !cleanup.scanning.isEmpty || storage.scanning {
            ProgressView().controlSize(.small)
            Text("검사하는 중… \(cleanup.scanning.filter { $0.applies(to: cleanup.environment) }.count + (storage.scanning ? 1 : 0))곳 남음")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            if let scannedAt = cleanup.scannedAt {
                Text("검사 \(scannedAt.formatted(.relative(presentation: .named)))").font(.callout).foregroundStyle(.secondary)
            }
            Button("다시 검사", action: rescan)
                .glassAction()
        }
    }

    /// Where the expanded scan of the home stands: walking, or cut short by its time budget; nil otherwise. Where it does
    /// not look is in the volume card's ⓘ.
    static func discoveryText(scanningProjects: Bool, discovery: ProjectDiscovery.Result?) -> String? {
        if scanningProjects { return "홈 폴더의 프로젝트를 찾는 중입니다(3~4분). 찾는 대로 목록에 더합니다." }
        return discovery?.partial == true ? "프로젝트 검사는 시간이 다 돼 일부만 봤습니다." : nil
    }

    /// Both scans again, the expanded one too, whatever their age.
    private func rescan() {
        system.refreshAll()
        Task { await cleanup.scanEverything(force: true) }
        Task {
            await ai.wake()
            await storage.scan(using: ai)
        }
    }

    /// After a clean-up: the usual scan and the AI storage again. Deleted rows are already gone from every list, so the
    /// minutes-long walk runs again only once its result is old, or on "다시 검사".
    /// Scans again for a clean-up's second try, in the loop's order, only what the rows to try came from and only when
    /// that result is old (the expanded walk takes minutes): the disk scans, the on-device model when a row is one it
    /// judges, then AI storage.
    private func rescan(for ids: [String]) async {
        let held = Set(ids)
        // A finished job's files are listed by both scans under one id; the lists show the later read (`merged`).
        let fromDisk = (cleanup.projectsScannedAt ?? .distantPast) >= (storage.report?.scannedAt ?? .distantPast)
        func holds(_ areas: [CleanupCoordinator.Area]) -> Bool {
            areas.contains { cleanup.rows(in: $0).contains { held.contains($0.id) && (fromDisk || !$0.isJobScratch) } }
        }
        if holds(CleanupCoordinator.Area.expanded), cleanup.isProjectsStale {
            await cleanup.scanEverything()
        } else if holds(CleanupCoordinator.Area.regular), cleanup.isStale {
            await cleanup.scan()
        }
        // A row the model offers or vetoes is protected again by the new scan until the model answers once more.
        if cleanup.all.contains(where: { held.contains($0.id) && $0.exploreInput != nil }) { await cleanup.explored() }
        if storage.report?.candidates.contains(where: { held.contains($0.id) && (!fromDisk || !$0.isJobScratch) }) == true, storage.isStale {
            await ai.wake()
            await storage.scan(using: ai)
        }
    }

    private func refresh() {
        system.refreshAll()
        Task { await cleanup.scan() }
        Task {
            await ai.wake()
            await storage.scan(using: ai)
        }
    }
}
