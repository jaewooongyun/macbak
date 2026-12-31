import AppKit
import SwiftUI

// The hint under the menu bar item while the pointer rests on it: a name under each icon, what its number counts, and one
// sentence about the icon the pointer is on. Pressing the item opens the panel, which has everything else.

/// The hint's text, measured and drawn with the same fonts.
private enum HintFont {
    static var name: NSFont { .systemFont(ofSize: detail.pointSize, weight: .semibold) }
    static func meaning(isWarning: Bool) -> NSFont {
        .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: isWarning ? .semibold : .regular)
    }
    static var detail: NSFont { .preferredFont(forTextStyle: .callout) }
}

/// One part of the menu bar item in words.
struct HintPart: Identifiable, Equatable {
    let id: MenuBarItem
    let name: String
    /// What the number counts, or in a warning what the changed icon says. The app's own symbol has none.
    var meaning: String?
    var isWarning = false
    let detail: String

    /// The parts the item draws, in its order.
    static func all(for content: MenuBarContent, memory: MemoryUsage?, disk: DiskUsage?, account: UsageAccount?,
                    now: Date = .now) -> [HintPart] {
        content.items(account: account).compactMap { item in
            switch item {
            case .cpu:
                HintPart(id: .cpu, name: "CPU", meaning: "사용", detail: "Mac 전체 사용률")
            case .memory:
                Self.memory(memory)
            case .disk:
                // The number is the room left, but the bar alone fills with what is used.
                content.graph && !content.value
                    ? HintPart(id: .disk, name: "디스크", meaning: "사용",
                               detail: disk.map { "\($0.total.diskText) 중 \($0.used.diskText) 사용" } ?? "읽는 중입니다")
                    : HintPart(id: .disk, name: "디스크", meaning: "남음",
                               detail: disk.map { "\($0.total.diskText) 중 \($0.available.diskText) 남음" } ?? "읽는 중입니다")
            case .ai:
                account.flatMap { account in account.main.map { ai(account, $0, showsNumber: content.value, now: now) } }
            case .app:
                HintPart(id: .app, name: "Macbak", detail: "누르면 Mac 상태가 열립니다")
            }
        }
    }

    private static func memory(_ usage: MemoryUsage?) -> HintPart {
        if let pressure = usage?.pressure, pressure != .normal {
            return HintPart(id: .memory, name: "메모리", meaning: pressure == .critical ? "부족함" : "빠듯함", isWarning: true,
                            detail: "큰 앱을 닫으면 나아집니다")
        }
        return HintPart(id: .memory, name: "메모리", meaning: "사용",
                        detail: usage.map { "\($0.physical.memoryText) 중 \($0.used.memoryText) 사용" } ?? "읽는 중입니다")
    }

    /// The number is the shortest window's, but the bubble's mark is about any of them, so a longer one near its limit is
    /// named here.
    private static func ai(_ account: UsageAccount, _ main: UsageWindow, showsNumber: Bool, now: Date) -> HintPart {
        // A seat's one limit is named "한도" already.
        let limit = main.minutes == nil ? main.name : main.name + " 한도"
        let share = "\(limit)의 \(main.used.percentText) 사용", usedUp = "\(limit)를 다 썼습니다"
        let marked = account.markedWindow
        let (meaning, detail) = if let marked, marked != main {
            (marked.name + (marked.isAtLimit ? " 한도 끝" : " 곧 한도"),
             "\(main.name) \(main.used.percentText), \(marked.name) \(marked.used.percentText) 사용")
        } else if marked == nil {
            (limit, share)
        } else if !main.isAtLimit {
            ("곧 한도", main.resetText(now: now) ?? share)
        } else if showsNumber, main.countdown(now: now) != nil {
            ("리셋까지", usedUp)
        } else {
            ("한도 끝", main.resetText(now: now) ?? usedUp)
        }
        return HintPart(id: .ai, name: account.name, meaning: meaning, isWarning: marked != nil,
                        detail: account.isStale ? "이전에 읽은 값입니다" : detail)
    }

