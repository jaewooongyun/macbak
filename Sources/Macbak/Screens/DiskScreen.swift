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
        ) { selection in
            VStack(alignment: .leading, spacing: 20) {
                if let disk = system.disk {
                    capacityCard(disk, projected: min(selection.selectedBytes, disk.used))
                }
                if showsExplorer {
                    ExploreCard(phase: cleanup.explorer.phase)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                SpaceMapCard(map: cleanup.spaceMap, measuring: cleanup.measuringSpace, used: system.disk?.used, swap: system.memory?.swapUsed,
                             rows: candidates, selection: selection, cleanedAt: cleanup.lastCleanup) {
                    Task { await cleanup.measureSpace() }
                }
                trashRow
            }
            // Only the card's arrival and departure animate; its progress changes every few seconds and snaps, so the
            // cards around it are not re-laid out and redrawn for each item the model looks at.
            .animation(reduceMotion ? nil : Theme.stateChange, value: showsExplorer)
        }
        // The usual and the expanded scan together, when either result is old; the coordinator decides. The space map
        // after them, never beside them, when it is old.
        .task {
            await cleanup.scanEverything()
            if cleanup.isSpaceStale, !Task.isCancelled { await cleanup.measureSpace() }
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
            CardHeader(disk.name, symbol: "internaldrive", info: Self.volumeInfo(disk, environment: cleanup.environment, discovery: cleanup.discovery,
                                                                                  denials: cleanup.readFailures)) {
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
        }
    }

    /// The volume card's ⓘ: what its numbers mean, where the scan does not look and what the last walk passed by, and
    /// what it found this Mac is used for.
    /// The card says nothing below its bar; what the scan could not see goes here, behind the ⓘ.
    static func volumeInfo(_ disk: DiskUsage, environment: WorkEnvironment?, discovery: ProjectDiscovery.Result?, denials: [String] = []) -> String {
        let fixed = ProjectDiscovery.excluded.map(\.reason)
        // What the last walk passed by, read failures included: a folder it could not read may hold rows it never saw.
        let passed = (discovery?.skipped ?? []).filter { !fixed.contains($0) }
        return [
            "고른 항목은 폴더 크기를 더한 값입니다. 실제로 늘어나는 공간은 더 작을 수 있습니다.",
            disk.purgeable > 0 ? "사용 가능 공간 중 \(disk.purgeable.diskText)는 macOS가 필요할 때 비웁니다." : nil,
            "사이드바의 디스크 숫자는 처음에 체크해 두는 항목의 크기입니다.",
            "검사하지 않은 곳: " + fixed.joined(separator: ", "),
            passed.isEmpty ? nil : "지난 검사에서 건너뛴 곳: " + passed.joined(separator: ", "),
            discoveryText(scanningProjects: false, discovery: discovery),
            denialText(denials),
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

    /// Swap is disk space too, and only a restart gives it back; nil below 1 GB or when memory could not be read.
    nonisolated static func swapText(_ used: UInt64?) -> String? {
        guard let used, used >= 1_000_000_000 else { return nil }
        return "디스크의 스왑 \(Int64(used).diskText) · Mac을 다시 시작하면 비워집니다"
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
        Task {
            await cleanup.scanEverything(force: true)
            if cleanup.isSpaceStale { await cleanup.measureSpace() }
        }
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

/// Where the disk's space went, as a map: every measured folder a tile sized by what it holds, the swap file and what was
/// not measured beside them, so the whole map is the disk's "사용 중". A tile shows in blue how much of it the clean-up
/// list offers, in its top folder's colour made deeper, and, striped, how much of that is ticked. A click on a tile that
/// holds folders goes into it and its panel; any other tile is picked. The trail above leads back. The panel ticks rows in
/// the list below, through the board's own rules; deleting stays with "정리…".
struct SpaceMapCard: View {
    let map: SpaceMap?
    let measuring: Bool
    /// The disk card's "사용 중", for the same volume.
    let used: Int64?
    /// Swap on the disk, as the disk card shows it.
    let swap: UInt64?
    let rows: [CleanupCandidate]
    let selection: BoardSelection
    /// When a clean-up last deleted rows; after the map was measured, the map is older than the disk.
    let cleanedAt: Date?
    let measure: () -> Void
    /// The folders gone into, by id, from the top.
    @State private var path: [String] = []
    @State private var picked: String?
    /// Why the last rows asked for were not ticked, by id.
    @State private var refused: [String: String] = [:]
    /// The rows under each folder, worked out once per map and list, not on every redraw (memory readings redraw often).
    @State private var cache = MapRowsCache()

    static let threshold: Int64 = 1_000_000_000
    static let swapID = "space.swap"
    static let unmeasuredID = "space.unmeasured"

    static let info = "홈 폴더와 ~/Library 일부(개발 도구·캐시·로그·앱 지원 폴더), 응용 프로그램, macOS가 이 계정에 준 임시 공간의 파일 크기를 더해 지도를 만듭니다. "
        + "데스크톱·문서·다운로드·사진·음악·동영상·휴지통, 다른 앱의 컨테이너, 메일·메시지, 클라우드 폴더는 열지 않습니다. "
        + "'시스템·기타'는 디스크가 세는 사용 중에서 지도에 담긴 크기와 스왑을 뺀 나머지입니다. 시스템, 열지 않는 폴더, APFS가 블록을 나눠 쓰는 차이가 섞여 있어 무엇인지 나누지 않습니다. "
        + "칸의 색은 맨 위 폴더의 성격(작업 폴더·개발 도구·캐시·앱 지원·응용 프로그램·AI 도구)을 따르고, 진한 부분은 아래 정리 목록에서 고를 수 있는 크기, 빗금은 그중 고른 크기입니다. 지도는 아무것도 직접 지우지 않습니다."

    /// The line under the list: the volume's own count and the measured sum, side by side, never subtracted.
    nonisolated static func summary(_ map: SpaceMap, used: Int64?) -> String {
        let measured = (map.lowerBound ? "≥ " : "") + map.measured.diskText
        return (used.map { "디스크 사용 중 \($0.diskText) · " } ?? "") + "지도에 담긴 크기 \(measured)"
            + (map.lowerBound ? " · 시간이 다 돼 일부만 담았습니다" : "")
    }

    /// The folder shown, following `path` as far as the map still has it; nil at the top.
    private func focus(_ map: SpaceMap) -> [SpaceMap.Node] {
        var trail: [SpaceMap.Node] = []
        var level = map.roots
        for id in path {
            guard let node = level.first(where: { $0.id == id }) else { break }
            trail.append(node)
            level = node.children
        }
        return trail
    }

    var body: some View {
        Card {
            CardHeader("공간 지도", symbol: "square.grid.3x3.topleft.filled", info: Self.info) {
                if measuring {
                    ProgressView().controlSize(.small)
                    Text("지도 만드는 중").font(.callout).foregroundStyle(.secondary)
                } else {
                    if let map {
                        Text(map.measuredAt.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
                    }
                    Button(map == nil ? "지도 만들기" : "다시 만들기", action: measure).glassAction()
                }
            }
            if let map { content(map) }
        }
    }

    @ViewBuilder
    private func content(_ map: SpaceMap) -> some View {
        let trail = focus(map)
        let index = cache.prepared(rows: rows, map: map)
        let tiles = self.tiles(map, trail: trail, index: index)
        let shown = tiles.first { $0.id == picked }
        MapTrail(steps: [("all", "전체")] + trail.map { ($0.id, $0.name) }) { step in
            withAnimation(Theme.stateChange) {
                path = trail.prefix(step).map(\.id)
                picked = nil
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                treemap(tiles).frame(minWidth: 400)
                panel(shown, tiles: tiles, map: map, trail: trail, index: index).frame(width: 280)
            }
            VStack(alignment: .leading, spacing: 16) {
                treemap(tiles)
                panel(shown, tiles: tiles, map: map, trail: trail, index: index)
            }
        }
        MapLegend(items: [.init(style: AnyShapeStyle(Color.primary.opacity(0.55)), title: "진한 부분: 정리 후보"),
                          .init(style: AnyShapeStyle(Color.primary.opacity(0.55)), striped: true, title: "빗금: 고른 항목")])
        Text(Self.summary(map, used: used)
             + (Self.overflows(map, used: used, swap: swap) ? " · 지도에 담긴 크기가 사용 중보다 커 '시스템·기타' 칸은 없습니다(APFS 공유 블록·지도를 만든 뒤 변화)" : "")
             + (cleanedAt.map { $0 > map.measuredAt } == true ? " · 지도를 만든 뒤에 정리했으니 다시 만들면 바뀝니다" : ""))
            .font(.caption).foregroundStyle(.secondary)
            // A new map may no longer hold the folders gone into: back to the deepest one it still has.
            .onChange(of: map.measuredAt) {
                path = focus(map).map(\.id)
                picked = nil
            }
    }

    /// The measured part and swap add up to more than the disk counts as used.
    static func overflows(_ map: SpaceMap, used: Int64?, swap: UInt64?) -> Bool {
        used.map { map.measured + Int64(swap ?? 0) > $0 } ?? false
    }

    private func treemap(_ tiles: [MapTile]) -> some View {
        TreemapView(tiles: tiles, selected: picked, height: 320, select: activate, open: activate)
    }

    /// What a click on a tile does, on the map and in the lists beside it alike: into a folder that holds others,
    /// otherwise its panel.
    private func activate(_ tile: MapTile) {
        if tile.opens { go(into: tile.id) } else { withAnimation(Theme.stateChange) { picked = tile.id } }
    }

    /// Into a folder of the one shown, from the path the map still has.
    private func go(into id: String) {
        guard let map else { return }
        withAnimation(Theme.stateChange) {
            path = focus(map).map(\.id) + [id]
            picked = nil
        }
    }

    /// The tiles of the folder shown: its folders, and at the top the swap file and what was not measured. Only the
    /// home's volume at the top, the one the disk card counts.
    private func tiles(_ map: SpaceMap, trail: [SpaceMap.Node], index: MapRowsCache) -> [MapTile] {
        let nodes = trail.last?.children ?? map.roots.filter(\.onHomeVolume)
        // Inside a folder every tile keeps the colour of the top folder it sits in.
        var tiles = nodes.filter { $0.bytes > 0 }.map { node in tile(node, index: index, tint: Self.tint(for: trail.first ?? node)) }
        guard trail.isEmpty else { return tiles }
        if let swap, swap > 0 {
            tiles.append(MapTile(id: Self.swapID, name: "스왑", value: Double(swap), valueText: Int64(swap).diskText,
                                 ground: Color.primary.opacity(0.12),
                                 help: "스왑 \(Int64(swap).diskText) · 메모리가 모자랄 때 디스크로 내보낸 것, 다시 시작하면 비워집니다"))
        }
        if let used {
            let rest = used - map.measured - Int64(swap ?? 0)
            if rest > 0 {
                tiles.append(MapTile(id: Self.unmeasuredID, name: "시스템·기타", value: Double(rest), valueText: rest.diskText,
                                     ground: Color.primary.opacity(0.035),
                                     help: "시스템·기타 \(rest.diskText) · 시스템, 열지 않는 폴더, APFS가 블록을 나눠 쓰는 차이"))
            }
        }
        return tiles
    }

    /// A top folder's colour by what it holds, calm and from the system's palette: work folders blue, Xcode and developer
    /// tools indigo, caches teal, apps' support orange, apps green, AI tools pink, other tools' hidden folders mint, the
    /// temporary space brown.
    static func tint(for node: SpaceMap.Node) -> Color {
        if node.title == SpaceMap.applicationsTitle { return .green }
        if node.title == SpaceMap.tempTitle || node.title == SpaceMap.tempCacheTitle { return .brown }
        let name = node.url.lastPathComponent.lowercased()
        switch name {
        case "developer": return .indigo
        case "caches", ".cache", ".npm", ".gradle", ".yarn", ".pnpm-store", ".bun", ".cargo", ".m2", ".pub-cache": return .teal
        case "application support": return .orange
        case "logs": return .gray
        case ".claude", ".codex", ".cursor", ".gemini", ".ollama", ".lmstudio", ".copilot", ".continue", ".fz": return .pink
        default: return name.hasPrefix(".") ? .mint : .blue
        }
    }

    private func tile(_ node: SpaceMap.Node, index: MapRowsCache, tint: Color) -> MapTile {
        let rows = node.isPlace ? index.rows(under: node) : []
        let offered = rows.reduce(0) { $0 + $1.bytes }
        let chosen = rows.filter { selection.selected.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        let size = (node.lowerBound ? "≥ " : "") + node.bytes.diskText
        let share = { (part: Int64) in node.bytes > 0 ? min(Double(part) / Double(node.bytes), 1) : 0 }
        return MapTile(id: node.id, name: node.name, value: Double(node.bytes), valueText: size,
                       detail: offered > 0 ? "정리 후보 \(offered.diskText)" : nil,
                       ground: tint.opacity(node.isPlace ? 0.16 : 0.09), fillShare: share(offered), fill: tint.opacity(0.85),
                       stripeShare: share(chosen), opens: !node.children.isEmpty,
                       help: "\(node.name) \(size)" + (offered > 0 ? " · 정리 후보 \(offered.diskText)" : ""))
    }

    /// What the picked tile holds, or the folder shown when nothing is picked: its rows to tick, and what is kept.
    @ViewBuilder
    private func panel(_ tile: MapTile?, tiles: [MapTile], map: SpaceMap, trail: [SpaceMap.Node], index: MapRowsCache) -> some View {
        let level = trail.last?.children ?? map.roots
        let node = tile.flatMap { tile in level.first { $0.id == tile.id } } ?? (tile == nil ? trail.last : nil)
        VStack(alignment: .leading, spacing: 10) {
            if let tile, node == nil {
                Text(tile.name).font(.headline)
                Text(tile.valueText).font(Theme.numeral(24)).monospacedDigit()
                Text(tile.id == Self.swapID
                     ? "메모리가 모자랄 때 디스크로 내보낸 것입니다. Mac을 다시 시작하면 비워집니다."
                     : "시스템, Macbak이 열지 않는 폴더(문서·사진 등), APFS가 블록을 나눠 쓰는 차이가 섞여 있습니다. Macbak은 이 부분을 지우지 않습니다.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let node {
                nodePanel(node, index: index)
            } else {
                overview(tiles)
            }
            // Every tile of the level shown, whatever the panel holds: the way to tiles too small to click.
            TileList(tiles: tiles, pick: activate)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.rowShape.fill(.quaternary.opacity(0.5)))
    }

    /// Nothing picked: where the most may be cleaned among the tiles shown, each a way to pick it.
    @ViewBuilder
    private func overview(_ tiles: [MapTile]) -> some View {
        let most = tiles.filter { $0.fillShare > 0 }.sorted { $0.fillShare * $0.value > $1.fillShare * $1.value }.prefix(3)
        Text(most.isEmpty ? "이 단계에는 정리 후보가 없습니다" : "지울 것이 많은 곳").font(.headline)
        ForEach(Array(most)) { tile in
            Button {
                activate(tile)
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(tile.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(Int64(tile.fillShare * tile.value).diskText).monospacedDigit().foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.callout)
        }
    }

    @ViewBuilder
    private func nodePanel(_ node: SpaceMap.Node, index: MapRowsCache) -> some View {
        let rows = node.isPlace ? index.rows(under: node) : []
        let kept = node.isPlace ? index.kept(under: node) : []
        HStack(alignment: .firstTextBaseline) {
            Text(node.name).font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
        }
        Text((node.lowerBound ? "≥ " : "") + node.bytes.diskText).font(Theme.numeral(24)).monospacedDigit()
        if node.isPlace { DetailWithPath(detail: "", location: node.url) }
        if rows.isEmpty {
            Text(node.isPlace ? "아래 정리 목록에서 고를 수 있는 것이 없습니다."
                 : node.directFiles ? "이 폴더에 바로 들어 있는 파일입니다." : "작은 폴더와 파일을 모은 칸입니다.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("정리 후보 \(rows.count)개 · \(rows.reduce(0) { $0 + $1.bytes }.diskText)").font(.callout.weight(.medium))
                Spacer(minLength: 8)
                // Every row of the folder, a person's choices included: they are listed here, and "정리…" shows them all
                // once more, marked, before anything goes.
                let all = rows.allSatisfy { selection.selected.contains($0.id) }
                Button(all ? "모두 풀기" : "모두 고르기") {
                    refused = selection.choose(rows, !all)
                }
                .buttonStyle(.link)
                .disabled(!selection.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in rowLine(row) }
                }
            }
            .frame(maxHeight: 260)
        }
        if !kept.isEmpty {
            Text("지우면 안 되는 것 \(kept.count)개 · \(kept.reduce(0) { $0 + $1.bytes }.diskText)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func rowLine(_ row: CleanupCandidate) -> some View {
        let isOn = Binding(get: { selection.selected.contains(row.id) },
                           set: { on in refused = selection.choose([row], on) })
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Toggle(row.name, isOn: isOn).toggleStyle(.checkbox).lineLimit(1).truncationMode(.middle)
                    .disabled(!selection.enabled)
                Spacer(minLength: 6)
                Text(row.bytes.diskText).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(refused[row.id] ?? row.reasonText).font(.caption).foregroundStyle(refused[row.id] == nil ? .secondary : Color.orange)
                .lineLimit(2).padding(.leading, 22)
        }
    }
}

/// The rows under each folder of a map, worked out once per map and list: the map redraws whenever the memory reading
/// it shows swap from changes, every few seconds, and comparing every row with every other each time cost too much.
final class MapRowsCache {
    private var key: Int?
    private var index = CandidateIndex([])
    private var under: [String: [CleanupCandidate]] = [:]
    private var kept: [String: [CleanupCandidate]] = [:]

    /// Ready for this map and these rows; read again only when either changed.
    func prepared(rows: [CleanupCandidate], map: SpaceMap) -> MapRowsCache {
        var hasher = Hasher()
        hasher.combine(map.measuredAt)
        for row in rows {
            hasher.combine(row.id)
            hasher.combine(row.bytes)
            hasher.combine(row.isSelectable)
            // The files a row would delete, not only how many targets: a scan can swap them for others of the same size.
            hasher.combine(row.targets)
            hasher.combine(row.reasonText)
        }
        let key = hasher.finalize()
        if key != self.key {
            self.key = key
            index = CandidateIndex(rows)
            under = [:]
            kept = [:]
        }
        return self
    }

    func rows(under node: SpaceMap.Node) -> [CleanupCandidate] {
        if let known = under[node.id] { return known }
        let found = index.rows(under: node.url)
        under[node.id] = found
        return found
    }

    func kept(under node: SpaceMap.Node) -> [CleanupCandidate] {
        if let known = kept[node.id] { return known }
        let found = index.kept(under: node.url)
        kept[node.id] = found
        return found
    }
}

/// Every tile shown, as a list: the way to a tile too small to click, and for VoiceOver and the keyboard.
struct TileList: View {
    let tiles: [MapTile]
    let pick: (MapTile) -> Void
    @State private var open = false

    var body: some View {
        DisclosureGroup("모든 칸 \(tiles.count)개", isExpanded: $open) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(tiles) { tile in
                    Button { pick(tile) } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(tile.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(tile.valueText).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
        .font(.callout)
    }
}
