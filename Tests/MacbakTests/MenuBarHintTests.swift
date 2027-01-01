import AppKit
import Testing
@testable import Macbak

private let gib: UInt64 = 1 << 30
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func memory(_ pressure: MemoryPressure?) -> MemoryUsage {
    MemoryUsage(physical: 48 * gib, app: 20 * gib, wired: 4 * gib, compressed: 5 * gib, cached: 0, free: 0, swapUsed: 0, swapTotal: 0, pressure: pressure)
}

@MainActor private func ai(_ windows: [UsageWindow], thenFails: Bool = false, value: Bool = true) -> HintPart {
    let usage = AIUsage.fixture(claude: [.windows(windows)] + (thenFails ? [.unreadable] : []), codex: [])
    return HintPart.all(for: MenuBarContent(memory: false, ai: true, value: value), memory: nil, disk: nil, account: usage.menuBarAccount(nil), now: now)[0]
}

private func short(_ used: Double, resetsIn: Double? = nil) -> UsageWindow {
    UsageWindow(minutes: 300, used: used, resetsAt: resetsIn.map { now + $0 })
}
private func week(_ used: Double) -> UsageWindow { UsageWindow(minutes: 10_080, used: used, resetsAt: nil) }

@Test func hintNamesThePartsInTheItemsOrder() {
    let disk = DiskUsage(name: "Mac", total: 995_000_000_000, available: 528_000_000_000, availableNow: 500_000_000_000)
    let parts = HintPart.all(for: MenuBarContent(cpu: true, memory: true, disk: true), memory: memory(.normal), disk: disk, account: nil)
    #expect(parts.map(\.name) == ["CPU", "메모리", "디스크"])
    #expect(parts.map(\.meaning) == ["사용", "사용", "남음"])
    #expect(parts.map(\.detail) == ["Mac 전체 사용률", "48 GB 중 29 GB 사용", "995 GB 중 528 GB 남음"])
    #expect(parts.map(\.isWarning) == [false, false, false])
    // The bar without the number fills with what is used.
    let bar = HintPart.all(for: MenuBarContent(memory: false, disk: true, value: false, graph: true), memory: nil, disk: disk, account: nil)[0]
    #expect(bar.meaning == "사용" && bar.detail == "995 GB 중 467 GB 사용")
    // Nothing chosen, or an AI account with no numbers yet: the item is the app's symbol, and the hint says so.
    for content in [MenuBarContent(memory: false), MenuBarContent(memory: false, ai: true)] {
        #expect(HintPart.all(for: content, memory: nil, disk: nil, account: nil).map(\.name) == ["Macbak"])
    }
}

/// The symbol changes with the pressure, so the word under the name says what it means.
@Test func hintExplainsMemoryPressure() {
    func part(_ pressure: MemoryPressure?) -> HintPart {
        HintPart.all(for: MenuBarContent(), memory: memory(pressure), disk: nil, account: nil)[0]
    }
    #expect(part(nil).meaning == "사용")
    #expect(part(.warning).meaning == "빠듯함" && part(.warning).isWarning)
    #expect(part(.critical).meaning == "부족함" && part(.critical).isWarning)
    #expect(part(.critical).detail == "큰 앱을 닫으면 나아집니다")
}

@MainActor @Test func hintExplainsTheNumberAndTheMarkOfTheBubble() {
    #expect(ai([short(41), week(20)]).meaning == "5시간 한도")
    #expect(ai([short(41), week(20)]).detail == "5시간 한도의 41% 사용")
    #expect(ai([short(82, resetsIn: 3_060), week(20)]).meaning == "곧 한도")
    #expect(ai([short(82, resetsIn: 3_060), week(20)]).detail == "51분 뒤 리셋")
    // The number is the time left, 1:40.
    #expect(ai([short(100, resetsIn: 6_000), week(20)]).meaning == "리셋까지")
    #expect(ai([short(100, resetsIn: 6_000), week(20)]).detail == "5시간 한도를 다 썼습니다")
    // Without the number no time left is drawn, so the sentence tells it.
    #expect(ai([short(100, resetsIn: 6_000), week(20)], value: false).meaning == "한도 끝")
    #expect(ai([short(100, resetsIn: 6_000), week(20)], value: false).detail == "1시간 40분 뒤 리셋")
    // Its reset passed or was not told: the number stays 100%.
    #expect(ai([short(100), week(20)]).meaning == "한도 끝")
    // The bubble warns of the longer window while the number is the short one's.
    #expect(ai([short(28), week(85)]).meaning == "주간 곧 한도")
    #expect(ai([short(28), week(85)]).detail == "5시간 28%, 주간 85% 사용")
    #expect(ai([short(82), week(100)]).meaning == "주간 한도 끝")
    // A seat's one limit is not named twice.
    let seat = UsageWindow(minutes: nil, used: 24, resetsAt: nil)
    #expect(ai([seat]).meaning == "한도")
    #expect(ai([seat]).detail == "한도의 24% 사용")
    #expect(ai([short(41), week(20)], thenFails: true).detail == "이전에 읽은 값입니다")
}

