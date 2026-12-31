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
    static let graphSamples = 30
    /// Between the item's parts.
    nonisolated static let spacing: CGFloat = 8

    /// - Parameter part: draws this part alone.
    static func image(for content: MenuBarContent, only part: MenuBarItem? = nil, system: SystemMonitor, usage: AIUsage) -> NSImage {
        let account = content.ai ? usage.menuBarAccount(content.aiAccount) : nil
        let renderer = ImageRenderer(content: GlyphView(items: part.map { [$0] } ?? content.items(account: account),
                                                        content: content, cpu: system.vitals?.cpu,
                                                        memory: system.memory, disk: system.disk, history: system.history,
                                                        usage: account))
        // The item shows on every display's menu bar, so render for the sharpest one.
        renderer.scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// How wide each part is, measured by drawing it alone, so the hint's lines meet the icons in every combination.
    static func widths(of parts: [MenuBarItem], in content: MenuBarContent, system: SystemMonitor, usage: AIUsage) -> [CGFloat] {
        parts.map { image(for: content, only: $0, system: system, usage: usage).size.width }
    }

    static func accessibilityText(for content: MenuBarContent, system: SystemMonitor, usage: AIUsage) -> String {
        let memory = system.memory, disk = system.disk
        var parts: [String] = []
        if content.cpu, let cpu = system.vitals?.cpu {
            parts.append("CPU \((cpu * 100).percentText)")
        }
        if content.memory, let memory {
            let percent = memory.usedFraction.formatted(.percent.precision(.fractionLength(0)))
            parts.append("메모리 \(percent) 사용" + (memory.pressure.map { ", \($0.title)" } ?? ""))
        }
        if content.disk, let disk {
            parts.append("디스크 \(disk.available.diskText) 사용 가능")
        }
        if content.ai, let account = usage.menuBarAccount(content.aiAccount), let main = account.main {
            // Then the windows the bubble's mark is about, since the number does not name them.
            for window in [main] + account.windows.dropFirst().filter(\.isNearLimit) {
                var text = "\(account.name) \(window.name) \(window.used.percentText) 사용"
                if window.isNearLimit {
                    text += (window.isAtLimit ? ", 한도 도달" : ", 한도 가까움") + (window.resetText().map { ", \($0)" } ?? "")
                }
                parts.append(account.isStale ? text + ", 오래된 값" : text)
            }
        }
        return parts.isEmpty ? "Macbak" : "Macbak, " + parts.joined(separator: " · ")
    }

    private struct GlyphView: View {
        let items: [MenuBarItem]
        let content: MenuBarContent
        /// The whole Mac's CPU, 0...1; nil before two readings.
        let cpu: Double?
        let memory: MemoryUsage?
        let disk: DiskUsage?
        let history: [MemorySample]
        let usage: UsageAccount?

        /// The system menu bar font (13pt on macOS 27), so the item matches neighbouring text items.
        private let font = Font(NSFont.menuBarFont(ofSize: 0) as CTFont).monospacedDigit()

        var body: some View {
            HStack(spacing: MenuBarGlyph.spacing) {
                ForEach(items, id: \.self) { item in
                    switch item {
                    case .cpu: cpuSegment
                    case .memory: memorySegment
                    case .disk: diskSegment
                    case .ai: if let usage, let main = usage.main { usageSegment(usage, main) }
                    case .app: Image(systemName: "waveform.path.ecg")
                    }
                }
            }
            .font(font)
            .foregroundStyle(Color.black)
            .frame(height: 16)
            .fixedSize()
        }

        private var cpuSegment: some View {
            // The ring is the item's icon, so it shows whatever the value and graph settings are.
            HStack(spacing: 3) {
                LoadRing(load: cpu)
                if content.value {
                    // Left-aligned: the ring stays next to the number; the room for a third digit trails.
                    reserved("00%", cpu.map { ($0 * 100).percentText } ?? "–", alignment: .leading)
                }
            }
        }

        private var memorySegment: some View {
            HStack(spacing: 3) {
                // Pressure changes the symbol itself, since a template image cannot carry color.
                Image(systemName: memory?.pressure.map { $0 == .normal ? "memorychip" : $0.symbol } ?? "memorychip")
                if content.graph {
                    Sparkline(values: sparklineValues)
                        .frame(width: 28, height: 13)
                }
                if content.value {
                    reserved("00%", memory?.usedFraction.formatted(.percent.precision(.fractionLength(0))) ?? "–")
                }
            }
        }

        private var diskSegment: some View {
            HStack(spacing: 3) {
                Image(systemName: "internaldrive")
                if content.graph {
                    CapacityBar(fraction: disk?.usedFraction ?? 0)
                        .frame(width: 22, height: 10)
                }
                if content.value {
                    reserved("000GB", disk.map { compactBytes($0.available) } ?? "–")
                }
            }
        }

        /// The account's shortest window (5시간), which a longer one near its limit never replaces: the bubble warns of it.
        private func usageSegment(_ account: UsageAccount, _ main: UsageWindow) -> some View {
            HStack(spacing: 3) {
                Image(systemName: account.menuBarSymbol)
                if content.value {
                    reserved("00%", main.menuBarText())
                }
            }
            .opacity(account.isStale ? 0.45 : 1)
        }

        private var sparklineValues: [Double] {
            guard let physical = memory?.physical, physical > 0 else { return [] }
            return history.suffix(MenuBarGlyph.graphSamples).map { min(Double($0.used) / Double(physical), 1) }
        }

        /// Reserves the usual width (digits are monospaced) so the item does not shift as the number changes.
        /// Rarer wider values such as "100%" still fit, at the cost of one shift.
        private func reserved(_ usual: String, _ text: String, alignment: Alignment = .trailing) -> some View {
            ZStack(alignment: alignment) {
                Text(usual).hidden()
                Text(text)
            }
        }

        /// "479GB" or "1.2TB": no space, so the menu bar item stays narrow.
        private func compactBytes(_ bytes: Int64) -> String {
            let gb = Double(bytes) / 1_000_000_000
            return gb >= 1000
                ? (gb / 1000).formatted(.number.precision(.fractionLength(1))) + "TB"
                : gb.formatted(.number.precision(.fractionLength(0))) + "GB"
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