    /// As wide as the wider of its two lines.
    var labelWidth: CGFloat {
        max(Self.width(name, HintFont.name), meaning.map { Self.width($0, HintFont.meaning(isWarning: isWarning)) } ?? 0)
    }

    var detailWidth: CGFloat { Self.width(detail, HintFont.detail) }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width.rounded(.up)
    }
}

/// Where the hint's names and card go, in points from the left end of the item's drawing.
struct HintLayout {
    /// The centre of each icon and number in the item.
    let icons: [CGFloat]
    /// The centre of each name.
    let names: [CGFloat]
    let card: ClosedRange<CGFloat>

    private static let edge: CGFloat = 11
    static let gap: CGFloat = 10

    /// - Parameters:
    ///   - segments: the width of each part of the item.
    ///   - labels: the width of each name.
    ///   - detail: the widest sentence, so the card keeps its width as the pointer moves along the item.
    ///   - limits: what the card must stay inside, normally the display.
    init(segments: [CGFloat], labels: [CGFloat], detail: CGFloat, within limits: ClosedRange<CGFloat>) {
        icons = Self.centres(of: segments)
        var names = Self.spread(icons, widths: labels)
        // At least as wide as the item with the room the menu bar leaves around it.
        let total = Self.total(of: segments)
        let last = names.count - 1
        var left = min(names[0] - labels[0] / 2 - Self.edge, -8)
        var right = max(names[last] + labels[last] / 2 + Self.edge, total + 8)
        let missing = max(detail + 2 * Self.edge - (right - left), 0)
        left -= missing / 2
        right += missing / 2
        // The names move with the card; their lines bend back to the icons.
        let shift = left < limits.lowerBound ? limits.lowerBound - left : min(limits.upperBound - right, 0)
        names = names.map { $0 + shift }
        self.names = names
        card = (left + shift)...(right + shift)
    }

    var width: CGFloat { card.upperBound - card.lowerBound }
    /// Whether a name sits off its icon, so its line needs room to bend.
    private var bends: Bool { zip(icons, names).contains { abs($0 - $1) > 0.6 } }
    var drop: CGFloat { bends ? 17 : 11 }

    /// The width of the item's drawing.
    static func total(of segments: [CGFloat]) -> CGFloat {
        segments.reduce(0, +) + CGFloat(segments.count - 1) * MenuBarGlyph.spacing
    }

    private static func centres(of segments: [CGFloat]) -> [CGFloat] {
        var x: CGFloat = 0
        return segments.map { width in
            defer { x += width + MenuBarGlyph.spacing }
            return x + width / 2
        }
    }

    /// The part under `x`; the room beside a part belongs to the nearer one.
    static func part(at x: CGFloat, of segments: [CGFloat]) -> Int {
        var end: CGFloat = 0
        for (index, width) in segments.enumerated() {
            end += width + MenuBarGlyph.spacing
            if x < end - MenuBarGlyph.spacing / 2 { return index }
        }
        return segments.count - 1
    }

    /// Centres as near to `wanted` as they can be with `gap` between the names: neighbours that would touch move apart by
    /// the same amount (least squares by pooling).
    static func spread(_ wanted: [CGFloat], widths: [CGFloat]) -> [CGFloat] {
        var offsets: [CGFloat] = [0]
        for index in wanted.indices.dropFirst() {
            offsets.append(offsets[index - 1] + (widths[index - 1] + widths[index]) / 2 + gap)
        }
        var groups: [(mean: CGFloat, count: Int)] = []
        for index in wanted.indices {
            groups.append((wanted[index] - offsets[index], 1))
            while groups.count > 1, groups[groups.count - 2].mean > groups[groups.count - 1].mean {
                let last = groups.removeLast(), before = groups.removeLast()
                let count = before.count + last.count
                groups.append(((before.mean * CGFloat(before.count) + last.mean * CGFloat(last.count)) / CGFloat(count), count))
            }
        }
        let means = groups.flatMap { Array(repeating: $0.mean, count: $0.count) }
        return zip(means, offsets).map(+)
    }
}