/// In every combination: the parts measured alone add up to the whole item, so the lines meet the icons; the names never
/// touch; the card holds them and stays on the display; and the pointer on an icon picks that icon.
@MainActor @Test func hintLinesUpWithEveryItem() throws {
    let system = SystemMonitor()
    let usage = AIUsage.fixture(claude: [.windows([short(41), week(20)])], codex: [])
    for bits in 0..<64 {
        func on(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
        let content = MenuBarContent(cpu: on(0), memory: on(1), disk: on(2), ai: on(3), value: on(4), graph: on(5))
        let parts = HintPart.all(for: content, memory: memory(.normal), disk: nil, account: usage.menuBarAccount(nil))
        let segments = MenuBarGlyph.widths(of: parts.map(\.id), in: content, system: system, usage: usage)
        let whole = MenuBarGlyph.image(for: content, system: system, usage: usage).size.width
        #expect(abs(HintLayout.total(of: segments) - whole) <= 1, "\(content)")

        // Far from the edges, and against the right one as beside the clock.
        for limits in [-2_000...CGFloat(2_000), -2_000...whole + 12] {
            let labels = parts.map(\.labelWidth), detail = try #require(parts.map(\.detailWidth).max())
            let layout = HintLayout(segments: segments, labels: labels, detail: detail, within: limits)
            for index in parts.indices.dropLast() {
                let room = layout.names[index + 1] - labels[index + 1] / 2 - layout.names[index] - labels[index] / 2
                #expect(room >= HintLayout.gap - 0.01, "\(content)")
            }
            #expect(layout.card.lowerBound <= layout.names[0] - labels[0] / 2)
            #expect(layout.card.upperBound >= layout.names[parts.count - 1] + labels[parts.count - 1] / 2)
            #expect(layout.width >= detail)
            #expect(layout.card.upperBound <= limits.upperBound + 0.01 && layout.card.lowerBound >= limits.lowerBound)
            for index in parts.indices { #expect(HintLayout.part(at: layout.icons[index], of: segments) == index) }
        }
    }
}

/// Window lists as macOS 27 gives them, with a second display under the first; in the second list the first display shows
/// a full-screen app, whose tabs are where the item would be.
@MainActor @Test func hintNeedsTheMenuBarInSight() {
    func window(_ layer: Int, _ frame: CGRect) -> [CFString: Any] {
        [kCGWindowLayer: layer, kCGWindowBounds: frame.dictionaryRepresentation]
    }
    let first = window(24, CGRect(x: 0, y: 0, width: 3008, height: 30)), second = window(24, CGRect(x: 507, y: 1692, width: 1728, height: 33))
    let tabs = window(0, CGRect(x: 0, y: 0, width: 3008, height: 40))
    let onFirst = CGPoint(x: 1900, y: 0.5), onSecond = CGPoint(x: 1500, y: 1692.5), above = CGPoint(x: 1500, y: 1691.5)
    #expect([onFirst, onSecond, above].map { MenuBarHint.menuBar(in: [first, second], covers: $0) } == [true, true, false])
    #expect([onFirst, onSecond].map { MenuBarHint.menuBar(in: [tabs, second], covers: $0) } == [false, true])
}

@Test func hintMovesNamesOnlyAsFarAsNeeded() {
    // Room for every name: each stays under its icon.
    #expect(HintLayout.spread([20, 100, 180], widths: [30, 30, 30]) == [20, 100, 180])
    // Two that would touch part evenly; the third is not dragged along.
    #expect(HintLayout.spread([20, 40, 180], widths: [30, 30, 30]) == [10, 50, 180])
    #expect(HintLayout.spread([], widths: []).isEmpty)
    // The room between two parts goes to the nearer, and beyond the ends to the last one there.
    #expect([-9, 0, 23, 25, 99].map { HintLayout.part(at: $0, of: [20, 20]) } == [0, 0, 0, 1, 1])
}

/// Against numbers set here, where `hintLinesUpWithEveryItem` goes by the widths the hint measured itself.
@MainActor @Test func hintLeavesRoomForItsWords() {
    // Two 20pt icons 8pt apart under 60pt names: the lines start mid-icon and bend out to names that do not touch.
    let tight = HintLayout(segments: [20, 20], labels: [60, 60], detail: 300, within: -500...500)
    #expect(tight.icons == [10, 38] && tight.names[1] - tight.names[0] >= 70)
    #expect(tight.width >= 300)
    let loose = HintLayout(segments: [80, 80], labels: [40, 40], detail: 0, within: -500...500)
    #expect(loose.names == loose.icons && tight.drop > loose.drop)
    // A longer name or sentence measures wider: "Claude" over "사용" would run into its neighbour if only one line counted.
    func part(_ name: String, _ meaning: String?, _ detail: String) -> HintPart { HintPart(id: .ai, name: name, meaning: meaning, detail: detail) }
    #expect(part("Claude", "사용", "").labelWidth > part("AI", "사용", "").labelWidth)
    #expect(part("AI", "5시간 한도", "").labelWidth > part("AI", nil, "").labelWidth)
    #expect(part("AI", nil, "5시간 한도의 41% 사용").detailWidth > 100)
}

/// The picture is drawn anew only when what the item shows changes. Taken out of the menu bar the item draws nothing, and
/// put back it shows what is so by then.
@MainActor @Test func menuBarPictureChangesOnlyWithWhatItShows() async throws {
    let system = SystemMonitor(), settings = MenuBarSettings(defaults: nil)
    let usage = AIUsage.fixture(claude: [.windows([short(41)])], codex: [])
    settings.content = MenuBarContent(memory: false, ai: true)
    let picture = MenuBarPicture(MenuBarHint.Source(system: system, settings: settings, usage: usage))
    /// Until the look that a change asked for is over: it was queued on the main actor before this.
    func settle() async { await Task { @MainActor in }.value }
    func read(_ used: Double) { usage.apply(.windows([short(used)]), to: "claude-code") }

    picture.start()
    #expect(picture.text == "Macbak, Claude 5시간 41% 사용")
    let first = picture.image
    // New memory readings, which this item does not show, the same limit again, and the label appearing again.
    for _ in 0..<3 {
        system.refreshAll()
        read(41)
        picture.start()
        await settle()
    }
    #expect(picture.image === first)

    // Two changes before the look: the later one shows. Then another, so it still waits for the next.
    read(42)
    read(43)
    await settle()
    #expect(picture.image !== first && picture.text == "Macbak, Claude 5시간 43% 사용")
    read(44)
    await settle()
    #expect(picture.text == "Macbak, Claude 5시간 44% 사용")

    let last = picture.image
    settings.isShown = false
    read(45)
    await settle()
    #expect(picture.image === last)
    settings.isShown = true
    await settle()
    #expect(picture.image !== last && picture.text == "Macbak, Claude 5시간 45% 사용")
}

/// One picture, each thing a person can choose changed in turn, and then the memory reading: a new drawing every time.
@MainActor @Test func menuBarPictureFollowsEveryChoice() async throws {
    let disk = DiskUsage(name: "Mac", total: 995_000_000_000, available: 528_000_000_000, availableNow: 500_000_000_000)
    let system = SystemMonitor.fixture(cpu: 0.37, memory: memory(.critical), disk: disk), settings = MenuBarSettings(defaults: nil)
    let usage = AIUsage.fixture(claude: [.windows([short(41)])], codex: [.windows([short(12)])])
    settings.content = MenuBarContent(memory: true, ai: true)
    let picture = MenuBarPicture(MenuBarHint.Source(system: system, settings: settings, usage: usage))
    picture.start()
    var last = picture.image
    func redraws(_ change: () -> Void) async -> Bool {
        change()
        await Task { @MainActor in }.value
        defer { last = picture.image }
        return picture.image !== last
    }
    #expect(await redraws { settings.content.disk = true })
    #expect(await redraws { settings.content.value = false })
    #expect(await redraws { settings.content.value = true })
    #expect(await redraws { settings.content.graph.toggle() })
    #expect(picture.text.contains("Claude 5시간 41% 사용"))
    let other = try #require(usage.accounts.last)
    #expect(await redraws { settings.content.aiAccount = other.id })
    #expect(picture.text.contains("\(other.name) 5시간 12% 사용"))
    for part in [\MenuBarContent.cpu, \.memory, \.ai] {
        #expect(await redraws { settings.content[keyPath: part].toggle() })
        #expect(await redraws { settings.content[keyPath: part].toggle() })
    }
    #expect(await !redraws {})
    // This Mac's own memory, not the fixture's critical one; its disk comes later.
    #expect(await redraws { system.refreshAll() })
}

/// A memory reading that wavers around the edge between two percents leaves the item as it is; one well past the edge, or far
/// away, shows at once.
@MainActor @Test func menuBarMemoryHoldsAtAnEdge() async throws {
    func reading(_ percent: Double) -> MemoryUsage {
        MemoryUsage(physical: 100_000, app: UInt64(percent * 1000), wired: 0, compressed: 0, cached: 0, free: 0, swapUsed: 0, swapTotal: 0, pressure: .normal)
    }
    let system = SystemMonitor.fixture(cpu: 0, memory: reading(60.4), disk: DiskUsage(name: "Mac", total: 2, available: 1, availableNow: 1))
    let picture = MenuBarPicture(MenuBarHint.Source(system: system, settings: MenuBarSettings(defaults: nil), usage: AIUsage.fixture(claude: [], codex: [])))
    picture.start()
    var last = picture.image
    for (percent, shown) in [(60.4, 60), (60.6, 60), (60.7, 60), (60.8, 61), (60.4, 61), (60.3, 61), (60.2, 60), (85.3, 85), (100, 100), (99.4, 100), (99.2, 99)] {
        let before = system.memoryShare
        system.take(reading(percent))
        await Task { @MainActor in }.value
        #expect(system.memory == reading(percent) && picture.text == "Macbak, 메모리 \(shown)% 사용", "\(percent)")
        #expect((picture.image === last) == (system.memoryShare == before), "\(percent)")
        last = picture.image
    }
    // This Mac's own memory, which is never near 1%.
    system.take(reading(1))
    system.refreshAll()
    let share = try #require(system.memoryShare), used = try #require(system.memory?.usedFraction)
    #expect(share > 0.02 && abs(share - used) <= 0.0075)
}

/// Every value the item shows is in the drawing and in the picture, at the precision that shows.
@MainActor @Test func menuBarDrawsEveryValueItShows() throws {
    let usage = AIUsage.fixture(claude: [], codex: [])
    func system(cpu: Double = 0.4, free: Int64 = 600, pressure: MemoryPressure = .normal) -> SystemMonitor {
        .fixture(cpu: cpu, memory: memory(pressure), disk: DiskUsage(name: "Mac", total: 2_000_000_000_000, available: free * 1_000_000_000,
                                                                    availableNow: free * 1_000_000_000))
    }
    func content(value: Bool = true, graph: Bool = true) -> MenuBarContent {
        MenuBarContent(cpu: true, memory: false, disk: true, value: value, graph: graph)
    }
    func drawing(cpu: Double = 0.4, free: Int64 = 600, value: Bool = true, graph: Bool = true) -> MenuBarGlyph.Drawing {
        .init(content(value: value, graph: graph), system: system(cpu: cpu, free: free), usage: usage)
    }
    #expect(drawing().parts.map(\.text) == ["40%", "600GB"] && drawing().parts.map(\.share) == [0.4, 0.7])
    #expect(drawing(value: false).parts.map(\.text) == [nil, nil] && drawing(graph: false).parts.map(\.share) == [0.4, nil])
    #expect([999, 1_000, 1_240].map { drawing(free: $0).parts[1].text } == ["999GB", "1.0TB", "1.2TB"])
    // Too little to see, and enough to.
    #expect(drawing(cpu: 0.401) == drawing() && drawing(cpu: 0.41) != drawing())

    let quiet = MenuBarGlyph.image(of: drawing(cpu: 0.1, value: false))
    #expect(try ink(MenuBarGlyph.image(of: drawing(cpu: 0.9, value: false))) > ink(quiet) * 1.05, "the ring fills")
    #expect(try ink(MenuBarGlyph.image(of: drawing(cpu: 0.1, free: 100, value: false))) > ink(quiet) * 1.05, "the bar fills")
    // The memory part: its icon tells of pressure, and its graph draws the readings there are.
    func memoryPart(_ system: SystemMonitor) -> MenuBarGlyph.Drawing { .init(MenuBarContent(value: false, graph: true), system: system, usage: usage) }
    let usual = memoryPart(system())
    #expect(usual.parts[0].symbol == "memorychip" && usual.parts[0].levels.count == 30)
    #expect(try ink(MenuBarGlyph.image(of: usual)) > ink(MenuBarGlyph.image(of: memoryPart(SystemMonitor()))) * 1.05)
    #expect(memoryPart(system(pressure: .warning)).parts[0].symbol == MemoryPressure.warning.symbol)
    func widths(value: Bool) -> [CGFloat] {
        MenuBarGlyph.widths(of: [.cpu, .disk], in: content(value: value), system: system(), usage: usage)
    }
    #expect(zip(widths(value: true), widths(value: false)).allSatisfy { $0 > $1 + 15 }, "each number has its room")
    // As sharp as the sharpest display.
    let sharp = drawing(), image = MenuBarGlyph.image(of: sharp)
    #expect(image.representations.first?.pixelsWide == Int((image.size.width * sharp.scale).rounded(.up)))
}

/// VoiceOver says what the hint says of the same item, and nothing of a normal pressure.
@MainActor @Test func menuBarSpeaksTheHintsWords() {
    let disk = DiskUsage(name: "Mac", total: 995_000_000_000, available: 528_000_000_000, availableNow: 500_000_000_000)
    let content = MenuBarContent(memory: true, disk: true, ai: true)
    let usage = AIUsage.fixture(claude: [.windows([short(28), week(85)])], codex: [])
    func spoken(_ pressure: MemoryPressure?) -> String {
        MenuBarGlyph.accessibilityText(for: content, system: .fixture(cpu: 0.37, memory: memory(pressure), disk: disk), usage: usage)
    }
    let bar = MenuBarContent(memory: false, disk: true, value: false, graph: true)
    let used = HintPart.all(for: bar, memory: nil, disk: disk, account: nil)[0].detail
    #expect(used.hasSuffix("467 GB 사용"))
    #expect(MenuBarGlyph.accessibilityText(for: bar, system: .fixture(cpu: 0, memory: memory(nil), disk: disk), usage: usage) == "Macbak, 디스크 467 GB 사용")
    let rest = " · 디스크 528 GB 남음 · Claude 5시간 28% 사용 · Claude 주간 85% 사용, 곧 한도"
    #expect(spoken(.normal) == "Macbak, 메모리 60% 사용" + rest)
    #expect(spoken(nil) == spoken(.normal))
    for pressure in [MemoryPressure.warning, .critical] {
        let hint = HintPart.all(for: content, memory: memory(pressure), disk: disk, account: nil)[0]
        #expect(spoken(pressure) == "Macbak, 메모리 60% 사용, \(hint.meaning ?? "")" + rest)
    }
    #expect(MemoryPressure.warning.iconMeaning == "빠듯함" && MemoryPressure.critical.iconMeaning == "부족함")

    /// The hint's part and VoiceOver's sentence for one account, without the number, whose hint tells the reset too.
    func both(_ window: UsageWindow, thenFails: Bool = false) -> (hint: HintPart, spoken: String) {
        let usage = AIUsage.fixture(claude: [.windows([window])] + (thenFails ? [.unreadable] : []), codex: [])
        let content = MenuBarContent(memory: false, ai: true, value: false)
        return (HintPart.all(for: content, memory: nil, disk: nil, account: usage.menuBarAccount(nil), now: .now)[0],
                MenuBarGlyph.accessibilityText(for: content, system: SystemMonitor(), usage: usage))
    }
    for (used, meaning) in [(82.0, "곧 한도"), (100, "한도 끝")] {
        // Half a minute more, so that both read the same minute.
        let (hint, spoken) = both(UsageWindow(minutes: 300, used: used, resetsAt: .now + 3_090))
        #expect(hint.meaning == meaning && hint.detail == "51분 뒤 리셋")
        #expect(spoken == "Macbak, Claude 5시간 \(Int(used))% 사용, \(meaning), \(hint.detail)")
    }
    let old = both(short(41), thenFails: true)
    #expect(old.hint.detail == "이전에 읽은 값입니다" && old.spoken == "Macbak, Claude 5시간 41% 사용, 이전에 읽은 값")
}
