import Foundation
import Testing
@testable import Macbak

@Suite struct ReleaseNotesTests {
    private static let sample = """
    # 디스크와 메모리를 지도로 봅니다
    디스크와 메모리가 어디에 쓰이는지 지도로 보여 줍니다.
    지도에서 바로 골라 정리하면 됩니다.

    ## 공간 지도 · 디스크 <!-- rectangle.split.2x2 -->
    폴더가 차지한 크기를 칸 넓이로 보여 줍니다.
    - 칸을 누르면 그 폴더로 들어갑니다
    - 지울 수 있는 칸은 골라서 바로 정리하면 됩니다

    ## 메모리 지도 · 메모리 <!-- 없는기호 -->
    앱마다 쓰는 메모리를 칸 넓이로 보여 줍니다.
    > 탭 제목과 주소는 저장하지 않습니다

    ## 업데이트 소식 · 설정
    설정에서 다시 볼 수 있습니다.

    <!-- 관리자 메모:
    여러 줄 주석은 앱에 나오지 않는다 -->
    ## 고친 것
    - 지도가 가끔 비던 문제

    ## 그 밖에
    - README 그림

    ## 설치
    dmg 를 엽니다.
    """

    @Test func parsesEveryPart() {
        let notes = ReleaseNotes.parse(Self.sample, version: "0.10.0")
        #expect(notes.title == "디스크와 메모리를 지도로 봅니다")
        #expect(notes.summary == "디스크와 메모리가 어디에 쓰이는지 지도로 보여 줍니다. 지도에서 바로 골라 정리하면 됩니다.")
        #expect(notes.features.map(\.name) == ["공간 지도", "메모리 지도", "업데이트 소식"])
        #expect(notes.features[0].screen == .disk && notes.features[0].symbol == "rectangle.split.2x2")
        #expect(notes.features[0].points.count == 2 && notes.features[0].line == "폴더가 차지한 크기를 칸 넓이로 보여 줍니다.")
        #expect(notes.features[1].note == "탭 제목과 주소는 저장하지 않습니다")
        #expect(notes.fixes == ["지도가 가끔 비던 문제"] && notes.others == ["README 그림"])
    }

    @Test func unknownSymbolFallsBackToTheScreen() {
        let notes = ReleaseNotes.parse(Self.sample, version: "0.10.0")
        #expect(notes.features[1].symbol == Screen.memory.symbol)
    }

    @Test func settingsFeatureOpensSettings() {
        let feature = ReleaseNotes.parse(Self.sample, version: "0.10.0").features[2]
        #expect(feature.screen == nil && feature.opensSettings && feature.symbol == "gearshape")
    }

    @Test func sampleHasNoProblems() {
        #expect(ReleaseNotes.problems(in: Self.sample).isEmpty)
    }

    @Test func unknownScreenIsNamed() {
        let bad = Self.sample.replacingOccurrences(of: "공간 지도 · 디스크", with: "공간 지도 · 없는화면")
        let problems = ReleaseNotes.problems(in: bad)
        #expect(problems.count == 1 && problems[0].contains("없는화면"))
    }

    @Test func formatLimitsAreChecked() {
        let tooMany = """
        # 제목
        요약입니다.

        ## 공간 지도 · 디스크
        - 하나
        - 둘
        - 셋
        - 넷
        > 하나
        > 둘
        """
        let problems = ReleaseNotes.problems(in: tooMany)
        #expect(problems.count == 3)
        #expect(ReleaseNotes.problems(in: "요약만 있습니다.").first == "제목(# 한 문장)이 없습니다")
        #expect(ReleaseNotes.problems(in: "# 제목만").first == "제목 아래 요약 문단이 없습니다")

        // The app shows only the first description line, so a second one is named rather than lost.
        let twoLines = Self.sample.replacingOccurrences(of: "폴더가 차지한 크기를 칸 넓이로 보여 줍니다.\n", with: "폴더가 차지한 크기를 칸 넓이로 보여 줍니다.\n덧붙인 줄.\n")
        let lines = ReleaseNotes.problems(in: twoLines)
        #expect(lines.count == 1 && lines[0].contains("2줄"))

        // Under 고친 것 and 그 밖에 the app keeps only '- ' lines; 설치 is not shown at all.
        let prose = "# 제목\n요약입니다.\n\n## 고친 것\n- 하나\n설명 문장입니다.\n\n## 설치\n아무 글이나 됩니다.\n"
        let found = ReleaseNotes.problems(in: prose)
        #expect(found.count == 1 && found[0].contains("고친 것"))
        // Text above the title is dropped by the app, so it is named.
        let early = ReleaseNotes.problems(in: "앞에 쓴 글\n" + Self.sample)
        #expect(early.count == 1 && early[0].contains("제목(#) 앞"))
        // The same notes saved with CRLF, a blank line and a comment above the title, are fine.
        let crlf = ("\n<!-- 메모 -->\n" + Self.sample).replacingOccurrences(of: "\n", with: "\r\n")
        #expect(ReleaseNotes.problems(in: crlf).isEmpty)
    }

    @Test func reservedSectionsKeepTheirOrder() {
        let wrong = """
        # 제목
        요약입니다.

        ## 그 밖에
        - 하나
        ## 고친 것
        - 둘
        ## 공간 지도 · 디스크
        한 줄
        """
        let problems = ReleaseNotes.problems(in: wrong)
        #expect(problems.count == 2)
    }

