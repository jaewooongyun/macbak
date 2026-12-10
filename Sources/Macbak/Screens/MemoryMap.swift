import SwiftUI

/// The programs holding memory, as a map: each app with its helpers, each booted simulator, each virtual machine or
/// emulator, sized by what it holds. A browser opens into its page processes, each of which may be ended, and its open
/// tabs, which may be closed; quitting apps stays with the cards below.
enum MemoryMap {
    enum Kind: Equatable {
        case app, simulator, machine
    }

    /// One program on the map.
    struct Program: Equatable {
        let id: String
        let name: String
        let bytes: UInt64
        let kind: Kind
        /// What it is made of, for the panel.
        let note: String
        /// A browser's process and bundle id, and its page processes largest first; empty for anything else.
        var pid: pid_t?
        var bundleID: String?
        var pages: [PageProcesses.Page] = []
    }

    /// The programs, largest first: apps (with their helpers once the memory screen has measured them), booted
    /// simulators, and virtual machines and emulators whose size could be read. Apps in `browsers` carry their page
    /// processes from `processes`.
    /// - Note: Each process once: a virtual machine an app's helpers already hold stays in that app's tile, and the
    ///   Simulator app counts only itself when booted simulators have tiles of their own (their processes may be its
    ///   helpers).
    static func programs(apps: [AppMemory], simulators: [BootedSimulator], machines: [DevMachine], processes: ProcessSnapshot? = nil,
                         browsers: Set<String> = []) -> [Program] {
        let held = Set(apps.flatMap(\.members))
        let fromApps = apps.map { app in
            let simulatorApp = app.bundleID == "com.apple.iphonesimulator" && !simulators.isEmpty
            let bytes = simulatorApp ? app.footprint : app.total
            let isBrowser = app.bundleID.map(browsers.contains) ?? false
            return Program(id: "app.\(app.id)", name: app.name, bytes: bytes, kind: .app,
                           note: app.helpers > 0 && !simulatorApp ? "앱 \(app.footprint.memoryText) + 보조 프로세스 \(app.helpers.memoryText)" : "앱",
                           pid: app.id, bundleID: app.bundleID,
                           pages: isBrowser ? PageProcesses.pages(helpers: app.helperPIDs, in: processes) : [])
        }
        let fromSimulators = simulators.map { simulator in
            Program(id: "simulator.\(simulator.udid)", name: simulator.name, bytes: simulator.memory, kind: .simulator,
                    note: "켜진 시뮬레이터 · 그 안의 프로세스 전부")
        }
        let fromMachines = machines.filter { !held.contains($0.pid) }.compactMap { machine in
            machine.footprint.map { Program(id: "machine.\(machine.pid)", name: machine.owner ?? machine.title, bytes: $0, kind: .machine, note: machine.title) }
        }
        return (fromApps + fromSimulators + fromMachines).filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    }

    /// Calm colours from the system's palette, one per program, the same for a program every time.
    static let palette: [Color] = [.blue, .teal, .orange, .pink, .indigo, .green, .mint, .cyan, .brown]

    static func tint(_ program: Program) -> Color {
        let seed = program.name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fff_ffff }
        return palette[seed % palette.count]
    }

    /// The tiles kept for the largest programs, the rest folded into one. A browser with page processes opens.
    static func tiles(_ programs: [Program], keep: Int = 30) -> [MapTile] {
        let kept = programs.prefix(keep)
        var tiles = kept.map { program in
            MapTile(id: program.id, name: program.name, value: Double(program.bytes), valueText: program.bytes.memoryText,
                    detail: program.kind == .app ? (program.pages.isEmpty ? nil : "페이지 \(program.pages.count)개") : program.note,
                    ground: tint(program).opacity(0.22), opens: !program.pages.isEmpty,
                    help: "\(program.name) \(program.bytes.memoryText) · \(program.note)")
        }
        let rest = programs.dropFirst(keep)
        if !rest.isEmpty {
            let bytes = rest.reduce(0) { $0 + $1.bytes }
            tiles.append(MapTile(id: "memory.rest", name: "그 밖 \(rest.count)개", value: Double(bytes), valueText: bytes.memoryText,
                                 ground: Color.primary.opacity(0.07), help: "작은 프로그램 \(rest.count)개 · \(bytes.memoryText)"))
        }
        return tiles
    }

    static let restID = "page.rest"

    /// A page's number: by when it started, oldest first, so it stays the same while sizes change.
    static func numbers(_ pages: [PageProcesses.Page]) -> [pid_t: Int] {
        Dictionary(uniqueKeysWithValues: pages.sorted { ($0.start, $0.pid) < ($1.start, $1.pid) }.enumerated().map { ($1.pid, $0 + 1) })
    }

    /// When a page started: the time today, the date before.
    static func since(_ start: Date, now: Date = .now) -> String {
        Calendar.current.isDate(start, inSameDayAs: now) ? start.formatted(date: .omitted, time: .shortened) + "부터"
            : start.formatted(.dateTime.month().day()) + "부터"
    }

    /// A page's tile: its pid and start, so a later process given the same pid is another tile.
    static func tileID(_ page: PageProcesses.Page) -> String {
        "page.\(page.pid).\(Int64(page.start.timeIntervalSince1970 * 1_000_000))"
    }

    /// Inside a browser: each page process, and the app with its other helpers as one tile.
    static func pageTiles(_ program: Program, numbers: [pid_t: Int]) -> [MapTile] {
        let tint = tint(program)
        var tiles = program.pages.map { page in
            let number = numbers[page.pid] ?? 0
            return MapTile(id: tileID(page), name: "페이지 \(number)", value: Double(page.bytes), valueText: page.bytes.memoryText,
                           detail: since(page.start), ground: tint.opacity(0.22),
                           help: "페이지 \(number) · \(page.bytes.memoryText) · \(since(page.start))")
        }
        let pages = program.pages.reduce(0) { $0 + $1.bytes }
        if program.bytes > pages {
            let rest = program.bytes - pages
            tiles.append(MapTile(id: restID, name: "앱과 그 밖 보조", value: Double(rest), valueText: rest.memoryText,
                                 ground: Color.primary.opacity(0.07), help: "\(program.name) 본체와 페이지가 아닌 보조 프로세스 · \(rest.memoryText)"))
        }
        return tiles
    }
}

