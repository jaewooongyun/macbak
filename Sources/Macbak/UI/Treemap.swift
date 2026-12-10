import CoreGraphics

/// Rectangles whose areas are in proportion to sizes, laid out as squarified treemaps do (Bruls, Huizing and van Wijk):
/// each row is grown while that keeps its rectangles closer to square, then laid along the shorter side of what is left.
enum Treemap {
    /// One rectangle per size, in the same order; a size of zero or less gets an empty rectangle at the origin.
    static func layout(_ sizes: [Double], in bounds: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: sizes.count)
        let total = sizes.reduce(0) { $0 + max($1, 0) }
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return result }
        let scale = Double(bounds.width * bounds.height) / total
        let order = sizes.indices.filter { sizes[$0] > 0 }.sorted { sizes[$0] > sizes[$1] }
        var left = bounds
        var row: [Int] = []

        // The worst aspect ratio in a row laid along a side of this length.
        func worst(_ row: [Int], side: Double) -> Double {
            let areas = row.map { sizes[$0] * scale }
            let sum = areas.reduce(0, +)
            guard let largest = areas.max(), let smallest = areas.min(), sum > 0, smallest > 0, side > 0 else { return .infinity }
            return max(side * side * largest / (sum * sum), sum * sum / (side * side * smallest))
        }

        func place(_ row: [Int]) {
            let areas = row.map { sizes[$0] * scale }
            let sum = areas.reduce(0, +)
            if left.width >= left.height {
                // A column on the left, as tall as what is left.
                let width = sum / Double(left.height)
                var y = Double(left.minY)
                for (index, item) in row.enumerated() {
                    let height = areas[index] / width
                    result[item] = CGRect(x: Double(left.minX), y: y, width: width, height: height)
                    y += height
                }
                left = CGRect(x: Double(left.minX) + width, y: Double(left.minY), width: max(0, Double(left.width) - width), height: Double(left.height))
            } else {
                // A row along the top, as wide as what is left.
                let height = sum / Double(left.width)
                var x = Double(left.minX)
                for (index, item) in row.enumerated() {
                    let width = areas[index] / height
                    result[item] = CGRect(x: x, y: Double(left.minY), width: width, height: height)
                    x += width
                }
                left = CGRect(x: Double(left.minX), y: Double(left.minY) + height, width: Double(left.width), height: max(0, Double(left.height) - height))
            }
        }

        var next = 0
        while next < order.count {
            let side = Double(min(left.width, left.height))
            let grown = row + [order[next]]
            if row.isEmpty || worst(grown, side: side) <= worst(row, side: side) {
                row = grown
                next += 1
            } else {
                place(row)
                row = []
            }
        }
        if !row.isEmpty { place(row) }
        return result
    }
}
