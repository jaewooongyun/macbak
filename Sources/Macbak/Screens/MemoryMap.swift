import SwiftUI

/// The programs holding memory, as a map: each app with its helpers, each booted simulator, each virtual machine or
/// emulator, sized by what it holds. Shown only; quitting stays with the cards below.
enum MemoryMap {
    enum Kind: Equatable {
        case app, simulator, machine

        var tint: Color {
            switch self {
            case .app: .blue
            case .simulator: .teal
            case .machine: .orange
            }
        }
    }

    /// One program on the map.
    struct Program: Equatable {
        let id: String
        let name: String
        let bytes: UInt64
        let kind: Kind
        /// What it is made of, for the panel.
        let note: String
    }

    /// The programs, largest first: apps (with their helpers once the memory screen has measured them), booted
    /// simulators, and virtual machines and emulators whose size could be read.
    /// - Note: Each process once: a virtual machine an app's helpers already hold stays in that app's tile, and the
    ///   Simulator app counts only itself when booted simulators have tiles of their own (their processes may be its
    ///   helpers).
    static func programs(apps: [AppMemory], simulators: [BootedSimulator], machines: [DevMachine]) -> [Program] {
        let held = Set(apps.flatMap(\.members))
        let fromApps = apps.map { app in
            let simulatorApp = app.bundleID == "com.apple.iphonesimulator" && !simulators.isEmpty
            let bytes = simulatorApp ? app.footprint : app.total
            return Program(id: "app.\(app.id)", name: app.name, bytes: bytes, kind: .app,
                           note: app.helpers > 0 && !simulatorApp ? "앱 \(app.footprint.memoryText) + 보조 프로세스 \(app.helpers.memoryText)" : "앱")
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

    /// The tiles kept for the largest programs, the rest folded into one.
    static func tiles(_ programs: [Program], keep: Int = 30) -> [MapTile] {
        let kept = programs.prefix(keep)
        var tiles = kept.map { program in
            MapTile(id: program.id, name: program.name, value: Double(program.bytes), valueText: program.bytes.memoryText,
                    detail: program.kind == .app ? nil : program.note, ground: tint(program).opacity(0.22),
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
}

struct MemoryMapCard: View {
    let apps: [AppMemory]
    let simulators: [BootedSimulator]
    let machines: [DevMachine]
    @State private var picked: String?

    static let info = """
        실행 중인 프로그램이 쓰는 메모리를 크기대로 그립니다. 앱은 보조 프로세스를 더한 크기이고(메모리 화면이 잴 때만), 시뮬레이터는 그 안의 프로세스 전부입니다.
        프로그램마다 압축된 몫까지 세기 때문에, 칸을 모두 더하면 위의 앱 메모리와 다를 수 있습니다.
        지도는 보기만 합니다. 앱을 끄려면 아래 '쓰지 않는 앱'이나 시뮬레이터 카드에서 고르세요.
        """

    var body: some View {
        let programs = MemoryMap.programs(apps: apps, simulators: simulators, machines: machines)
        let tiles = MemoryMap.tiles(programs)
        Card {
            CardHeader("메모리 지도", symbol: "square.grid.3x3.topleft.filled", info: Self.info) { EmptyView() }
            if !tiles.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        map(tiles).frame(minWidth: 400)
                        panel(tiles, programs: programs).frame(width: 280)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        map(tiles)
                        panel(tiles, programs: programs)
                    }
                }
            }
        }
    }

    private func map(_ tiles: [MapTile]) -> some View {
        TreemapView(tiles: tiles, selected: picked, height: 300) { tile in
            withAnimation(Theme.stateChange) { picked = tile.id }
        } open: { _ in }
    }

    private func panel(_ tiles: [MapTile], programs: [MemoryMap.Program]) -> some View {
        let tile = tiles.first { $0.id == picked }
        let program = programs.first { $0.id == picked }
        return VStack(alignment: .leading, spacing: 8) {
            if let tile {
                Text(tile.name).font(.headline).lineLimit(2)
                Text(tile.valueText).font(Theme.numeral(24)).monospacedDigit()
                Text(program?.note ?? "작은 프로그램을 모은 칸입니다.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("가장 많이 쓰는 프로그램").font(.headline)
                ForEach(Array(programs.prefix(3)), id: \.id) { program in
                    Button {
                        withAnimation(Theme.stateChange) { picked = program.id }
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
            TileList(tiles: tiles) { tile in withAnimation(Theme.stateChange) { picked = tile.id } }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.rowShape.fill(.quaternary.opacity(0.5)))
    }
}
