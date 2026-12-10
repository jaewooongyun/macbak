import SwiftUI

/// One tile of a treemap: its area is `value` against the others'.
struct MapTile: Identifiable, Equatable {
    let id: String
    let name: String
    let value: Double
    let valueText: String
    /// A second line where the tile has room, such as how much of it may be cleaned.
    var detail: String?
    /// The tile's ground.
    var ground: Color = Color.primary.opacity(0.07)
    /// The part painted from the bottom up, as a share of the tile, in `fill`.
    var fillShare: Double = 0
    var fill: Color = .blue
    /// The part of the fill striped, as a share of the tile: what was picked of it.
    var stripeShare: Double = 0
    /// It has tiles of its own to go into.
    var opens = false
    /// Spoken by VoiceOver and shown on hover, when it says more than the name and size.
    var help: String?
}

/// A treemap that fits the width it is given: each tile a button. A tile that holds others is gone into with one click;
/// any other tile is picked. Labels show only where they fit; a tile's full description is its help and its
/// accessibility label. While the pointer is over the map the tiles keep their places, so readings that change every few
/// seconds do not move a tile from under it.
struct TreemapView: View {
    let tiles: [MapTile]
    let selected: String?
    var height: CGFloat = 320
    let select: (MapTile) -> Void
    let open: (MapTile) -> Void
    @State private var pointer: CGPoint?
    /// The sizes the layout keeps while the pointer is over the map, by tile, in the order they were taken.
    @State private var held: [(id: String, value: Double)]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The space left between tiles, taken out of each laid-out rectangle so areas stay in proportion.
    static let gap: CGFloat = 2

    /// Each tile's rectangle. While held sizes are for the same tiles they are laid out in the held order, so tiles of
    /// equal size keep their places too; otherwise the tiles' own sizes are.
    nonisolated static func rects(_ tiles: [MapTile], held: [(id: String, value: Double)]?, in bounds: CGRect) -> [CGRect] {
        let index = Dictionary(tiles.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let held, held.count == tiles.count, Set(held.map(\.id)).count == tiles.count,
              held.allSatisfy({ index[$0.id] != nil }) else {
            return Treemap.layout(tiles.map(\.value), in: bounds)
        }
        let laid = Treemap.layout(held.map(\.value), in: bounds)
        var rects = [CGRect](repeating: .zero, count: tiles.count)
        for (position, entry) in held.enumerated() { rects[index[entry.id]!] = laid[position] }
        return rects
    }

    var body: some View {
        GeometryReader { geometry in
            let rects = Self.rects(tiles, held: held, in: CGRect(origin: .zero, size: geometry.size))
                .map { $0.insetBy(dx: Self.gap / 2, dy: Self.gap / 2) }
            // The tile under the pointer now, after any change of layout.
            let hovered = pointer.flatMap { point in rects.firstIndex { $0.contains(point) } }.map { tiles[$0].id }
            ZStack(alignment: .topLeading) {
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    let rect = rects[index]
                    if rect.width >= 2, rect.height >= 2 {
                        Button {
                            if tile.opens { open(tile) } else { select(tile) }
                        } label: {
                            TileFace(tile: tile, size: rect.size, hovered: hovered == tile.id, selected: selected == tile.id)
                        }
                        .buttonStyle(.plain)
                        .linkPointer()
                        .help(tile.help ?? "\(tile.name) \(tile.valueText)")
                        .accessibilityLabel(tile.help ?? "\(tile.name) \(tile.valueText)")
                        .accessibilityHint(tile.opens ? "누르면 안으로 들어갑니다" : "")
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    pointer = point
                    if held.map({ Set($0.map(\.id)) != Set(tiles.map(\.id)) }) ?? true {
                        held = tiles.map { ($0.id, $0.value) }
                    }
                case .ended:
                    pointer = nil
                    held = nil
                }
            }
            // Other tiles while the pointer stays, as on going into a folder: their places are taken now, not at its next move.
            .onChange(of: Set(tiles.map(\.id))) {
                if pointer != nil { held = tiles.map { ($0.id, $0.value) } }
            }
            .animation(reduceMotion ? nil : Theme.stateChange, value: tiles.map(\.id))
        }
        .frame(height: height)
    }
}

extension View {
    /// The pointing hand over something to click, where macOS offers it (15 and later).
    @ViewBuilder
    func linkPointer() -> some View {
        if #available(macOS 15.0, *) { pointerStyle(.link) } else { self }
    }
}

/// How one tile looks: a quiet ground, the fill rising from the bottom, the picked part striped within it, and the name
/// and size at the top left where they fit.
private struct TileFace: View {
    let tile: MapTile
    let size: CGSize
    let hovered: Bool
    let selected: Bool

    private static let radius: CGFloat = 6

    var body: some View {
        let fillHeight = size.height * CGFloat(min(max(tile.fillShare, 0), 1))
        let stripeHeight = size.height * CGFloat(min(max(tile.stripeShare, 0), min(max(tile.fillShare, 0), 1)))
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        // Labels sit at the top; on a tile filled up to them they read in white.
        let onFill = fillHeight > size.height - 40
        ZStack(alignment: .bottomLeading) {
            shape.fill(tile.ground)
            if fillHeight > 0 {
                Rectangle().fill(tile.fill).frame(height: fillHeight)
            }
            if stripeHeight > 0 {
                Stripes().frame(height: stripeHeight)
            }
            VStack(alignment: .leading, spacing: 2) {
                if size.width >= 64, size.height >= 34 {
                    Text(tile.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(tile.valueText).font(.callout.monospacedDigit()).opacity(0.75).lineLimit(1)
                }
                if size.width >= 96, size.height >= 70, let detail = tile.detail {
                    Text(detail).font(.caption).opacity(0.75).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(onFill ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            if tile.opens, hovered || selected, size.width >= 40, size.height >= 28 {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(onFill ? Color.white : Color.secondary)
                    .padding(6)
                    .frame(width: size.width, height: size.height, alignment: .topTrailing)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay {
            if selected {
                shape.strokeBorder(Color.accentColor, lineWidth: 2)
            } else if hovered {
                shape.strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
            }
        }
        .contentShape(shape)
    }
}

/// The way back up a treemap: each step above the one shown, then the one shown.
struct MapTrail: View {
    let steps: [(id: String, name: String)]
    let go: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
                if index == steps.count - 1 {
                    Text(step.name).font(.callout.weight(.medium)).lineLimit(1)
                } else {
                    Button(step.name) { go(index) }.buttonStyle(.link).font(.callout).lineLimit(1)
                }
            }
        }
    }
}

/// A map's key in one line: a swatch and a word per colour.
struct MapLegend: View {
    struct Item {
        let style: AnyShapeStyle
        var striped = false
        let title: String
    }

    let items: [Item]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(item.style)
                        .overlay { if item.striped { Stripes().clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous)) } }
                        .frame(width: 10, height: 10)
                    Text(item.title).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
