import Darwin
import Foundation
import os
import Testing
@testable import Macbak

/// A program with a name no other process has. A link to `/bin/sleep` is no good: the kernel names a process after the
/// file the link leads to, and a copy of a system program is not allowed to run. A program built here is.
private func uniqueSleeper() throws -> (name: String, path: String) {
    let name = "mbprobe\(Int.random(in: 100_000...999_999))"
    let path = FileManager.default.temporaryDirectory.appending(path: name).path
    let cc = Process()
    cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
    cc.arguments = ["-x", "c", "-", "-o", path]
    let source = Pipe()
    cc.standardInput = source
    try cc.run()
    source.fileHandleForWriting.write(Data("#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(c > 1 ? atoi(v[1]) : 5); }\n".utf8))
    try source.fileHandleForWriting.close()
    cc.waitUntilExit()
    #expect(cc.terminationStatus == 0)
    return (name, path)
}

private func sample(_ classifier: AIProcessClassifier, until done: (AIProcessSampler.Result) -> Bool) -> AIProcessSampler.Result {
    var result = AIProcessSampler.sample(previous: [:], previousTime: 0, classifier: classifier)
    for _ in 0..<40 where !done(result) {
        usleep(50_000)
        result = AIProcessSampler.sample(previous: [:], previousTime: 0, classifier: classifier)
    }
    return result
}

@Test func samplerKeepsMacbaksOwnReadsRunningButOutOfTheCounts() throws {
    let sleeper = try uniqueSleeper()
    defer { try? FileManager.default.removeItem(atPath: sleeper.path) }
    let tool = AITool(id: "probe", name: "Probe", vendor: .other, symbol: "terminal",
                      process: ProcessRule(names: [sleeper.name], sessions: .rootProcess))
    let classifier = AIProcessClassifier([tool])

    // Started by this process, as Macbak starts `codex app-server` to read usage.
    let child = Process()
    child.executableURL = URL(fileURLWithPath: sleeper.path)
    child.arguments = ["5"]
    try child.run()
    defer { child.terminate() }
    let own = sample(classifier) { $0.running.contains("probe") }
    #expect(own.running.contains("probe"))
    #expect(own.tools.isEmpty)

    // The same program started by something else (here a shell this process started): the person's, so it counts.
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "'\(sleeper.path)' 3; true"]
    try shell.run()
    defer { shell.terminate() }
    let theirs = sample(classifier) { !$0.tools.isEmpty }
    #expect(theirs.tools.first?.processes == 1)
    #expect(theirs.tools.first?.sessions == 1)
    #expect(theirs.running.contains("probe"))
}

/// A tool told by the sleeper's own name.
private func probe(_ sleeper: (name: String, path: String), id: String = "probe") -> AITool {
    AITool(id: id, name: id, vendor: .other, symbol: "terminal", process: ProcessRule(names: [sleeper.name], sessions: .rootProcess))
}

private func run(_ path: String) throws -> Process {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: path)
    child.arguments = ["20"]
    try child.run()
    return child
}

/// A sample that knows the last one's processes finds the same tools as one that reads them all, and a new process at once.
@Test func samplerFindsTheSameToolsFromWhatItKnows() throws {
    let first = try uniqueSleeper(), second = try uniqueSleeper()
    defer { for path in [first.path, second.path] { try? FileManager.default.removeItem(atPath: path) } }
    let classifier = AIProcessClassifier([probe(first, id: "first"), probe(second, id: "second")])
    let one = try run(first.path)
    defer { one.terminate() }
    func next(_ known: [pid_t: AIProcessSampler.Known], until done: (AIProcessSampler.Result) -> Bool) -> AIProcessSampler.Result {
        var result = AIProcessSampler.sample(previous: [:], previousTime: 0, known: known, classifier: classifier)
        for _ in 0..<40 where !done(result) {
            usleep(50_000)
            result = AIProcessSampler.sample(previous: [:], previousTime: 0, known: known, classifier: classifier)
        }
        return result
    }
    // Until the program runs in place of the copy of this one that started it, or it is read again under its own name.
    let before = next([:]) { $0.running == ["first"] && $0.known[one.processIdentifier]?.process.name == first.name }
    #expect(before.running == ["first"])
    #expect(before.known[one.processIdentifier]?.tool?.id == "first")
    #expect(before.known.count > 50 && before.known.values.contains { $0.tool == nil }, "the others are known as no tool")

    let two = try run(second.path)
    defer { two.terminate() }
    // Once its program runs, one sample is enough.
    func isRunning(_ pid: pid_t) -> Bool {
        var name = [UInt8](repeating: 0, count: 64), path = [UInt8](repeating: 0, count: 4096)
        proc_name(pid, &name, 64)
        proc_pidpath(pid, &path, 4096)
        return [name, path].allSatisfy { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self).hasSuffix(second.name) }
    }
    try #require((0..<100).contains { _ in usleep(20_000); return isRunning(two.processIdentifier) })
    let after = AIProcessSampler.sample(previous: [:], previousTime: 0, known: before.known, classifier: classifier)
    #expect(after.running == ["first", "second"])
    let kept = after.known.filter { before.known[$0.key]?.readAt == $0.value.readAt }
    #expect(kept[one.processIdentifier] != nil && kept.count > before.known.count * 9 / 10, "known, so not read again")
    #expect(after.running == AIProcessSampler.sample(previous: [:], previousTime: 0, classifier: classifier).running)
    one.terminate()
    one.waitUntilExit()
    let last = AIProcessSampler.sample(previous: [:], previousTime: 0, known: after.known, classifier: classifier)
    #expect(last.running == ["second"] && last.known[one.processIdentifier] == nil, "an ended process is forgotten")
}

