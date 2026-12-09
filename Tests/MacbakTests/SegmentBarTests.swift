import AppKit
import Testing
@testable import Macbak

@MainActor @Test func aSegmentThatLeavesTheBarTakesItsLayerWithIt() throws {
    let bar = SegmentBarView(reveals: false)
    let parts = ["apps", "cache", "free"].map { SegmentBarView.Part(id: $0, value: 1, color: .systemBlue, striped: false) }
    bar.set(parts, animated: false)
    let three = try #require(bar.layer?.sublayers?.count)
    bar.set(Array(parts.prefix(2)), animated: false)
    #expect(bar.layer?.sublayers?.count == three - 1)
}

@MainActor @Test func aSegmentReplacedAtTheSameShareIsStillPlaced() {
    let bar = SegmentBarView(reveals: false)
    bar.frame = NSRect(x: 0, y: 0, width: 100, height: 10)
    func part(_ id: String) -> SegmentBarView.Part { .init(id: id, value: 1, color: .systemBlue, striped: false) }
    bar.set([part("a"), part("b")], animated: false)
    bar.set([part("c"), part("b")], animated: false)
    #expect(bar.layer?.sublayers?.allSatisfy { $0.frame.width > 0 } == true)
}