    @Test func versionsCompareAsNumbers() {
        #expect(ReleaseNotes.isOlder("0.9.0", than: "0.10.0"))
        #expect(ReleaseNotes.isOlder("0.10", than: "0.10.1"))
        #expect(!ReleaseNotes.isOlder("0.10.0", than: "0.10"))
        #expect(ReleaseNotes.numbers("0.x") == [])
    }

    @Test func folderReadsNotesInVersionOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for version in ["0.10.0", "0.9.0", "0.11.0"] {
            try "# 판 \(version)\n요약입니다.\n".write(to: dir.appendingPathComponent("v\(version).md"), atomically: true, encoding: .utf8)
        }
        try "무시".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        #expect(ReleaseNotes.all(in: dir).map(\.version) == ["0.9.0", "0.10.0", "0.11.0"])
    }

    @Test func repositoryNoteFitsTheFormat() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ReleaseNotes/v0.10.0.md")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(ReleaseNotes.problems(in: text).isEmpty)
        #expect(ReleaseNotes.parse(text, version: "0.10.0").features.count == 4)
    }
}

/// Which version's news the sidebar card shows, and the main window's sheet requests.
@MainActor
@Suite struct ReleaseNewsTests {
    private static func notes(_ versions: String...) -> [ReleaseNotes] {
        versions.map { ReleaseNotes(version: $0, title: "제목", summary: "요약", features: [], fixes: [], others: []) }
    }

    private static let shipped = notes("0.9.0", "0.9.1", "0.10.0", "0.11.0")

    /// Defaults of their own, removed when `body` returns.
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "macbak.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    private func news(_ defaults: UserDefaults, launchedBefore: Bool = true, version: String = "0.11.0",
                      bundled: [ReleaseNotes] = shipped) -> ReleaseNews {
        ReleaseNews(version: version, bundled: bundled, launchedBefore: launchedBefore, defaults: defaults)
    }

    // MARK: The card

    @Test func updatingFromBeforeTheNewsShowsTheCard() {
        withDefaults { #expect(news($0, launchedBefore: true).showsCard) }
    }

    @Test func aFirstLaunchShowsNoCard() {
        withDefaults { defaults in
            #expect(!news(defaults, launchedBefore: false).showsCard)
            // Counted as seen, so the next launch of the same version shows none either.
            #expect(!news(defaults, launchedBefore: true).showsCard)
        }
    }

    @Test func theSameVersionShowsNoCard() {
        withDefaults { defaults in
            defaults.set("0.11.0", forKey: "news.lastSeen")
            #expect(!news(defaults).showsCard)
        }
    }

    @Test func goingBackAVersionShowsNoCard() {
        withDefaults { defaults in
            defaults.set("0.12.0", forKey: "news.lastSeen")
            #expect(!news(defaults).showsCard)
        }
    }

    @Test func noNotesForThisVersionShowsNoCard() {
        withDefaults { #expect(!news($0, bundled: Self.notes("0.9.0", "0.10.0")).showsCard) }
    }

    @Test func dismissingKeepsTheCardAway() {
        withDefaults { defaults in
            defaults.set("0.10.0", forKey: "news.lastSeen")
            let first = news(defaults)
            #expect(first.showsCard)
            first.markSeen()
            #expect(!first.showsCard)
            #expect(!news(defaults).showsCard)
            // A later version shows its own card.
            #expect(news(defaults, version: "0.12.0", bundled: Self.shipped + Self.notes("0.12.0")).showsCard)
        }
    }

    // MARK: Skipped versions

    @Test func versionsInstalledOverAreListed() {
        withDefaults { defaults in
            defaults.set("0.9.0", forKey: "news.lastLaunched")
            #expect(news(defaults).skipped.map(\.version) == ["0.9.1", "0.10.0"])
        }
    }

    @Test func skippedVersionsSurviveARelaunchBeforeReading() {
        withDefaults { defaults in
            defaults.set("0.9.0", forKey: "news.lastLaunched")
            _ = news(defaults)
            #expect(news(defaults).skipped.map(\.version) == ["0.9.1", "0.10.0"])
        }
    }

    @Test func noLastLaunchListsNothing() {
        withDefaults { #expect(news($0).skipped.isEmpty) }
    }

    // MARK: Sheet requests

    @Test func aSecondRequestReplacesTheFirst() {
        let navigation = AppNavigation()
        navigation.requestSheet(.news)
        let first = navigation.sheet?.id
        navigation.requestSheet(.news)
        #expect(navigation.sheet?.kind == .news && navigation.sheet?.id != first)
    }

    @Test func aReturnToTheReportIsKeptOverTheNews() {
        let navigation = AppNavigation()
        navigation.requestSheet(.report, isReturn: true)
        navigation.requestSheet(.news)
        #expect(navigation.sheet?.kind == .report && navigation.sheet?.isReturn == true)
    }

    @Test func requestsRunOutAfterAMinute() {
        let navigation = AppNavigation()
        let start = Date.now
        navigation.requestSheet(.report, isReturn: true, now: start)
        let request = navigation.sheet!
        #expect(request.isLive(at: start + 59) && !request.isLive(at: start + 60))
        // A return that ran out gives way.
        navigation.requestSheet(.news, now: start + 61)
        #expect(navigation.sheet?.kind == .news)
    }

    @Test func finishingAnOlderRequestKeepsTheNewer() {
        let navigation = AppNavigation()
        navigation.requestSheet(.news)
        let older = navigation.sheet!.id
        navigation.requestSheet(.report)
        navigation.finishSheet(older)
        #expect(navigation.sheet?.kind == .report)
        navigation.finishSheet(navigation.sheet!.id)
        #expect(navigation.sheet == nil)
    }
}
