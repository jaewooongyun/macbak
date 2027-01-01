import AppKit
import Observation
import SwiftUI

/// What the menu bar item shows. Every combination is valid:
/// no metric selected shows the app symbol, and neither value nor graph shows each metric's symbol alone.
struct MenuBarContent: Equatable {
    /// The whole Mac's CPU as a ring, with the percent beside it when values are on. Off by default.
    var cpu = false
    var memory = true
    var disk = false
    /// The AI usage of one account turned on in Settings. Off by default: reading it starts each tool's program, which
    /// asks its company's server.
    var ai = false
    /// That account, as its tool's id; nil is the first one on.
    var aiAccount: String?
    var value = true
    var graph = false

    /// The parts to draw, from the left; the app's own symbol alone when there are none.
    func items(account: UsageAccount?) -> [MenuBarItem] {
        var items: [MenuBarItem] = []
        if cpu { items.append(.cpu) }
        if memory { items.append(.memory) }
        if disk { items.append(.disk) }
        if ai, account?.main != nil { items.append(.ai) }
        return items.isEmpty ? [.app] : items
    }
}

/// One part of the menu bar item.
enum MenuBarItem { case cpu, memory, disk, ai, app }

@MainActor
@Observable
final class MenuBarSettings {
    /// Bound to `MenuBarExtra(isInserted:)`, so ⌘-dragging the item out of the menu bar also turns this off.
    var isShown: Bool {
        didSet {
            save()
            onShownChange()
        }
    }
    var content: MenuBarContent { didSet { save() } }
    /// The Dock icon follows whether the item is shown.
    @ObservationIgnored var onShownChange: () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults?

    /// - Parameter defaults: `nil` keeps everything in memory (used by `--snapshot`).
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        func flag(_ key: String, _ fallback: Bool) -> Bool { defaults?.object(forKey: key) as? Bool ?? fallback }
        let base = MenuBarContent()
        isShown = flag(Keys.shown, true)
        content = MenuBarContent(
            cpu: flag(Keys.cpu, base.cpu),
            memory: flag(Keys.memory, base.memory),
            disk: flag(Keys.disk, base.disk),
            ai: flag(Keys.ai, base.ai),
            aiAccount: defaults?.string(forKey: Keys.aiAccount),
            value: flag(Keys.value, base.value),
            graph: flag(Keys.graph, base.graph)
        )
    }

    private func save() {
        guard let defaults else { return }
        defaults.set(isShown, forKey: Keys.shown)
        defaults.set(content.cpu, forKey: Keys.cpu)
        defaults.set(content.memory, forKey: Keys.memory)
        defaults.set(content.disk, forKey: Keys.disk)
        defaults.set(content.ai, forKey: Keys.ai)
        defaults.set(content.aiAccount, forKey: Keys.aiAccount)
        defaults.set(content.value, forKey: Keys.value)
        defaults.set(content.graph, forKey: Keys.graph)
    }

    private enum Keys {
        static let shown = "menuBar.shown"
        /// Named for the pulse this item showed before 0.9.0, so a Mac that had it on keeps the item.
        static let cpu = "menuBar.pulse"
        static let memory = "menuBar.memory"
        static let disk = "menuBar.disk"
        static let ai = "menuBar.ai"
        static let aiAccount = "menuBar.aiAccount"
        static let value = "menuBar.value"
        static let graph = "menuBar.graph"
    }
}

/// The menu bar item drawn as one template image.
/// - Important: `MenuBarExtra` labels only render text and images, so graphs must arrive as a bitmap.
///   Drawing in black and marking the image as a template lets the menu bar tint it for light, dark and highlighted states.
@MainActor
enum MenuBarGlyph {
    nonisolated static let graphSamples = 30
    /// Between the item's parts.
    nonisolated static let spacing: CGFloat = 8

    /// What the picture is drawn from, at the precision it shows: two equal ones look the same.
    struct Drawing: Equatable {
        struct Part: Equatable {
            let item: MenuBarItem
            var symbol = ""
            /// The number beside the symbol; nil with values off.
            var text: String?
            /// How full the CPU ring or the disk bar is, 0...1; nil for a ring before any reading, and for no bar.
            var share: Double?
            /// The memory graph's, 0...1.
            var levels: [Double] = []
            var isStale = false
        }

        let parts: [Part]
        let showsGraph: Bool
        /// The item shows on every display's menu bar, so it is drawn for the sharpest one.
        let scale: CGFloat

