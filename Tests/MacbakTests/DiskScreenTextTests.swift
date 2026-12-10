import Testing
@testable import Macbak

/// The line under the disk's capacity about the expanded scan, and the volume card's ⓘ.
@MainActor
@Suite struct DiskScreenTextTests {
    static let walking = "홈 폴더의 프로젝트를 찾는 중입니다(3~4분). 찾는 대로 목록에 더합니다."

    @Test func whileTheWalkRunsItSaysHowLongEvenOverAnOlderResult() {
        #expect(DiskScreen.discoveryText(scanningProjects: true, discovery: nil) == Self.walking)
        #expect(DiskScreen.discoveryText(scanningProjects: true, discovery: ProjectDiscovery.Result()) == Self.walking)
    }

    /// Where it did not look moves to the ⓘ; the line says only whether the walk ran out of time.
    @Test func afterItSaysOnlyWhetherItRanOut() {
        var found = ProjectDiscovery.Result()
        found.skipped = ["휴지통", "링크 1곳"]
        #expect(DiskScreen.discoveryText(scanningProjects: false, discovery: found) == nil)
        found.partial = true
        #expect(DiskScreen.discoveryText(scanningProjects: false, discovery: found) == "프로젝트 검사는 시간이 다 돼 일부만 봤습니다.")
    }

    /// The ⓘ names the fixed places the walk never enters, then what the last walk passed by, read failures included.
    @Test func volumeInfoListsTheExcludedPlaces() {
        let disk = DiskUsage(name: "디스크", total: 100, available: 40, availableNow: 40)
        let info = DiskScreen.volumeInfo(disk, environment: nil, discovery: nil)
        #expect(info.contains("검사하지 않은 곳: ~/Library(캐시는 기본 검사에서 봄 · 앱 지원 폴더 안 git 작업 트리는 이 검사가 봄), 휴지통, 데스크톱·문서·다운로드(접근 권한이 필요해 건너뜀)"))
        #expect(!info.contains("macOS가 필요할 때 비웁니다"))
        #expect(!info.contains("지난 검사에서"))
        var found = ProjectDiscovery.Result(skipped: ProjectDiscovery.excluded.map(\.reason))
        found.skipped += ["읽지 못한 폴더 2곳", "앱 번들 1곳"]
        let after = DiskScreen.volumeInfo(disk, environment: nil, discovery: found)
        #expect(after.contains("지난 검사에서 건너뛴 곳: 읽지 못한 폴더 2곳, 앱 번들 1곳"))
    }

    @Test func beforeAnyItSaysNothing() {
        #expect(DiskScreen.discoveryText(scanningProjects: false, discovery: nil) == nil)
    }
}