struct MemoryMapCard: View {
    let apps: [AppMemory]
    let simulators: [BootedSimulator]
    let machines: [DevMachine]
    var processes: ProcessSnapshot?
    @State private var picked: String?
    /// The browser gone into, by program id.
    @State private var inside: String?
    @State private var browsers: Set<String>
    /// Pages ended here, by pid and start, hidden until the next reading no longer lists them.
    @State private var ended: Set<String> = []
    @State private var ending: PageProcesses.Page?
    @State private var busy = false
    @State private var message: String?
    @State private var tabs: TabList = .idle
    @State private var chosenTabs: Set<String> = []
    /// The tabs and browser a close was asked for, fixed when the button was pressed.
    @State private var closing: Closing?

    struct Closing: Equatable {
        let program: String
        let bundleID: String
        let dialect: BrowserTabs.Dialect
        let tabs: [BrowserTabs.Tab]
    }

    enum TabList: Equatable {
        case idle, loading
        case loaded([BrowserTabs.Tab])
        case failed(String)
    }

    static let info = """
        실행 중인 프로그램이 쓰는 메모리를 크기대로 그립니다. 앱은 보조 프로세스를 더한 크기이고(메모리 화면이 잴 때만), 시뮬레이터는 그 안의 프로세스 전부입니다.
        프로그램마다 압축된 몫까지 세기 때문에, 칸을 모두 더하면 위의 앱 메모리와 다를 수 있습니다.
        브라우저 칸을 누르면 페이지 프로세스가 크기대로 나옵니다. 페이지 하나를 끊으면 브라우저는 그대로이고, 그 페이지가 그리던 탭은 다시 열 때 새로 불러옵니다. 어느 탭인지는 macOS가 알려 주지 않아 시작한 시각으로 구별합니다.
        '열린 탭 보기'는 누를 때만 브라우저에 탭 목록을 묻고, 탭 제목과 주소는 화면에만 보여 주고 어디에도 남기지 않습니다.
        """

    /// - Parameters:
    ///   - opened: a browser to show opened, by program id, and `browsers` the bundle ids taken for browsers until the
    ///     system's are read: for snapshots, which render before any task runs.
    init(apps: [AppMemory], simulators: [BootedSimulator], machines: [DevMachine], processes: ProcessSnapshot? = nil,
         opened: String? = nil, browsers: Set<String> = []) {
        self.apps = apps
        self.simulators = simulators
        self.machines = machines
        self.processes = processes
        _inside = State(initialValue: opened)
        _browsers = State(initialValue: browsers)
    }

    private static func key(_ page: PageProcesses.Page) -> String { "\(page.pid)@\(page.start.timeIntervalSince1970)" }

