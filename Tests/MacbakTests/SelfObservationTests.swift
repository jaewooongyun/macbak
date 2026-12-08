import Darwin
import Foundation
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
