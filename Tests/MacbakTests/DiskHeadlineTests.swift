import Testing
@testable import Macbak

/// The disk screen's big number is the space left; the words beside it say so and give the space used, so it is not
/// read as what the disk holds.
@Suite struct DiskHeadlineTests {
    @Test func theHeadlineSaysLeftAndUsed() {
        let disk = DiskUsage(name: "Macintosh HD", total: 995_000_000_000, available: 444_000_000_000, availableNow: 420_000_000_000)
        let text = DiskScreen.headline(disk)
        #expect(text == "남음 · 사용 중 551 GB · 전체 995 GB")
        #expect(!text.contains("사용 가능"), "the old words read as taken")
    }
}
