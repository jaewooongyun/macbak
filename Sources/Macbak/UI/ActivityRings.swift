import AppKit
import SwiftUI

/// The activity rings of the glance card and the menu bar panel, in Core Animation.
/// - Important: The app sets each new value once per 2-second sample and the fill glides there in 0.22 s; nothing
///   repeats in between. An endless motion here would make WindowServer composite the display on every frame (a single
///   beating heart once cost 18 to 25 points of a core), and a SwiftUI animation would be a main-thread commit per frame,
///   the cost `Theme.liveChange` documents.

// MARK: - Activity ring

/// A value as a ring that fills clockwise from the top, a shade darker at its start.
struct ActivityRing: NSViewRepresentable {
    let value: Double?
    let tint: Color
    var lineWidth: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> ActivityRingView { ActivityRingView() }

    func updateNSView(_ view: ActivityRingView, context: Context) {
        view.set(value: value, tint: NSColor(tint), lineWidth: lineWidth, reduceMotion: reduceMotion)
    }
}

final class ActivityRingView: LiveShapeView {
    private let track = CAShapeLayer()
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()

    private var value: Double?
    private var tint = NSColor.systemPink
    private var lineWidth: CGFloat = 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        for shape in [track, fillMask] {
            shape.fillColor = nil
            shape.lineCap = .round
            shape.strokeColor = NSColor.black.cgColor
        }
        fill.type = .conic
        fill.mask = fillMask
        for sub in [track, fill] { layer?.addSublayer(sub) }
        fillMask.strokeEnd = 0
    }

    required init?(coder: NSCoder) { nil }

    func set(value: Double?, tint: NSColor, lineWidth: CGFloat, reduceMotion: Bool) {
        let old = self.value
        self.value = value.map { min(max($0, 0), 1) }
        self.tint = tint
        if lineWidth != self.lineWidth {
            self.lineWidth = lineWidth
            needsLayout = true
        }
        paint()
        // Model values are set straight away (no reveal from empty), so the first fill shows whichever of layout,
        // joining a window and this call comes first.
        let shown = self.value ?? 0
        glide(animated: !reduceMotion && old != nil) { self.fillMask.strokeEnd = shown }
    }

    override func paint() {
        resolve {
            track.strokeColor = NSColor.quaternaryLabelColor.cgColor
            // A conic gradient runs counterclockwise from the top and the arc clockwise, so the colours go light to dark
            // along the gradient; the sliver just counterclockwise of the top (under the start's round cap) stays dark.
            let dark = tint.blended(withFraction: 0.3, of: .black) ?? tint
            fill.colors = [dark.cgColor, dark.cgColor, tint.cgColor, dark.cgColor]
            fill.locations = [0, 0.025, 0.035, 1]
        }
    }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height) - lineWidth
        guard side > 0 else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        // Unflipped view: angles grow counterclockwise, so start at the top and go clockwise.
        path.addArc(center: center, radius: side / 2, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        still {
            for shape in [track, fillMask] {
                shape.frame = bounds
                shape.path = path
                shape.lineWidth = lineWidth
            }
            fill.frame = bounds
            fill.startPoint = CGPoint(x: 0.5, y: 0.5)
            fill.endPoint = CGPoint(x: 0.5, y: 1)
        }
    }
}