    var body: some View {
        let all = MemoryMap.programs(apps: apps, simulators: simulators, machines: machines, processes: processes, browsers: browsers)
        let programs = all.map { program in
            var program = program
            program.pages.removeAll { ended.contains(Self.key($0)) }
            return program
        }
        let shown = inside.flatMap { id in programs.first { $0.id == id && !$0.pages.isEmpty } }
        let numbers = shown.map { MemoryMap.numbers($0.pages) } ?? [:]
        let tiles = shown.map { MemoryMap.pageTiles($0, numbers: numbers) } ?? MemoryMap.tiles(programs)
        Card {
            CardHeader("메모리 지도", symbol: "square.grid.3x3.topleft.filled", info: Self.info) { EmptyView() }
            if let shown {
                MapTrail(steps: [("all", "전체"), (shown.id, shown.name)]) { _ in leave() }
            }
            if !tiles.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        map(tiles).frame(minWidth: 400)
                        panel(tiles, programs: programs, shown: shown, numbers: numbers).frame(width: 280)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        map(tiles)
                        panel(tiles, programs: programs, shown: shown, numbers: numbers)
                    }
                }
            }
        }
        .task { browsers = PageProcesses.browsers }
        .confirmationDialog(ending.map { "페이지 \(numbers[$0.pid] ?? 0)(\($0.bytes.memoryText))를 끊을까요?" } ?? "",
                            isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { page in
            Button("끊기", role: .destructive) { if let shown { end(page, app: shown) } }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("\(shown?.name ?? "브라우저")은(는) 그대로 켜져 있습니다. 이 프로세스가 그리던 탭은 다시 열 때 새로 불러오고, 그 탭에 입력하던 내용은 사라집니다.")
        }
        .confirmationDialog("고른 탭 \(closing?.tabs.count ?? 0)개를 닫을까요?",
                            isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), presenting: closing) { request in
            Button("닫기", role: .destructive) { closeTabs(request) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("목록을 읽은 뒤 주소가 바뀐 탭은 닫지 않습니다. 닫은 탭에 입력하던 내용은 사라집니다.")
        }
    }

    private func map(_ tiles: [MapTile]) -> some View {
        TreemapView(tiles: tiles, selected: picked, height: 300, select: pick, open: pick)
    }

    /// A browser opens into its pages; any other tile is picked.
    private func pick(_ tile: MapTile) {
        withAnimation(Theme.stateChange) {
            if tile.opens {
                inside = tile.id
                picked = nil
                message = nil
                tabs = .idle
                chosenTabs = []
            } else {
                picked = tile.id
            }
        }
    }

    private func leave() {
        withAnimation(Theme.stateChange) {
            inside = nil
            picked = nil
            message = nil
            tabs = .idle
            chosenTabs = []
        }
    }

    @ViewBuilder
    private func panel(_ tiles: [MapTile], programs: [MemoryMap.Program], shown: MemoryMap.Program?, numbers: [pid_t: Int]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let shown {
                browserPanel(shown, numbers: numbers)
            } else if let tile = tiles.first(where: { $0.id == picked }) {
                Text(tile.name).font(.headline).lineLimit(2)
                Text(tile.valueText).font(Theme.numeral(24)).monospacedDigit()
                Text(programs.first { $0.id == picked }?.note ?? "작은 프로그램을 모은 칸입니다.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("가장 많이 쓰는 프로그램").font(.headline)
                ForEach(Array(programs.prefix(3)), id: \.id) { program in
                    Button {
                        if let tile = tiles.first(where: { $0.id == program.id }) { pick(tile) }
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(program.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(program.bytes.memoryText).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                }
            }
            TileList(tiles: tiles, pick: pick)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.rowShape.fill(.quaternary.opacity(0.5)))
    }

    @ViewBuilder
    private func browserPanel(_ program: MemoryMap.Program, numbers: [pid_t: Int]) -> some View {
        if let page = program.pages.first(where: { MemoryMap.tileID($0) == picked }) {
            Text("페이지 \(numbers[page.pid] ?? 0)").font(.headline)
            Text(page.bytes.memoryText).font(Theme.numeral(24)).monospacedDigit()
            Text(MemoryMap.since(page.start)).font(.callout).foregroundStyle(.secondary)
            Button("이 페이지 끊기") { ending = page }
                .disabled(busy)
        } else {
            Text(program.name).font(.headline).lineLimit(1)
            Text(program.bytes.memoryText).font(Theme.numeral(24)).monospacedDigit()
            Text("페이지 \(program.pages.count)개 · \(program.pages.reduce(0) { $0 + $1.bytes }.memoryText)").font(.callout).foregroundStyle(.secondary)
        }
        if let message {
            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let dialect = BrowserTabs.dialect(bundleID: program.bundleID, pages: program.pages) {
            Divider()
            tabsSection(program, dialect: dialect)
        }
    }

    @ViewBuilder
    private func tabsSection(_ program: MemoryMap.Program, dialect: BrowserTabs.Dialect) -> some View {
        switch tabs {
        case .idle:
            Button("열린 탭 보기") { loadTabs(of: program, dialect: dialect) }
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("탭을 읽는 중").font(.callout).foregroundStyle(.secondary)
            }
        case .failed(let text):
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("다시 읽기") { loadTabs(of: program, dialect: dialect) }
        case .loaded(let list):
            HStack(alignment: .firstTextBaseline) {
                Text("열린 탭 \(list.count)개").font(.callout.weight(.medium))
                Spacer(minLength: 8)
                Button("다시 읽기") { loadTabs(of: program, dialect: dialect) }.buttonStyle(.link)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(list) { tab in
                        let isOn = Binding(get: { chosenTabs.contains(tab.id) },
                                           set: { on in if on { chosenTabs.insert(tab.id) } else { chosenTabs.remove(tab.id) } })
                        VStack(alignment: .leading, spacing: 1) {
                            Toggle(tab.title.isEmpty ? tab.url : tab.title, isOn: isOn)
                                .toggleStyle(.checkbox).lineLimit(1).truncationMode(.tail)
                            Text(URL(string: tab.url)?.host() ?? tab.url).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).padding(.leading, 22)
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
            Button("고른 탭 \(chosenTabs.count)개 닫기") {
                guard let bundleID = program.bundleID else { return }
                closing = Closing(program: program.id, bundleID: bundleID, dialect: dialect, tabs: list.filter { chosenTabs.contains($0.id) })
            }
            .disabled(chosenTabs.isEmpty || busy)
        }
    }

    private func end(_ page: PageProcesses.Page, app program: MemoryMap.Program) {
        guard let app = program.pid else { return }
        busy = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { await PageProcesses.end(page, app: app) }.value
            if outcome == .ended { ended.insert(Self.key(page)) }
            if outcome == .ended || outcome == .refused("이미 끝났습니다") { picked = nil }
            message = outcome.text
            busy = false
        }
    }

    private func loadTabs(of program: MemoryMap.Program, dialect: BrowserTabs.Dialect) {
        guard let bundleID = program.bundleID else { return }
        tabs = .loading
        Task {
            let result = await Task.detached(priority: .userInitiated) { BrowserTabs.list(bundleID: bundleID, dialect: dialect) }.value
            // Gone elsewhere meanwhile: the list is for the browser still shown.
            guard inside == program.id else { return }
            switch result {
            case .success(let list):
                tabs = .loaded(list)
                // A new list may hold other tabs at the same places: nothing stays ticked from the last one.
                chosenTabs = []
            case .failure(let failure):
                tabs = .failed(failure.text)
            }
        }
    }

    /// Closes the tabs fixed when the button was pressed. The list is not read again: that waits for the person.
    private func closeTabs(_ request: Closing) {
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                BrowserTabs.close(request.tabs, bundleID: request.bundleID, dialect: request.dialect)
            }.value
            busy = false
            chosenTabs = []
            switch result {
            case .success(let closed): message = closed.text
            case .failure(let failure): message = failure.text
            }
            if inside == request.program { tabs = .idle }
        }
    }
}

