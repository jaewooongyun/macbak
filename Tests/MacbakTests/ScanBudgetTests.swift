import Foundation
import Testing
@testable import Macbak

/// The expanded scan's walk leaves git a share of its time, each project's listing has its own limit, and projects git
/// failed on are told apart from projects no time was left for.
@Suite(.timeLimit(.minutes(1))) struct ScanBudgetTests {
    private static func git(_ arguments: [String], in folder: URL) throws {
        let options = ["-C", folder.path(percentEncoded: false), "-c", "core.hooksPath=/dev/null", "-c", "init.defaultBranch=main"]
        let output = Command.run("/usr/bin/git", options + arguments, timeout: .seconds(30))
        try #require(output?.status == 0, "git \(arguments.joined(separator: " "))")
    }

    /// A Gradle project whose `build` git ignores.
    private static func project(_ box: Sandbox, _ name: String) throws {
        try box.file(name + "/build.gradle", bytes: 10)
        try box.file(name + "/.gitignore", bytes: 0)
        try Data("build/\n".utf8).write(to: box.root.appending(path: name + "/.gitignore"))
        try box.file(name + "/build/out.bin", bytes: 100)
        try git(["init", "-q"], in: box.root.appending(path: name))
    }

    @Test func theWalkDeadlineLeavesTheGitReserve() {
        let start = ContinuousClock.now
        let budget = ProjectDiscovery.Budget(time: .seconds(90), items: 10, gitReserve: .seconds(25))
        #expect(budget.walkDeadline(start: start) == start.advanced(by: .seconds(65)))
        #expect(ProjectDiscovery.Budget().walkDeadline(start: start) == start.advanced(by: .seconds(65)), "the default keeps 25 s of 90")
    }

    @Test func aReserveBeyondHalfIsHalved() {
        let start = ContinuousClock.now
        let budget = ProjectDiscovery.Budget(time: .seconds(30), items: 10, gitReserve: .seconds(25))
        #expect(budget.walkDeadline(start: start) == start.advanced(by: .seconds(15)))
    }

    @Test func noReserveKeepsTheOldDeadline() {
        let start = ContinuousClock.now
        let budget = ProjectDiscovery.Budget(time: .seconds(90), items: 10, gitReserve: .zero)
        #expect(budget.walkDeadline(start: start) == start.advanced(by: .seconds(90)))
    }

    @Test func aCutWalkStillListsIgnoredFolders() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Self.project(box, "proj")
        for index in 0..<20 { try box.folder("proj/src/module\(index)/deep") }
        let limits = Limits()
        let result = ProjectDiscovery.walk(home: box.root, budget: .init(time: .seconds(30), items: 2)) { root, limit in
            limits.add(limit)
            return Git.ignoredFolders(root, timeout: limit)
        }
        #expect(result.partial, "the walk was cut")
        #expect(result.artifacts.map { $0.folder.lastPathComponent } == ["build"], "the project it reached is still listed")
        #expect(result.gitFailed == 0 && result.gitUnattempted == 0)
        #expect(limits.all.allSatisfy { $0 <= .seconds(10) } && !limits.all.isEmpty, "each listing has its own limit")
    }

    @Test func unattemptedAndFailedAreCountedApart() throws {
        let box = try Sandbox()
        defer { box.remove() }
        for name in ["first", "second", "third"] { try Self.project(box, name) }
        // The first listing fails at once; the second is listed but uses up the time; the third gets none.
        let calls = Limits()
        let result = ProjectDiscovery.walk(home: box.root, budget: .init(time: .milliseconds(600), items: 1_000, gitReserve: .milliseconds(300))) { _, limit in
            calls.add(limit)
            switch calls.all.count {
            case 1: return nil
            default:
                Thread.sleep(forTimeInterval: 0.8)
                return []
            }
        }
        #expect(calls.all.count == 2)
        #expect(result.gitFailed == 1 && result.gitUnattempted == 1, "failed \(result.gitFailed) · unattempted \(result.gitUnattempted)")
        #expect(result.partial)
        #expect(result.skipped.contains("git 목록을 못 읽은 프로젝트 1곳"))
        #expect(result.skipped.contains("시간이 모자라 git 목록을 못 본 프로젝트 1곳"))
    }

    /// A listing the whole budget's end cut short ran out of time: it is not counted as git failing.
    @Test func aListingCutByTheDeadlineIsUnattempted() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Self.project(box, "only")
        let result = ProjectDiscovery.walk(home: box.root, budget: .init(time: .milliseconds(400), items: 1_000, gitReserve: .milliseconds(200))) { _, _ in
            Thread.sleep(forTimeInterval: 0.6)
            return nil
        }
        #expect(result.gitFailed == 0 && result.gitUnattempted == 1)
    }
}

private final class Limits: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Duration] = []
    func add(_ value: Duration) { lock.withLock { values.append(value) } }
    var all: [Duration] { lock.withLock { values } }
}
