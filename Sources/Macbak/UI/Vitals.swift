import SwiftUI

extension VitalSample.Vital {
    /// Each ring's colour: CPU pink, GPU indigo, memory in its pressure colour (green until macOS reports a level).
    func ringTint(pressure: MemoryPressure?) -> Color {
        switch self {
        case .cpu: .pink
        case .gpu: .indigo
        case .memory: pressure?.tint ?? .green
        }
    }

    /// What VoiceOver reads after the name: the value and, for memory, the pressure level — what a ring or a readout shows
    /// beside its number.
    func spokenValue(_ value: Double?, pressure: MemoryPressure?) -> String {
        guard let value else { return "읽을 수 없음" }
        var parts = [(value * 100).percentText]
        if self == .memory, let pressure { parts.append("압력 \(pressure.shortTitle)") }
        return parts.joined(separator: ", ")
    }
}

/// CPU, GPU and memory pressure as three rings one inside the other: the menu bar panel's activity.
struct ConcentricVitalRings: View {
    let sample: VitalSample?
    let pressure: MemoryPressure?
    var size: CGFloat = 76

    nonisolated static let lineWidth: CGFloat = 6
    nonisolated static let gap: CGFloat = 3

    /// Outer to inner, each a line and a gap inside the last.
    nonisolated static func diameters(for size: CGFloat) -> [CGFloat] {
        (0..<3).map { size - CGFloat($0) * 2 * (lineWidth + gap) }
    }

    var body: some View {
        let diameters = Self.diameters(for: size)
        ZStack {
            ForEach(Array(VitalSample.Vital.allCases.enumerated()), id: \.element) { index, vital in
                ActivityRing(value: sample?.value(of: vital), tint: vital.ringTint(pressure: pressure), lineWidth: Self.lineWidth)
                    .frame(width: diameters[index], height: diameters[index])
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)  // the readouts beside it say the same in words
    }
}

/// CPU, GPU and memory pressure as three fixed columns beside the panel's rings: name, value and, for memory, the
/// pressure level.
/// - Note: Fixed columns, not `AdaptiveGrid`: beside the rings the panel leaves about 200pt, where the grid folds to two.
struct VitalReadouts: View {
    let sample: VitalSample?
    let pressure: MemoryPressure?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(VitalSample.Vital.allCases, id: \.self) { vital in
                readout(vital)
            }
        }
    }

    private func readout(_ vital: VitalSample.Vital) -> some View {
        let value = sample?.value(of: vital)
        return VStack(alignment: .leading, spacing: 2) {
            Text(vital.title).font(.caption).foregroundStyle(.secondary)
            Text(value.map { ($0 * 100).percentText } ?? "–").font(Theme.numeral(15)).monospacedDigit()
            if vital == .memory, value != nil, let pressure {
                Text(pressure.shortTitle).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vital.title)
        .accessibilityValue(sample == nil ? "재는 중" : vital.spokenValue(value, pressure: pressure))
    }
}