extension MemoryMap {
    /// Programs for snapshots: a browser with page processes, an IDE, a simulator and a few everyday apps. Nothing here
    /// was read from this Mac; the pids are out of any real range.
    static func sample(now: Date = .now) -> (apps: [AppMemory], simulators: [BootedSimulator], processes: ProcessSnapshot) {
        let gb = { (value: Double) in UInt64(value * 1_000_000_000) }
        var entries: [pid_t: ProcessSnapshot.Entry] = [:]
        var browser = AppMemory(id: 9_000_001, name: "Safari", icon: nil, footprint: gb(0.4))
        browser.bundleID = "com.apple.Safari"
        let pages: [Double] = [2.9, 2.0, 1.6, 1.2, 0.95, 0.8, 0.6, 0.45, 0.4, 0.3, 0.25, 0.2]
        for (index, size) in pages.enumerated() {
            let pid = pid_t(9_100_000 + index)
            entries[pid] = ProcessSnapshot.Entry(pid: pid, ppid: 1, pgid: pid, uid: getuid(),
                                                 path: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent",
                                                 start: now.addingTimeInterval(-Double(7_200 - index * 540)), footprint: gb(size), cpu: 0)
            browser.helperPIDs.insert(pid)
        }
        browser.helpers = pages.reduce(0) { $0 + gb($1) } + gb(0.3)
        func app(_ pid: pid_t, _ name: String, _ size: Double) -> AppMemory { AppMemory(id: pid, name: name, icon: nil, footprint: gb(size)) }
        let apps = [browser, app(9_000_002, "Xcode", 6.4), app(9_000_003, "Slack", 2.3), app(9_000_004, "Notion", 1.5),
                    app(9_000_005, "Terminal", 0.9), app(9_000_006, "Music", 0.6), app(9_000_007, "Preview", 0.45), app(9_000_008, "Finder", 0.35)]
        let simulator = BootedSimulator(udid: "00000000-SAMPLE", name: "iPhone 17 Pro", setPath: "/nonexistent/sample/Devices", memory: gb(3.1),
                                        lastActivity: now, busy: nil)
        return (apps, [simulator], ProcessSnapshot(entries: entries, taken: now))
    }
}
