import Foundation
import Testing
@testable import Macbak

/// `CACHEDIR.TAG` (the Cache Directory Tagging Specification) is shown as evidence, and lets a git-ignored build output
/// its tool tags pass names that only look like a person's files. It never changes a general row's verdict, and keys,
/// recent use and open files still keep an output.
@Suite(.timeLimit(.minutes(1))) struct CacheTagTests {
    static let tag = Data("Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag.\n".utf8)

    private static func git(_ arguments: [String], in folder: URL) throws {
        let options = ["-C", folder.path(percentEncoded: false), "-c", "core.hooksPath=/dev/null", "-c", "init.defaultBranch=main"]
        let output = Command.run("/usr/bin/git", options + arguments, timeout: .seconds(30))
        try #require(output?.status == 0, "git \(arguments.joined(separator: " "))")
    }

    enum Tool { case swiftPM, gradle }

    /// A project output git ignores, holding a README and a `build.db`: SwiftPM's `pkg/.build` beside `Package.swift`,
    /// or Gradle's `app/build` beside `build.gradle`. `tagAt` is where a `CACHEDIR.TAG` goes, relative to the output.
    static func output(_ box: Sandbox, _ tool: Tool, tagAt: String?, extra: [String] = [], modified: Date = daysAgo(30)) throws -> URL {
        let (project, name, marker) = tool == .swiftPM ? ("pkg", ".build", "Package.swift") : ("app", "build", "build.gradle")
        try box.file(project + "/" + marker, bytes: 10)
        try Data((name + "/\n").utf8).write(to: box.root.appending(path: project + "/.gitignore"))
        for file in ["index-build/build.db", "index-build/checkouts/dep/README.md", "index-build/debug/out.o"] + extra {
            try box.file(project + "/" + name + "/" + file, bytes: 400_000, modified: modified)
        }
        if let tagAt {
            let url = box.root.appending(path: project + "/" + name + "/" + tagAt + "CACHEDIR.TAG")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try tag.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path(percentEncoded: false))
        }
        try git(["init", "-q"], in: box.root.appending(path: project))
        return box.root.appending(path: project + "/" + name)
    }

    static func judge(_ box: Sandbox, _ folder: URL, project: URL? = nil) -> String? {
        let grant = TargetGrant(kind: .projectArtifact(project: project ?? folder.deletingLastPathComponent()), path: folder)
        return TargetGrant.evaluate(grant, .init(now: .now, ages: CleanupAges(), open: OpenFiles.parse(lsofOutput([])), borrowers: [],
                                                 reprove: false, home: box.root)).refusal
    }

    @Test func aValidTagIsRecognised() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.folder("c")
        try Self.tag.write(to: box.root.appending(path: "c/CACHEDIR.TAG"))
        #expect(CacheTag.isTagged(box.root.appending(path: "c")))
        #expect(CacheTag.marks(box.root.appending(path: "c")))
    }

    @Test func aWrongSignatureOrLinkIsIgnored() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.folder("wrong")
        try Data("Signature: 0000000000000000000000000000000\n".utf8).write(to: box.root.appending(path: "wrong/CACHEDIR.TAG"))
        #expect(!CacheTag.isTagged(box.root.appending(path: "wrong")))
        try box.folder("real")
        try Self.tag.write(to: box.root.appending(path: "real/CACHEDIR.TAG"))
        try box.folder("linked")
        _ = try box.link("linked/CACHEDIR.TAG", to: box.root.appending(path: "real/CACHEDIR.TAG"))
        #expect(!CacheTag.isTagged(box.root.appending(path: "linked")), "a link is not the tool's own mark")
        try box.folder("dir/CACHEDIR.TAG")
        #expect(!CacheTag.isTagged(box.root.appending(path: "dir")))
    }

    @Test func aTaggedBuildOutputIsNoLongerUserData() throws {
        let untagged = try Sandbox()
        defer { untagged.remove() }
        #expect(Self.judge(untagged, try Self.output(untagged, .gradle, tagAt: nil)) != nil, "names alone keep an untagged output")
        let tagged = try Sandbox()
        defer { tagged.remove() }
        #expect(Self.judge(tagged, try Self.output(tagged, .gradle, tagAt: "")) == nil)
    }

    /// Older SwiftPM wrote no tag; its `.build` beside a `Package.swift`, git-ignored, is still its own output. A
    /// package's sources named like secrets (`TokenProvider.swift`) do not keep it.
    @Test func anUntaggedSwiftPMBuildFolderPassesItsOwnNames() throws {
        let box = try Sandbox()
        defer { box.remove() }
        #expect(Self.judge(box, try Self.output(box, .swiftPM, tagAt: nil, extra: [
            "build.db", "index-build/checkouts/dep/Sources/TokenProvider.swift",
            // Generated files named after types, as a module cache holds them (measured on this Mac).
            "index-build/ModuleCache/NSPersistentHistoryToken.h-2UH4NRWNNEQ5R", "index-build/ModuleCache/NSURLCredentialStorage.h-2MR0J0CEHKWK2",
            "index-build/debug/TokenStore.pcm", "index-build/debug/SecretBox.o",
        ])) == nil)
    }

    /// A `.build` deeper in a package's repository, with no manifest beside it, is not SwiftPM's own build folder.
    @Test func anUntaggedBuildFolderAwayFromItsManifestKeepsItsKeep() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("pkg/Package.swift", bytes: 10)
        try Data("tools/.build/\n".utf8).write(to: box.root.appending(path: "pkg/.gitignore"))
        for file in ["build.db", "notes/README.md"] { try box.file("pkg/tools/.build/" + file, bytes: 400_000, modified: daysAgo(30)) }
        try Self.git(["init", "-q"], in: box.root.appending(path: "pkg"))
        let grant = TargetGrant(kind: .projectArtifact(project: box.root.appending(path: "pkg")), path: box.root.appending(path: "pkg/tools/.build"))
        let refusal = TargetGrant.evaluate(grant, .init(now: .now, ages: CleanupAges(), open: OpenFiles.parse(lsofOutput([])), borrowers: [],
                                                        reprove: false, home: box.root)).refusal
        #expect(refusal != nil)
    }

    /// SwiftPM tags `index-build` inside `.build`; the walk finds `.build`. That child's tag counts for a `.build` only,
    /// and no other child's tag speaks for the folders beside it.
    @Test func aTaggedChildCountsForItsBuildOutput() throws {
        // A `.build` with no manifest beside it (the package's root holds it), so only the child's tag can pass it.
        let swift = try Sandbox()
        defer { swift.remove() }
        try swift.file("pkg/Package.swift", bytes: 10)
        try Data("tools/.build/\n".utf8).write(to: swift.root.appending(path: "pkg/.gitignore"))
        for file in ["build.db", "index-build/checkouts/dep/README.md"] { try swift.file("pkg/tools/.build/" + file, bytes: 400_000, modified: daysAgo(30)) }
        let tag = swift.root.appending(path: "pkg/tools/.build/index-build/CACHEDIR.TAG")
        try Self.tag.write(to: tag)
        try FileManager.default.setAttributes([.modificationDate: daysAgo(30)], ofItemAtPath: tag.path(percentEncoded: false))
        try Self.git(["init", "-q"], in: swift.root.appending(path: "pkg"))
        #expect(Self.judge(swift, swift.root.appending(path: "pkg/tools/.build"), project: swift.root.appending(path: "pkg")) == nil)

        let gradle = try Sandbox()
        defer { gradle.remove() }
        #expect(Self.judge(gradle, try Self.output(gradle, .gradle, tagAt: "index-build/")) != nil, "the SwiftPM child name means nothing for Gradle")
        let other = try Sandbox()
        defer { other.remove() }
        #expect(Self.judge(other, try Self.output(other, .gradle, tagAt: "kotlin/")) != nil, "a child a tool does not tag for the whole output speaks for itself")
    }

    /// A folder named `Package.swift` is not a manifest.
    @Test func aManifestMustBeAFile() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.folder("pkg/Package.swift")
        try box.file("pkg/Package.resolved", bytes: 10)
        try Data(".build/\n".utf8).write(to: box.root.appending(path: "pkg/.gitignore"))
        for file in ["build.db", "notes/README.md"] { try box.file("pkg/.build/" + file, bytes: 400_000, modified: daysAgo(30)) }
        try Self.git(["init", "-q"], in: box.root.appending(path: "pkg"))
        #expect(Self.judge(box, box.root.appending(path: "pkg/.build"), project: box.root.appending(path: "pkg")) != nil)
    }

    /// The first keep reason (a README) can hide a secret: a passed output is walked again for key and secret files.
    @Test func aHiddenSecretKeepsAPassedOutput() throws {
        for (tool, secret) in [(Tool.gradle, "index-build/credentials.json"), (.swiftPM, "index-build/server.key"), (.swiftPM, "debug/.env.local"),
                               (.gradle, "index-build/api-token.json"), (.gradle, "index-build/aws-credentials.json")] {
            let box = try Sandbox()
            defer { box.remove() }
            let refusal = Self.judge(box, try Self.output(box, tool, tagAt: "", extra: [secret]))
            #expect(refusal?.contains((secret as NSString).lastPathComponent) == true, "\(secret): \(refusal ?? "nil")")
        }
    }

    @Test func keysAndRecentUseStillKeepATaggedOutput() throws {
        for tool in [Tool.gradle, .swiftPM] {
            let key = try Sandbox()
            defer { key.remove() }
            #expect(Self.judge(key, try Self.output(key, tool, tagAt: "", extra: ["index-build/id_ed25519"]))?.contains("id_ed25519") == true)
            let recent = try Sandbox()
            defer { recent.remove() }
            #expect(Self.judge(recent, try Self.output(recent, tool, tagAt: "", modified: .now)) == "최근에 썼습니다.")
        }
    }

    @Test func aTagDoesNotChangeGeneralRows() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file(".tool/data/README.md", bytes: 1_500_000, modified: daysAgo(10))
        try box.file(".tool/data/store.bin", bytes: 1_500_000, modified: daysAgo(10))
        let before = try #require(UserRulesTests.rows(box)[UserRulesTests.id(".tool/data")])
        try Self.tag.write(to: box.root.appending(path: ".tool/data/CACHEDIR.TAG"))
        let after = try #require(UserRulesTests.rows(box)[UserRulesTests.id(".tool/data")])
        #expect(after.verdict == before.verdict && after.verdict.status == .protected)
        #expect(after.detail.contains("도구가 캐시로 표시함") && !before.detail.contains("도구가 캐시로 표시함"))
    }
}