        /// - Parameter part: this part alone.
        @MainActor
        init(_ content: MenuBarContent, only part: MenuBarItem? = nil, system: SystemMonitor, usage: AIUsage) {
            let account = content.ai ? usage.menuBarAccount(content.aiAccount) : nil
            /// A value waiting for its first reading shows a dash.
            func number(_ text: String?) -> String? { content.value ? text ?? "–" : nil }
            /// To a percent, so a change too small to see draws nothing.
            func whole(_ share: Double) -> Double { (min(share, 1) * 100).rounded() / 100 }

            parts = (part.map { [$0] } ?? content.items(account: account)).compactMap { item in
                switch item {
                case .cpu:
                    let load = system.vitals?.cpu
                    return Part(item: item, text: number(load.map { ($0 * 100).percentText }), share: load.map(whole))
                case .memory:
                    let memory = system.memory
                    let physical = Double(memory?.physical ?? 0)
                    // Pressure changes the symbol itself, since a template image cannot carry color.
                    return Part(item: item, symbol: memory?.pressure.map { $0 == .normal ? "memorychip" : $0.symbol } ?? "memorychip",
                                text: number(system.memoryShare?.formatted(.percent.precision(.fractionLength(0)))),
                                levels: content.graph && physical > 0 ? system.history.suffix(graphSamples).map { whole(Double($0.used) / physical) } : [])
                case .disk:
                    let disk = system.disk
                    return Part(item: item, symbol: "internaldrive", text: number(disk.map { Self.compactBytes($0.available) }),
                                share: content.graph ? whole(disk?.usedFraction ?? 0) : nil)
                case .ai:
                    // The account's shortest window (5시간), which a longer one near its limit never replaces: the bubble
                    // warns of it.
                    guard let account, let main = account.main else { return nil }
                    return Part(item: item, symbol: account.menuBarSymbol, text: number(main.menuBarText()), isStale: account.isStale)
                case .app:
                    return Part(item: item, symbol: "waveform.path.ecg")
                }
            }
            showsGraph = content.graph
            scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        }

        /// "479GB" or "1.2TB": no space, so the menu bar item stays narrow.
        private static func compactBytes(_ bytes: Int64) -> String {
            let gb = Double(bytes) / 1_000_000_000
            return gb >= 1000
                ? (gb / 1000).formatted(.number.precision(.fractionLength(1))) + "TB"
                : gb.formatted(.number.precision(.fractionLength(0))) + "GB"
        }
    }

    /// - Parameter part: draws this part alone.
    static func image(for content: MenuBarContent, only part: MenuBarItem? = nil, system: SystemMonitor, usage: AIUsage) -> NSImage {
        image(of: Drawing(content, only: part, system: system, usage: usage))
    }