/// Sessions told by a process's arguments are counted for a known one too, though the arguments are not remembered.
@Test func samplerCountsTheSessionsOfAKnownTool() throws {
    let sleeper = try uniqueSleeper()
    defer { try? FileManager.default.removeItem(atPath: sleeper.path) }
    let classifier = AIProcessClassifier([AITool(id: "probe", name: "Probe", vendor: .other, symbol: "terminal",
                                                 process: ProcessRule(names: [sleeper.name], sessions: .argv0(sleeper.path)))])
    // Started by a shell: one this process starts is not counted.
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "'\(sleeper.path)' 5; true"]
    try shell.run()
    defer { shell.terminate() }
    var first = AIProcessSampler.sample(previous: [:], previousTime: 0, known: [:], classifier: classifier)
    for _ in 0..<40 where !first.known.values.contains(where: { $0.tool != nil && $0.process.name == sleeper.name }) {
        usleep(50_000)
        first = AIProcessSampler.sample(previous: [:], previousTime: 0, known: [:], classifier: classifier)
    }
    let second = AIProcessSampler.sample(previous: [:], previousTime: 0, known: first.known, classifier: classifier)
    let read = [first, second].map { $0.known.values.first { $0.tool != nil }?.readAt }
    #expect(read[0] != nil && read[0] == read[1], "known, so not read again")
    #expect([first, second].map { $0.tools.first?.sessions } == [1, 1])
}

/// What is known is used, or nothing is saved; but not for another process with the same id, one that runs another program
/// now, or after a minute. A sample told of nothing, as the one before a deletion, reads every process.
@Test func samplerForgetsAProcessWhoseIDWasReused() throws {
    let sleeper = try uniqueSleeper()
    defer { try? FileManager.default.removeItem(atPath: sleeper.path) }
    let classifier = AIProcessClassifier([probe(sleeper)])
    let child = try run(sleeper.path)
    defer { child.terminate() }
    let pid = child.processIdentifier
    var seen: AIProcessSampler.Known?
    for _ in 0..<40 where seen?.tool == nil {
        usleep(50_000)
        seen = AIProcessSampler.sample(previous: [:], previousTime: 0, known: [:], classifier: classifier).known[pid]
    }
    var wrong = try #require(seen)
    wrong.tool = probe(sleeper, id: "wrong")
    func running(_ known: AIProcessSampler.Known) -> Set<String> {
        AIProcessSampler.sample(previous: [:], previousTime: 0, known: [pid: known], classifier: classifier).running
    }
    #expect(running(wrong) == ["wrong"])
    var other = wrong
    other.process.seconds -= 1
    #expect(running(other) == ["probe"])
    other = wrong
    other.process.microseconds += 1
    #expect(running(other) == ["probe"])
    other = wrong
    other.process.name = "zsh"
    #expect(running(other) == ["probe"])
    other = wrong
    other.readAt = .now - AIProcessSampler.knownFor
    #expect(running(other) == ["probe"])
    let fresh = AIProcessSampler.sample(previous: [:], previousTime: 0, classifier: classifier)
    #expect(fresh.running == ["probe"] && fresh.known.isEmpty)
}

