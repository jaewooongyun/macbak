import AppKit
import Testing
@testable import Macbak

/// The readouts: CPU as cores.
@Suite struct VitalsTests {
    @Test func aProcessCPUReadsAsCores() {
        #expect(250.0.coreText == "코어 2.5개")
        #expect(100.0.coreText == "코어 1개")
        #expect(0.0.coreText == "코어 0개")
    }
}