    static func image(of drawing: Drawing) -> NSImage {
        let renderer = ImageRenderer(content: GlyphView(drawing: drawing))
        let scale = drawing.scale
        renderer.scale = scale
        // Into a plain bitmap: `nsImage` draws through graphics buffers, which took 114 MB more memory each time (measured
        // 2026-12-31).
        var drawn: NSImage?
        renderer.render(rasterizationScale: scale) { size, draw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            context.scaleBy(x: scale, y: scale)
            draw(context)
            drawn = context.makeImage().map { NSImage(cgImage: $0, size: size) }
        }
        let image = drawn ?? NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// How wide each part is, measured by drawing it alone, so the hint's lines meet the icons in every combination.
    static func widths(of parts: [MenuBarItem], in content: MenuBarContent, system: SystemMonitor, usage: AIUsage) -> [CGFloat] {
        parts.map { image(for: content, only: $0, system: system, usage: usage).size.width }
    }

    /// What VoiceOver reads: the values, in the hint's words.
    static func accessibilityText(for content: MenuBarContent, system: SystemMonitor, usage: AIUsage) -> String {
        let memory = system.memory, disk = system.disk
        var parts: [String] = []
        if content.cpu, let cpu = system.vitals?.cpu {
            parts.append("CPU \((cpu * 100).percentText)")
        }
        if content.memory, let memory, let share = system.memoryShare {
            let percent = share.formatted(.percent.precision(.fractionLength(0)))
            parts.append("메모리 \(percent) 사용" + (memory.pressure?.iconMeaning.map { ", \($0)" } ?? ""))
        }
        if content.disk, let disk {
            // The bar alone fills with what is used.
            parts.append(content.graph && !content.value ? "디스크 \(disk.used.diskText) 사용" : "디스크 \(disk.available.diskText) 남음")
        }
        if content.ai, let account = usage.menuBarAccount(content.aiAccount), let main = account.main {
            // Then the windows the bubble's mark is about, since the number does not name them.
            for window in [main] + account.windows.dropFirst().filter(\.isNearLimit) {
                var text = "\(account.name) \(window.name) \(window.used.percentText) 사용"
                if window.isNearLimit {
                    text += (window.isAtLimit ? ", 한도 끝" : ", 곧 한도") + (window.resetText().map { ", \($0)" } ?? "")
                }
                parts.append(account.isStale ? text + ", 이전에 읽은 값" : text)
            }
        }
        return parts.isEmpty ? "Macbak" : "Macbak, " + parts.joined(separator: " · ")
    }

    private struct GlyphView: View {
        let drawing: Drawing

        /// The system menu bar font (13pt on macOS 27), so the item matches neighbouring text items.
        private let font = Font(NSFont.menuBarFont(ofSize: 0) as CTFont).monospacedDigit()

        var body: some View {
            HStack(spacing: MenuBarGlyph.spacing) {
                ForEach(drawing.parts, id: \.item) { part in
                    switch part.item {
                    case .cpu: cpuSegment(part)
                    case .memory: memorySegment(part)
                    case .disk: diskSegment(part)
                    case .ai: usageSegment(part)
                    case .app: Image(systemName: part.symbol)
                    }
                }
            }
            .font(font)
            .foregroundStyle(Color.black)
            .frame(height: 16)
            .fixedSize()
        }

        private func cpuSegment(_ part: Drawing.Part) -> some View {
            // The ring is the item's icon, so it shows whatever the value and graph settings are.
            HStack(spacing: 3) {
                LoadRing(load: part.share)
                // Left-aligned: the ring stays next to the number; the room for a third digit trails.
                if let text = part.text { reserved("00%", text, alignment: .leading) }
            }
        }

        private func memorySegment(_ part: Drawing.Part) -> some View {
            HStack(spacing: 3) {
                Image(systemName: part.symbol)
                if drawing.showsGraph {
                    Sparkline(values: part.levels)
                        .frame(width: 28, height: 13)
                }
                if let text = part.text { reserved("00%", text) }
            }
        }

        private func diskSegment(_ part: Drawing.Part) -> some View {
            HStack(spacing: 3) {
                Image(systemName: part.symbol)
                if let share = part.share {
                    CapacityBar(fraction: share)
                        .frame(width: 22, height: 10)
                }
                if let text = part.text { reserved("000GB", text) }
            }
        }

        private func usageSegment(_ part: Drawing.Part) -> some View {
            HStack(spacing: 3) {
                Image(systemName: part.symbol)
                if let text = part.text { reserved("00%", text) }
            }
            .opacity(part.isStale ? 0.45 : 1)
        }

        /// Reserves the usual width (digits are monospaced) so the item does not shift as the number changes.
        /// Rarer wider values such as "100%" still fit, at the cost of one shift.
        private func reserved(_ usual: String, _ text: String, alignment: Alignment = .trailing) -> some View {
            ZStack(alignment: alignment) {
                Text(usual).hidden()
                Text(text)
            }
        }
    }

    /// Used memory over the last minute on a fixed 0–100% scale, drawn as a level inside a frame:
    /// a steady value still reads as "this full", and changes show as the surface moving. New samples enter from the right.
    private struct Sparkline: View {
        let values: [Double]

        var body: some View {
            ZStack {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).stroke(Color.black, lineWidth: 1)
                GeometryReader { geo in
                    let points = Self.points(values, in: geo.size)
                    if let first = points.first, let last = points.last {
                        Path { path in
                            path.move(to: CGPoint(x: first.x, y: geo.size.height))
                            points.forEach { path.addLine(to: $0) }
                            path.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                            path.closeSubpath()
                        }
                        .fill(Color.black.opacity(0.3))
                        Path { path in path.addLines(points) }
                            .stroke(Color.black, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    }
                }
                .padding(1.5)
                .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
            }
        }

        static func points(_ values: [Double], in size: CGSize) -> [CGPoint] {
            let slots = max(MenuBarGlyph.graphSamples - 1, 1)
            let step = size.width / CGFloat(slots)
            let start = CGFloat(slots - (values.count - 1)) * step
            return values.enumerated().map { index, value in
                CGPoint(x: start + CGFloat(index) * step, y: size.height - CGFloat(value) * (size.height - 1))
            }
        }
    }

    /// The CPU share as a ring that fills clockwise from the top, over a faint track; the track alone before any sample.
    /// Both strokes are inset by half the line, so the ring stays inside the 16pt item.
    private struct LoadRing: View {
        let load: Double?
        private let line: CGFloat = 2.6

        var body: some View {
            ZStack {
                Circle().inset(by: line / 2).stroke(Color.black.opacity(0.3), lineWidth: line)
                if let load {
                    Circle().inset(by: line / 2).trim(from: 0, to: min(max(load, 0), 1))
                        .stroke(Color.black, style: StrokeStyle(lineWidth: line, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 14, height: 14)
        }
    }

    private struct CapacityBar: View {
        let fraction: Double

        var body: some View {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).stroke(Color.black, lineWidth: 1)
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .frame(width: max((geo.size.width - 3) * min(fraction, 1), 0))
                        .padding(1.5)
                }
            }
        }
    }
}
