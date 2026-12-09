import AppKit
import Testing
@testable import Macbak

/// The 활동 readouts: CPU as cores, memory's one-line reason, and the pressure graph's breaks.
@Suite struct VitalsTests {
    private static let gib: UInt64 = 1 << 30

    private static func memory(app: UInt64, compressed: UInt64, original: UInt64, swap: UInt64 = 0) -> MemoryUsage {
        MemoryUsage(physical: 48 * gib, app: app * gib, wired: 4 * gib, compressed: compressed * gib, compressedOriginal: original * gib,
                    cached: 0, free: 0, swapUsed: swap * gib, swapTotal: swap * gib, pressure: .normal, pressureShare: 0.3)
    }

    @Test func aProcessCPUReadsAsCores() {
        #expect(250.0.coreText == "코어 2.5개")
        #expect(100.0.coreText == "코어 1개")
        #expect(0.0.coreText == "코어 0개")
    }

    @Test func memorySaysItRanShortOnlyWhenTheDemandExceedsTheMac() throws {
        // 30 + 4 + 20 = 54 GB before compression on a 48 GB Mac.
        let short = try #require(Self.memory(app: 30, compressed: 5, original: 20, swap: 2).whyText)
        #expect(short.contains("보다 많습니다") && short.contains("스왑"))
        // 10 + 4 + 20 = 34 GB: macOS compressed rarely used pages, nothing ran short.
        let roomy = try #require(Self.memory(app: 10, compressed: 5, original: 20).whyText)
        #expect(roomy.contains("압축해 두었습니다") && !roomy.contains("보다 많습니다") && !roomy.contains("스왑"))
        #expect(Self.memory(app: 10, compressed: 0, original: 0).whyText == nil)
        let swapOnly = try #require(Self.memory(app: 10, compressed: 0, original: 0, swap: 1).whyText)
        #expect(swapOnly.hasPrefix("스왑"))
    }

    @Test func aGapInThePressureSamplesStartsANewLine() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let times: [TimeInterval] = [0, 30, 60, 600, 630]  // a sleep between 60 s and 600 s
        let samples = times.enumerated().map { PressureSample(id: $0.offset, date: start.addingTimeInterval($0.element), share: 0.3, level: .normal) }
        #expect(MemoryChart.segments(samples, gap: 60).map(\.segment) == [0, 0, 0, 1, 1])
        #expect(MemoryChart.segments([], gap: 60).isEmpty)
    }

    @Test func eachRingShowsItsOwnValue() {
        let sample = VitalSample(cpu: 0.2, gpu: nil, memory: 0.45)
        #expect(sample.value(of: .cpu) == 0.2 && sample.value(of: .gpu) == nil && sample.value(of: .memory) == 0.45)
    }

    @Test func nestedRingsKeepAGapBetweenThem() {
        #expect(ConcentricVitalRings.diameters(for: 76) == [76, 58, 40])
    }

    /// Animations that never end, anywhere in the layer tree.
    @MainActor private static func endlessMotions(_ layer: CALayer?) -> [String] {
        guard let layer else { return [] }
        let own = (layer.animationKeys() ?? []).filter { layer.animation(forKey: $0)?.repeatCount == .infinity }
        return own + (layer.sublayers ?? []).flatMap { endlessMotions($0) }
    }

    @MainActor @Test func aRingOnlyGlidesToANewValue() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        let ring = ActivityRingView(frame: NSRect(x: 0, y: 0, width: 76, height: 76))
        window.contentView?.addSubview(ring)
        ring.set(value: 0.5, tint: .systemPink, lineWidth: 6, reduceMotion: false)
        ring.set(value: 0.9, tint: .systemPink, lineWidth: 6, reduceMotion: false)
        #expect(Self.endlessMotions(ring.layer).isEmpty)
        ring.set(value: nil, tint: .systemPink, lineWidth: 6, reduceMotion: true)
        #expect(Self.endlessMotions(ring.layer).isEmpty)
    }
}
