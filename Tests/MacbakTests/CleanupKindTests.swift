import Foundation
import SwiftUI
import Testing
@testable import Macbak

private func row(_ id: String, gb: Double = 1, targets: Bool = true, _ evidence: Evidence = DiskNarratorTests.ready) -> CleanupCandidate {
    DiskNarratorTests.row(id, gb, evidence, targets: targets)
}

/// The kinds a group folds its rows into, told by the row's id alone.
@Suite struct CleanupKindTests {
    /// Every scanner's id prefix lands in one kind; anything else is an AI tool's (the AI storage rows and its jobs).
    @Test(arguments: [
        ("xcode.derivedData.x", CleanupKind.xcodeBuild), ("project.derivedData.x", .xcodeBuild),
        ("project.artifact.x", .projectOutput), ("project.nodeModules.x", .projectOutput),
        ("work.app.x", .appCopies), ("work.media.x", .media),
        ("simulator.x", .simulators), ("devicesupport.x", .simulators), ("runtime.x", .simulators),
        ("caches.x", .appCaches), ("logs.old", .appCaches),
        ("general.x", .devTools),
        ("jobs.claude.x", .aiTools), ("claude.web-cache", .aiTools), ("shared.uv", .aiTools),
    ])
    func eachPrefixHasItsKind(id: String, kind: CleanupKind) {
        #expect(CleanupKind(id: id) == kind)
    }

    /// Kinds come in their fixed order, each largest first, and a kind with no rows is left out.
    @Test func groupedKeepsTheKindsOrderAndPutsTheLargestFirst() {
        let groups = CleanupKind.grouped([row("general.a", gb: 1), row("xcode.small", gb: 1), row("xcode.large", gb: 5)])
        #expect(groups.map(\.kind) == [.xcodeBuild, .devTools])
        #expect(groups[0].rows.map(\.id) == ["xcode.large", "xcode.small"])
    }

    /// A kind the scanner set wins over the id prefix: an app's own cache the general scan found sits with app caches.
    @Test func theScannersKindWinsOverThePrefix() {
        var cache = row("general.library/containers/app/data/library/caches/x", gb: 1)
        cache.kind = .appCaches
        #expect(CleanupKind.grouped([cache, row("general.a", gb: 1)]).map(\.kind) == [.appCaches, .devTools])
        #expect(cache.with(evidence: cache.evidence, aiEvidence: nil).kind == .appCaches)
    }

    /// The render tool's sample rows span several kinds, so the snapshot shows kind lines and not one flat list.
    @Test func theSnapshotSamplesSpanSeveralKinds() {
        #expect(CleanupKind.grouped(CleanupCandidate.samples).count > 1)
    }
}

/// What a group's head counts: in the groups a person picks from, only rows with something to delete.
@MainActor
@Suite struct BoardHeaderTotalsTests {
    @Test func choosableGroupsLeaveOutRowsWithNothingToDelete() {
        let rows = [row("caches.a"), row("caches.info", targets: false)]
        #expect(CleanupBoard<EmptyView>.listed(.ready, rows).map(\.id) == ["caches.a"])
        #expect(CleanupBoard<EmptyView>.listed(.review, rows).map(\.id) == ["caches.a"])
    }

    /// A protected row with nothing to delete, such as a running AI job, still shows and counts.
    @Test func otherGroupsListEveryRow() {
        let rows = [row("caches.a"), row("claude.jobs-running", targets: false)]
        #expect(CleanupBoard<EmptyView>.listed(.protected, rows).count == 2)
        #expect(CleanupBoard<EmptyView>.listed(.deferred, rows).count == 2)
    }
}