/// The lines from the menu bar and the card they hold.
struct MenuBarHintCard: View {
    let parts: [HintPart]
    let layout: HintLayout
    let over: Int
    /// Whether the menu bar draws in white, as over a dark desktop picture. The lines cross that picture just below it,
    /// so they take the same color, whatever the look of the card.
    let isBarDark: Bool

    @Environment(\.colorScheme) private var scheme

    init(parts: [HintPart], segments: [CGFloat], over: Int, within limits: ClosedRange<CGFloat>, isBarDark: Bool) {
        self.parts = parts
        self.isBarDark = isBarDark
        layout = HintLayout(segments: segments, labels: parts.map(\.labelWidth), detail: parts.map(\.detailWidth).max() ?? 0, within: limits)
        self.over = over
    }

    private static let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    /// Darker than `.secondary`, which is faint at this size.
    private static let quiet = Color.primary.opacity(0.68)
    /// Orange that reads as small text on the card in both looks; the system orange is too light on a light one.
    private static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.72, blue: 0.3, alpha: 1) : NSColor(srgbRed: 0.6, green: 0.29, blue: 0, alpha: 1)
    })

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                ForEach(Array(parts.enumerated()), id: \.element.id) { index, _ in
                    Lead(from: layout.icons[index], to: layout.names[index])
                        .stroke((isBarDark ? Color.white : .black).opacity(index == over ? 0.95 : 0.4), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                }
            }
            .frame(height: layout.drop)
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        label(part, isOver: index == over)
                            .frame(width: part.labelWidth)
                            .offset(x: layout.names[index] - layout.card.lowerBound - part.labelWidth / 2)
                    }
                }
                .frame(width: layout.width, alignment: .topLeading)
                .padding(.vertical, 6)
                // `Divider` is all but gone on the card in the dark look.
                Color.primary.opacity(0.12).frame(height: 1).padding(.horizontal, 10)
                Text(parts[over].detail)
                    .font(Font(HintFont.detail as CTFont))
                    .fixedSize()
                    .padding(.vertical, 6)
            }
            .frame(width: layout.width)
            // Opaque like the app's cards, so what lies under it does not show through the words.
            .background(Color(nsColor: scheme == .light ? .textBackgroundColor : .windowBackgroundColor), in: Self.shape)
            .overlay(Self.shape.strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .offset(x: layout.card.lowerBound)
        }
    }

    private func label(_ part: HintPart, isOver: Bool) -> some View {
        VStack(spacing: 0) {
            Text(part.name).font(Font(HintFont.name as CTFont)).foregroundStyle(isOver ? Color.primary : Self.quiet)
                .frame(height: 16)
            if let meaning = part.meaning {
                Text(meaning).font(Font(HintFont.meaning(isWarning: part.isWarning) as CTFont))
                    .foregroundStyle(part.isWarning ? Self.warning : Self.quiet)
                    .frame(height: 15)
            }
        }
        .fixedSize()
    }

    /// From an icon down to its name: straight, or bent once each way when the name had to move aside.
    private struct Lead: Shape {
        let from: CGFloat, to: CGFloat

        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: from, y: 0))
                path.addCurve(to: CGPoint(x: to, y: rect.maxY), control1: CGPoint(x: from, y: rect.maxY * 0.6),
                              control2: CGPoint(x: to, y: rect.maxY * 0.4))
            }
        }
    }
}

/// Shows the hint when the pointer rests on the menu bar item, on whichever display it is.
///
/// `MenuBarExtra` has no hover API, and on macOS 27 the item's own windows get no pointer events: the system draws the
/// whole menu bar in a window of its own. So this listens to pointer moves anywhere, which needs no permission for a
/// mouse, and compares them with the item's place. Where the item is still a window of this app, those moves do not come;
/// a tracking area on it covers that.
@MainActor
@Observable
final class MenuBarHint {
    static let shared = MenuBarHint()

