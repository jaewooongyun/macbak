import CoreGraphics
import Testing
@testable import Macbak

/// The treemap's rectangles: in proportion to the sizes, inside the bounds, never overlapping, whatever the sizes.
@Suite struct TreemapTests {
    static let bounds = CGRect(x: 0, y: 0, width: 800, height: 320)

    static func overlaps(_ rects: [CGRect]) -> Bool {
        for (i, a) in rects.enumerated() where a.width > 0 {
            for b in rects[(i + 1)...] where b.width > 0 && a.intersection(b).width > 1e-6 && a.intersection(b).height > 1e-6 { return true }
        }
        return false
    }

    @Test(arguments: [[135.0, 112, 52, 35, 24, 22, 10, 3, 2.5], [1, 1, 1, 1], [1000, 1], [5], [3, 0, 7]])
    func areasAreInProportionInsideTheBoundsWithoutOverlap(_ sizes: [Double]) {
        let rects = Treemap.layout(sizes, in: Self.bounds)
        let total = sizes.reduce(0, +)
        #expect(rects.count == sizes.count)
        for (size, rect) in zip(sizes, rects) {
            let expected = Double(Self.bounds.width * Self.bounds.height) * size / total
            #expect(abs(Double(rect.width * rect.height) - expected) < 1e-3, "\(size): \(rect)")
            if size > 0 {
                #expect(rect.minX >= -1e-6 && rect.minY >= -1e-6 && rect.maxX <= Self.bounds.maxX + 1e-6 && rect.maxY <= Self.bounds.maxY + 1e-6)
            }
        }
        #expect(!Self.overlaps(rects))
    }

    @Test func nothingToLayOutGivesEmptyRectangles() {
        #expect(Treemap.layout([], in: Self.bounds).isEmpty)
        #expect(Treemap.layout([0, 0], in: Self.bounds) == [.zero, .zero])
        #expect(Treemap.layout([-3, 2], in: Self.bounds)[0] == .zero)
        #expect(Treemap.layout([4, 2], in: .zero) == [.zero, .zero])
    }

    /// Squarified: no tile of a realistic set is a sliver.
    @Test func tilesStayCloseToSquare() {
        let rects = Treemap.layout([135, 112, 52, 35, 24, 22, 10, 9, 8, 7], in: Self.bounds)
        let worst = rects.map { max($0.width / $0.height, $0.height / $0.width) }.max() ?? 0
        #expect(worst < 4, "\(worst)")
    }

    /// While the pointer is over the map, the sizes taken then are laid out, whatever the readings say now; once the tiles
    /// are different ones, their own sizes are.
    @Test func heldSizesKeepTheLayoutOnlyForTheSameTiles() {
        let tiles = [MapTile(id: "a", name: "a", value: 10, valueText: ""), MapTile(id: "b", name: "b", value: 12, valueText: "")]
        let own = Treemap.layout([10, 12], in: Self.bounds)
        #expect(TreemapView.rects(tiles, held: nil, in: Self.bounds) == own)
        let held = Treemap.layout([9, 11], in: Self.bounds)
        #expect(TreemapView.rects(tiles, held: [(id: "b", value: 9), (id: "a", value: 11)], in: Self.bounds) == [held[1], held[0]])
        #expect(TreemapView.rects(tiles, held: [(id: "a", value: 11), (id: "c", value: 9)], in: Self.bounds) == own)
        #expect(TreemapView.rects(tiles, held: [(id: "a", value: 11)], in: Self.bounds) == own)
    }

    /// Tiles of equal size, listed the other way round by a new reading, stay where they were while held.
    @Test func heldTiesKeepTheirPlaces() {
        let now = [MapTile(id: "b", name: "b", value: 10, valueText: ""), MapTile(id: "a", name: "a", value: 10, valueText: "")]
        let rects = TreemapView.rects(now, held: [(id: "a", value: 10), (id: "b", value: 10)], in: Self.bounds)
        let first = Treemap.layout([10, 10], in: Self.bounds)
        #expect(rects[1] == first[0])
        #expect(rects[0] == first[1])
    }
}
