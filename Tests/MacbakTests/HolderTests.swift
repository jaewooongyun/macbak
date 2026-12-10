import Foundation
import Testing
@testable import Macbak

/// A row kept for an open file says which programs hold it, so a person can tell an editor at work from a background
/// indexer left running for weeks. The names are for reading only: the judgement stays the same.
@Suite(.timeLimit(.minutes(1))) struct HolderTests {
    /// `lsof -Fpcn` output: one `p`, an optional `c`, then `n` lines per process, padded past the minimum line count.
    static func output(_ processes: [(pid: Int, command: String?, paths: [String])]) -> Command.Output {
        var lines = ["p1", "cfiller"] + Array(repeating: "n/System/Library/filler", count: OpenFiles.minimumLines)
        for process in processes {
            lines.append("p\(process.pid)")
            if let command = process.command { lines.append("c" + command) }
            lines += process.paths.map { "n" + $0 }
        }
        return Command.Output(status: 0, stdout: Data(lines.joined(separator: "\n").utf8))
    }

    @Test func holdersAreNamedOncePerProgram() throws {
        let open = try #require(OpenFiles.parse(Self.output([
            (11, "SourceKitService", ["/a/b/x", "/a/b/y"]), (12, "sourcekit-lsp", ["/a/b/z"]), (13, "Other", ["/c/d"]),
            (14, "SourceKitService", ["/a/b/w"]),
        ]), ownPID: 99))
        #expect(open.holders(under: "/a/b") == ["SourceKitService", "sourcekit-lsp"])
        #expect(open.holders(under: "/a/b/x") == ["SourceKitService"])
        #expect(open.holders(under: "/a/bc").isEmpty, "a sibling with the same prefix is not below")
        #expect(open.anyOpen(under: "/a/b"))
    }

    @Test func twoProgramsOnTheSamePathAreBothNamed() throws {
        let open = try #require(OpenFiles.parse(Self.output([(50, "zsh", ["/a/b"]), (51, "Finder", ["/a/b"])]), ownPID: 99))
        #expect(open.holders(under: "/a/b") == ["Finder", "zsh"])
    }

    @Test func macbakItselfIsNeverAHolder() throws {
        let open = try #require(OpenFiles.parse(Self.output([(20, "Macbak", ["/a/b/own"]), (99, "anything", ["/a/b/self"])]), ownPID: 99))
        #expect(open.holders(under: "/a/b").isEmpty)
        #expect(!open.anyOpen(under: "/a/b"))
    }

    @Test func aNewProcessResetsTheCommandName() throws {
        let open = try #require(OpenFiles.parse(Self.output([(30, "Earlier", ["/x/y"]), (31, nil, ["/a/b/k"])]), ownPID: 99))
        #expect(open.holders(under: "/a/b").isEmpty, "the earlier process's name does not carry over")
        #expect(open.anyOpen(under: "/a/b"), "the file still counts as open")
    }

    @Test func theReasonNamesTheHolders() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file(".tool/cache/a.bin", bytes: 2_000_000, modified: daysAgo(10))
        let held = box.root.appending(path: ".tool/cache/a.bin").path(percentEncoded: false)
        let context = ScanContext(home: box.root, now: .now, openFiles: OpenFiles.parse(Self.output([(40, "sourcekit-lsp", [held])]), ownPID: 99),
                                  runningBundleIDs: [], installedBundleIDs: [])
        let row = try #require(GeneralCacheScanner.scan(context).first { $0.id == "general." + PathKey.fold(".tool/cache") })
        #expect(row.verdict.reason == Evidence.inUseReason)
        #expect(row.holders == ["sourcekit-lsp"])
        #expect(row.reasonText == "sourcekit-lsp이(가) 파일을 열고 있습니다.")
    }

    @Test func noHolderNamesKeepsTheOldText() {
        var row = CleanupCandidate(id: "x", name: "x", detail: "", symbol: "doc", bytes: 1, evidence: Evidence(verified: true, inUse: true, regenerable: true))
        #expect(row.reasonText == Evidence.inUseReason)
        row.holders = ["Editor"]
        #expect(row.reasonText == "Editor이(가) 파일을 열고 있습니다.")
        let idle = CleanupCandidate(id: "y", name: "y", detail: "", symbol: "doc", bytes: 1, evidence: Evidence(verified: true, inUse: false, regenerable: true))
        var named = idle
        named.holders = ["Editor"]
        #expect(named.reasonText == idle.verdict.reason, "names only replace the in-use reason")
    }

    @MainActor @Test func holdersDoNotChangeTheJudgement() {
        let row = CleanupCandidate(id: "x", name: "x", detail: "", symbol: "doc", bytes: 1, evidence: Evidence(verified: true, inUse: false, regenerable: true),
                                   targets: [CleanupTarget(path: URL(fileURLWithPath: "/nonexistent/a"), root: URL(fileURLWithPath: "/nonexistent"), identity: nil, action: .removeItem)])
        var named = row
        named.holders = ["Editor", "Indexer"]
        #expect(CleanupRunner.sameJudgement(named, row))
        #expect(named.verdict == row.verdict)
        #expect(named.with(evidence: named.evidence, aiEvidence: nil).holders == ["Editor", "Indexer"], "kept across a new verdict")
    }
}