    /// Room for the widest card and its shadow; the window is clear and lets every click through.
    fileprivate static let canvas = CGSize(width: 680, height: 130)
    fileprivate static let fade = 0.12
    private static let delay = Duration.milliseconds(200)

    /// What the item shows, and with it the hint.
    struct Source {
        let system: SystemMonitor
        let settings: MenuBarSettings
        let usage: AIUsage

        @MainActor var parts: [HintPart] {
            HintPart.all(for: settings.content, memory: system.memory, disk: system.disk,
                         account: usage.menuBarAccount(settings.content.aiAccount))
        }
    }

    /// The item under the pointer as it was measured, so the card and the pointer go by the same widths.
    fileprivate struct Target: Equatable {
        /// The item and its display, in screen coordinates.
        let frame: CGRect
        let screen: CGRect
        let isBarDark: Bool
        let parts: [HintPart]
        let widths: [CGFloat]

        /// Where the item's drawing begins.
        var left: CGFloat { frame.midX - HintLayout.total(of: widths) / 2 }
    }

    fileprivate private(set) var target: Target?
    /// The part under the pointer, counted from the left.
    fileprivate private(set) var over = 0
    fileprivate private(set) var isShown = false

    @ObservationIgnored private var source: Source?
    @ObservationIgnored private var monitors: [Any?] = []
    @ObservationIgnored private let tracker = Tracker()
    @ObservationIgnored private var panel: NSPanel?
    /// From the pointer's arrival until it leaves.
    @ObservationIgnored private var visit: Task<Void, Never>?
    /// The panel was open while the pointer was on the item: the hint stays away until the pointer leaves, however the
    /// panel closes.
    @ObservationIgnored private var isMuted = false