/// A script runtime is told by its arguments, which it can rewrite, so it is read every time.
@Test func samplerNeverKnowsAScriptRuntime() throws {
    let sleeper = try uniqueSleeper()
    let runtime = sleeper.path + "-runtime/node"
    try FileManager.default.createDirectory(atPath: sleeper.path + "-runtime", withIntermediateDirectories: true)
    try FileManager.default.copyItem(atPath: sleeper.path, toPath: runtime)
    defer { for path in [sleeper.path, sleeper.path + "-runtime"] { try? FileManager.default.removeItem(atPath: path) } }
    let plain = try run(sleeper.path), node = try run(runtime)
    defer { plain.terminate(); node.terminate() }
    var known: [pid_t: AIProcessSampler.Known] = [:]
    for _ in 0..<40 where known[plain.processIdentifier]?.process.name != sleeper.name {
        usleep(50_000)
        known = AIProcessSampler.sample(previous: [:], previousTime: 0, known: [:]).known
    }
    #expect(known[plain.processIdentifier] != nil && known[node.processIdentifier] == nil)
}

/// A process that ended and was not collected yet has no path; that must not read as "could be a tool", and what was known
/// of it while it ran must not read as "still runs".
@Test func samplerStaysCompleteBesideAnEndedProcess() throws {
    let sleeper = try uniqueSleeper()
    defer { try? FileManager.default.removeItem(atPath: sleeper.path) }
    let classifier = AIProcessClassifier([probe(sleeper)])
    func sample(_ known: [pid_t: AIProcessSampler.Known]?) -> AIProcessSampler.Result {
        AIProcessSampler.sample(previous: [:], previousTime: 0, known: known, classifier: classifier)
    }
    // Another process can end while the list is read, so each is asked until it holds.
    try #require((0..<20).contains { _ in sample(nil).complete }, "this Mac's list is complete without one")

    var pid: pid_t = 0
    var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(sleeper.path), strdup("20"), nil]
    defer { arguments.forEach { free($0) } }
    try #require(posix_spawn(&pid, sleeper.path, nil, nil, &arguments, nil) == 0 && pid > 0)
    var alive: [pid_t: AIProcessSampler.Known] = [:]
    for _ in 0..<40 where alive[pid]?.tool == nil {
        usleep(50_000)
        alive = sample([:]).known
    }
    #expect(alive[pid]?.tool != nil)
    // Waits for it to end without collecting it.
    kill(pid, SIGKILL)
    var info = siginfo_t()
    #expect(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0)
    defer { waitpid(pid, nil, 0) }
    #expect((0..<20).contains { _ in
        [sample(nil), sample([:]), sample(alive)].allSatisfy { $0.complete && $0.running.isEmpty && $0.known[pid] == nil }
    })
}

/// A process that ran another program in its place keeps its id and start time; its new name says to read it again.
@Test func samplerReadsAgainAProcessThatRanAnotherProgram() throws {
    let sleeper = try uniqueSleeper()
    defer { try? FileManager.default.removeItem(atPath: sleeper.path) }
    let classifier = AIProcessClassifier([probe(sleeper)])
    let child = Process(), input = Pipe()
    child.executableURL = URL(fileURLWithPath: "/bin/sh")
    child.arguments = ["-c", "read line; exec '\(sleeper.path)' 20"]
    child.standardInput = input
    try child.run()
    defer { child.terminate() }
    var known: [pid_t: AIProcessSampler.Known] = [:]
    func sampleUntil(_ done: (AIProcessSampler.Known) -> Bool) -> Bool {
        (0..<40).contains { _ in
            usleep(50_000)
            known = AIProcessSampler.sample(previous: [:], previousTime: 0, known: known, classifier: classifier).known
            return known[child.processIdentifier].map(done) ?? false
        }
    }
    #expect(sampleUntil { $0.tool == nil })
    input.fileHandleForWriting.write(Data("\n".utf8))
    #expect(sampleUntil { $0.tool?.id == "probe" })
}

/// A scan reads which tools run for itself, and is told of none while nothing watches the processes.
@MainActor @Test func aScanReadsTheRunningToolsItself() async throws {
    let storage = AIStorage(), monitor = AIMonitor()
    let seen = OSAllocatedUnfairLock(initialState: [Set<String>?]())
    storage.read = { running, ages in
        seen.withLock { $0.append(running) }
        return AIStorageReport(totals: [], candidates: [], scannedAt: .now, duration: 0, ages: ages)
    }
    await storage.scan(using: monitor)
    await monitor.wake()
    let watched = try #require(monitor.runningToolIDs)
    // A tool that starts after the monitor's sample.
    let tool = try #require(AITool.catalog.first { !$0.process.names.isEmpty && !watched.contains($0.id) })
    let sleeper = try uniqueSleeper(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let path = folder.appending(path: tool.process.names[0]).path
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.moveItem(atPath: sleeper.path, toPath: path)
    let child = try run(path)
    defer { child.terminate() }
    await storage.scan(using: monitor)
    let answers = seen.withLock { $0 }
    #expect(answers.count == 2 && answers[0] == nil && answers[1]?.contains(tool.id) == true)
}
