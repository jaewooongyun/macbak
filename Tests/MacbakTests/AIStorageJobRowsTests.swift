import Foundation
import Testing
@testable import Macbak

/// The AI storage scan lists each finished job's scratch folder as its own row, the same rows the disk screen shows, and
/// says which running tool keeps a cache.
@Suite struct AIStorageJobRowsTests {
    private static func scan(_ box: Sandbox, catalog: [AITool] = [AITool.claudeCode], running: Set<String> = []) -> [CleanupCandidate] {
        AIStorageScanner.scan(running: running, openFiles: OpenFiles.parse(lsofOutput([])), catalog: catalog, shared: [], home: box.root).candidates
    }

    @Test func eachFinishedJobIsItsOwnRowChosenOnlyByHand() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let first = try JobScratchTests.job(box, "done-one")
        let second = try JobScratchTests.job(box, "done-two")
        try JobScratchTests.sessions(box)
        let jobs = Self.scan(box).filter { $0.id.hasPrefix("jobs.") }
        #expect(Set(jobs.flatMap(\.targets).map(\.path.path)) == [first.path, second.path])
        #expect(jobs.allSatisfy { $0.isSelectable && $0.manualOnly && !$0.isPreselected && $0.targets[0].grant?.kind == .jobScratch })
        // The disk screen's expanded scan finds the same rows under the same ids.
        let disk = JobScratchScanner.scan(ProjectDiscoveryTests.context(box.root))
        #expect(Set(disk.map(\.id)) == Set(jobs.map(\.id)))
    }

    @Test func aJobBothScansListCountsOnceAsTheLaterScanSawIt() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try JobScratchTests.job(box, "done-one")
        try JobScratchTests.job(box, "done-two")
        try JobScratchTests.sessions(box)
        let rows = JobScratchScanner.scan(ProjectDiscoveryTests.context(box.root))
        #expect(rows.count == 2)
        var older = rows, newer = rows
        older[0].lowerBound = true  // what only the older scan said
        newer.removeLast()  // and a job the newer one no longer found
        let other = CleanupCandidate.samples[0]  // a row only one scan lists stays either way
        let earlier = Date.now.addingTimeInterval(-60), later = Date.now
        for merged in [CleanupCandidate.merged(older + [other], newer, jobsRead: (earlier, later)),
                       CleanupCandidate.merged(newer + [other], older, jobsRead: (later, earlier))] {
            let jobs = merged.filter(\.isJobScratch)
            #expect(jobs.map(\.id) == [rows[0].id] && !jobs[0].lowerBound)
            #expect(merged.contains { $0.id == other.id })
        }
        // A side that has not read the jobs gives none of them.
        #expect(CleanupCandidate.merged(older, newer, jobsRead: (nil, later)).map(\.id) == [rows[0].id])
    }

    @Test func aJobStillRunningOrJustFinishedHasNoRow() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try JobScratchTests.job(box, "working", state: "working")
        try JobScratchTests.job(box, "fresh", age: 1)
        try JobScratchTests.sessions(box)
        #expect(!Self.scan(box).contains { $0.id.hasPrefix("jobs.") })
    }

    @Test func aFolderThatCouldNotBeReadStaysEvenWhenSmall() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try JobScratchTests.job(box, "locked")
        try FileManager.default.removeItem(at: box.root.appending(path: ".claude/jobs/locked/tmp/work/out.bin"))
        try box.file(".claude/jobs/locked/tmp/work/small.bin", bytes: 4096, modified: daysAgo(10))
        let locked = try box.folder(".claude/jobs/locked/tmp/sealed")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        try JobScratchTests.sessions(box)
        let row = try #require(Self.scan(box).first { $0.id.hasPrefix("jobs.") })
        #expect(row.lowerBound && !row.isSelectable)
    }

    @Test func onlyTheScannedToolsJobsAreListed() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try JobScratchTests.job(box, "done-old")
        try JobScratchTests.sessions(box)
        #expect(Self.scan(box, catalog: []).isEmpty)
    }

    @Test func aCacheKeptByARunningToolNamesTheTool() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("cache/a/blob.bin", bytes: 4096, modified: daysAgo(30))
        try box.file("logs/old.log", bytes: 4096, modified: daysAgo(30))
        // A catalog tool with only these two areas: the reason names the tool as the catalog does.
        var tool = AITool.claudeCode
        tool.sessions = nil
        tool.jobs = nil
        tool.cleanable = [
            StorageArea(id: "cache", name: "cache", symbol: "doc", paths: [.home("cache")], kind: .cache),
            StorageArea(id: "logs", name: "logs", symbol: "doc", paths: [.home("logs")], kind: .stale(days: 7)),
        ]
        let rows = Self.scan(box, catalog: [tool], running: [tool.id])
        let cache = try #require(rows.first { $0.id == tool.id + ".cache" })
        #expect(cache.verdict.status == .protected)
        #expect(cache.evidence.protectedReason == tool.name + " 실행 중이라 보호합니다")
        // Old logs go whether or not the tool runs.
        let logs = try #require(rows.first { $0.id == tool.id + ".logs" })
        #expect(logs.evidence.protectedReason == nil && logs.verdict.status == .ready)
        #expect(Self.scan(box, catalog: [tool]).first { $0.id == tool.id + ".cache" }?.evidence.protectedReason == nil)
    }
}