    func start(_ source: Source) {
        track()
        guard monitors.isEmpty else { return }
        self.source = source
        // Moves over this app's own windows come only to the local one.
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in MenuBarHint.shared.update() },
                    NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { MenuBarHint.shared.update(); return $0 }]
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuBarHint.shared.track() }
        }
    }

    /// Before macOS 27 the item's windows are on screen and take the pointer themselves.
    func track() {
        Task {
            // They are made after the label appears, and again when a display is added or the item is put back.
            try? await Task.sleep(for: .seconds(1))
            for view in Self.windows.compactMap(\.contentView) where !view.trackingAreas.contains(where: { $0.owner === tracker }) {
                view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: tracker))
            }
        }
    }

    /// AppKit keeps one window per display for the item, which tells where it is even when the system draws it.
    /// Copies not in use wait just below the main display's left corner, which can be the Apple menu of a display there.
    private static var windows: [NSWindow] {
        NSApp.windows.filter { $0.className == "NSStatusBarWindow" && $0.frame.origin != CGPoint(x: 0, y: -$0.frame.height) }
    }

    /// Half a point lower than AppKit tells it: at the top of a display it tells the edge itself, which belongs to a
    /// display above.
    private static var pointer: CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x, y: point.y - 0.5)
    }

    /// Shows, moves or hides the hint for where the pointer is now: on every move, when the panel opens, and from `stay`.
    /// - Parameter measures: measures the item again even when its window has not changed.
    func update(measures: Bool = false) {
        let point = Self.pointer
        // The window stays in place when the item is taken out of the menu bar.
        guard let window = Self.windows.first(where: { $0.frame.contains(point) }), let screen = window.screen?.frame,
              let source, source.settings.isShown else {
            isMuted = false
            visit?.cancel()
            visit = nil
            return hide()
        }
        let arrives = visit == nil
        if arrives { visit = Task { await stay() } }
        if MenuBarPanel.isOpen { isMuted = true }
        guard !isMuted else { return hide() }
        let parts = source.parts
        if arrives || measures || target?.frame != window.frame || target?.parts.map(\.id) != parts.map(\.id) {
            let widths = MenuBarGlyph.widths(of: parts.map(\.id), in: source.settings.content, system: source.system, usage: source.usage)
            let found = Target(frame: window.frame, screen: screen,
                               isBarDark: window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                               parts: parts, widths: widths)
            if target != found {
                target = found
                placePanel()
            }
        }
        if let target {
            let over = HintLayout.part(at: point.x - target.left, of: target.widths)
            if self.over != over { self.over = over }
        }
    }

    /// Looks again while the pointer is on the item. No move tells when the item changes or goes under a resting pointer,
    /// when the menu bar slides in or away over a full-screen app, or when the pointer goes to a window of this app that
    /// does not ask for moves.
    private func stay() async {
        while true {
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            let isBarShown = Self.isMenuBarShown(at: Self.pointer)
            update(measures: isBarShown)
            guard !Task.isCancelled else { return }
            if isMuted { continue }
            if !isBarShown { hide() } else if !isShown { show() }
        }
    }

    private static func isMenuBarShown(at point: CGPoint) -> Bool {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] else { return false }
        return menuBar(in: windows, covers: CGPoint(x: point.x, y: top - point.y))
    }

    /// The item's window stays in place while a full-screen app or the system setting hides the menu bar, so this looks for
    /// the bar itself. It reads only where windows are, which needs no permission.
    /// - Parameter point: counted from the main display's top left corner, as the window list does.
    static func menuBar(in windows: [[CFString: Any]], covers point: CGPoint) -> Bool {
        windows.contains { window in
            guard window[kCGWindowLayer] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let bounds = window[kCGWindowBounds] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: bounds)?.contains(point) == true
        }
    }

    private func show() {
        guard let source else { return }
        let panel = panel ?? Self.makePanel(MenuBarHintView(hint: self, source: source))
        self.panel = panel
        placePanel()
        panel.orderFrontRegardless()
        isShown = true
    }

    private func placePanel() {
        guard let frame = target?.frame else { return }
        panel?.setFrameOrigin(CGPoint(x: frame.midX - Self.canvas.width / 2, y: frame.minY - Self.canvas.height))
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        Task {
            // After the fade, unless the pointer came back. The window goes, so nothing redraws while no hint shows.
            try? await Task.sleep(for: .seconds(Self.fade + 0.04))
            guard !isShown else { return }
            panel?.orderOut(nil)
            panel = nil
        }
    }

    private static func makePanel(_ content: MenuBarHintView) -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: canvas), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Another app is active whenever the hint shows.
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: content)
        return panel
    }

    private final class Tracker: NSResponder {
        override func mouseEntered(with event: NSEvent) { MenuBarHint.shared.update() }
        override func mouseMoved(with event: NSEvent) { MenuBarHint.shared.update() }
        override func mouseExited(with event: NSEvent) { MenuBarHint.shared.update() }
    }
}

/// The hint's window: the card under the item, with the values the item shows now.
private struct MenuBarHintView: View {
    let hint: MenuBarHint
    let source: MenuBarHint.Source

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Turns on once drawn, so a new window fades in too.
    @State private var hasAppeared = false

    var body: some View {
        let isShown = hint.isShown && hasAppeared
        let animation: Animation? = reduceMotion ? nil : .easeOut(duration: MenuBarHint.fade)
        ZStack(alignment: .topLeading) {
            if let target = hint.target {
                let now = source.parts
                let edges = target.screen.insetBy(dx: 8, dy: 0).offsetBy(dx: -target.left, dy: 0)
                MenuBarHintCard(parts: target.parts.map { part in now.first { $0.id == part.id } ?? part }, segments: target.widths,
                                over: hint.over, within: edges.minX...edges.maxX, isBarDark: target.isBarDark)
                    .offset(x: MenuBarHint.canvas.width / 2 - (target.frame.midX - target.left), y: isShown || reduceMotion ? 0 : -4)
            }
        }
        .opacity(isShown ? 1 : 0)
        .animation(animation, value: isShown)
        .animation(animation, value: hint.over)
        .frame(width: MenuBarHint.canvas.width, height: MenuBarHint.canvas.height, alignment: .topLeading)
        // The item speaks its own values to VoiceOver.
        .accessibilityHidden(true)
        .onAppear { hasAppeared = true }
    }
}
