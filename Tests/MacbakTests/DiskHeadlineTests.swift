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

    /// Swap takes disk space that only a restart returns; under 1 GB, or unread, nothing is said.
    @Test func swapIsSaidFromOneGigabyte() {
        #expect(DiskScreen.swapText(nil) == nil)
        #expect(DiskScreen.swapText(999_999_999) == nil)
        #expect(DiskScreen.swapText(49_600_000_000) == "디스크의 스왑 49.6 GB · Mac을 다시 시작하면 비워집니다")
    }
}
