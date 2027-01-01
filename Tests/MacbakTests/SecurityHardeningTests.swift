import Foundation
import os
import Security
import Testing
@testable import Macbak

/// What the app hands to the programs it runs and the files it writes, where the input comes from disk or other programs.
@Suite struct SecurityHardeningTests {
    // MARK: git

    @Test func gitSharedArgumentsAndEnvironment() {
        #expect(Git.options == ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"])
        let environment = Git.environment(inherited: [:])
        // Empty, not a name: the variable lists the transports allowed, and an empty list allows none.
        #expect(environment["GIT_ALLOW_PROTOCOL"] == "")
        #expect(environment["GIT_NO_LAZY_FETCH"] == "1")
        #expect(environment["GIT_OPTIONAL_LOCKS"] == "0")
        #expect(Set(environment.keys) == ["PATH", "HOME", "TMPDIR", "GIT_ALLOW_PROTOCOL", "GIT_NO_LAZY_FETCH", "GIT_OPTIONAL_LOCKS"])
        #expect(Git.environment(adding: ["GIT_ALTERNATE_OBJECT_DIRECTORIES": "/a"])["GIT_ALTERNATE_OBJECT_DIRECTORIES"] == "/a")
    }

    @Test func gitIgnoresInheritedGitVariables() {
        let environment = Git.environment(inherited: ["GIT_DIR": "/elsewhere", "GIT_CONFIG_GLOBAL": "/elsewhere/config",
                                                      "GIT_ALLOW_PROTOCOL": "file:ssh", "TMPDIR": "/tmp/mine/",
                                                      "DEVELOPER_DIR": "/Applications/Xcode-beta.app/Contents/Developer",
                                                      "XDG_CONFIG_HOME": "/Users/someone/.cfg", "GIT_CONFIG_PARAMETERS": "'core.hooksPath'='.'",
                                                      "GIT_INDEX_FILE": "/elsewhere/index", "HOME": "/Users/someone"])
        // Configuration the person's git would apply is kept, `-c` ones too: `Git.options` comes later and wins.
        #expect(environment["GIT_CONFIG_PARAMETERS"] == "'core.hooksPath'='.'")
        #expect(environment["HOME"] == "/Users/someone")
        #expect(environment["GIT_INDEX_FILE"] == nil)
        #expect(environment["GIT_DIR"] == nil)
        // Where the person's own configuration is, not another repository: kept.
        #expect(environment["GIT_CONFIG_GLOBAL"] == "/elsewhere/config")
        #expect(environment["GIT_ALLOW_PROTOCOL"] == "")
        #expect(environment["TMPDIR"] == "/tmp/mine/")
        // Where the person's own git reads its global ignore rules, so "ignored" means what it means to them.
        #expect(environment["XDG_CONFIG_HOME"] == "/Users/someone/.cfg")
        // The toolchain the developer-tools check saw, so git is the same one.
        #expect(environment["DEVELOPER_DIR"] == "/Applications/Xcode-beta.app/Contents/Developer")
    }

    @Test func gitEnvironmentRefusesEveryTransport() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let repository = box.root.appending(path: "repository").path(percentEncoded: false)
        try #require(Command.run("/usr/bin/git", ["init", "-q", repository], timeout: .seconds(30))?.status == 0)
        let listing = ["ls-remote", "file://" + repository]
        // The same command reaches the repository with the inherited environment, so a refusal below is the environment's.
        #expect(Command.run("/usr/bin/git", listing, timeout: .seconds(30))?.status == 0)
        let refused = Command.run("/usr/bin/git", Git.options + listing, timeout: .seconds(30), environment: Git.environment(),
                                  inheritsEnvironment: false)
        #expect(refused != nil && refused?.status != 0)
    }

    @Test func pristineNeedsARealGitFolder() throws {
        let f = try BrokenCheckoutTests.make()
        defer { f.box.remove() }
        let checkout = f.borrower.appending(path: "SourcePackages/checkouts/store-core")
        let git = checkout.appending(path: ".git")
        let moved = f.borrower.appending(path: "moved-git")
        #expect(PackageCheckout.isPristine(f.alarm, reprove: true))

        try FileManager.default.moveItem(at: git, to: moved)
        try FileManager.default.createSymbolicLink(at: git, withDestinationURL: moved)
        #expect(!PackageCheckout.isPristine(f.alarm, reprove: true))

        try FileManager.default.removeItem(at: git)
        try "gitdir: \(moved.path(percentEncoded: false))\n".write(to: git, atomically: true, encoding: .utf8)
        #expect(!PackageCheckout.isPristine(f.alarm, reprove: true))

        try FileManager.default.removeItem(at: git)
        #expect(!PackageCheckout.isPristine(f.alarm, reprove: true))
    }

    /// A folder is proven by every file in it, so one that is not a plain file leaves the whole folder unproven.
    @Test func pristineNeedsEveryItemToBeAPlainFile() throws {
        let f = try BrokenCheckoutTests.make()
        defer { f.box.remove() }
        let folder = f.document.deletingLastPathComponent()
        #expect(PackageCheckout.isPristine(folder, reprove: true))
        // Several, so some come after the committed file in whatever order the folder is read.
        for name in ["a", "g", "m", "z"] {
            try FileManager.default.createSymbolicLink(at: folder.appending(path: name), withDestinationURL: f.document)
        }
        #expect(!PackageCheckout.isPristine(folder, reprove: true))
    }

    @Test func ignoredFolderNameStartingWithColonIsLiteral() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let project = try box.folder("project")
        try #require(Command.run("/usr/bin/git", ["init", "-q", project.path(percentEncoded: false)], timeout: .seconds(30))?.status == 0)
        try "build/\n".write(to: project.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        let build = try box.folder("project/build")
        let colon = try box.folder("project/:build")
        #expect(Git.isIgnored(build, project: project) == true)
        // Read as pathspec magic, ":build" would be "build" and come back ignored.
        #expect(Git.isIgnored(colon, project: project) == false)
    }

    // MARK: Clean-up log

    @Test func auditRefusesALinkedLog() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let elsewhere = try box.file("elsewhere.txt")
        try box.folder("log")
        let audit = CleanupAudit(url: try box.link("log/cleanup-log.jsonl", to: elsewhere))
        #expect(throws: (any Error).self) { try audit.append(["event": "start"]) }
        #expect(try Data(contentsOf: elsewhere) == Data(repeating: 1, count: 16))
    }

    @Test func auditRefusesADanglingLink() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let missing = box.root.appending(path: "would-be-created.txt")
        try box.folder("log")
        let audit = CleanupAudit(url: try box.link("log/cleanup-log.jsonl", to: missing))
        #expect(throws: (any Error).self) { try audit.append(["event": "start"]) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func auditRefusesANonRegularLog() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let log = box.root.appending(path: "cleanup-log.jsonl")
        try #require(mkfifo(log.path, 0o600) == 0)
        #expect(throws: (any Error).self) { try CleanupAudit(url: log).append(["event": "start"]) }
    }

    /// A write cut off inside a character (a full disk) leaves broken UTF-8: the next record still goes on a line of its
    /// own and parses, and later runs are not locked out.
    @Test func auditRecoversFromABrokenTail() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let url = box.root.appending(path: "cleanup-log.jsonl")
        try Data([0x7B, 0x22, 0xEC, 0x95]).write(to: url)
        let audit = CleanupAudit(url: url, keep: 2, trimAt: 3)
        for event in ["start", "end", "start", "end"] { try audit.append(["event": event]) }
        let last = try #require(String(decoding: try Data(contentsOf: url), as: UTF8.self).split(separator: "\n").last)
        #expect(String(last) == #"{"event":"end"}"#)
    }

    /// A log that ends without a newline (a write cut off between characters) gets one first, so the start record is a
    /// line of its own that parses.
    @Test func auditStartsALineOfItsOwn() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let url = box.root.appending(path: "cleanup-log.jsonl")
        try Data(#"{"event":"item","na"#.utf8).write(to: url)
        try CleanupAudit(url: url).append(["event": "start"])
        let last = try #require(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").last)
        #expect(String(last) == #"{"event":"start"}"#)
    }

    @Test func auditTrimsPastTheLimit() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let url = box.root.appending(path: "log/cleanup-log.jsonl")
        let audit = CleanupAudit(url: url, keep: 2, trimAt: 3)
        for index in 1...4 { try audit.append(["n": "\(index)"]) }
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines == [#"{"n":"3"}"#, #"{"n":"4"}"#])
        var info = stat()
        #expect(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG)
    }

    // MARK: AI usage programs

    @Test func usageSkipsAnUnverifiedProgram() throws {
        let refused = try usageScript(claudeLike)
        let accepted = try usageScript(claudeLike)
        defer { [refused, accepted].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        let realAccepted = try #require(PathGuard.realPath(URL(fileURLWithPath: accepted)))
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let source = UsageSource(account: "T", dialect: .sdkControl, executables: [refused, accepted], team: "TEAM")
        let reading = UsageReader.read(source) { path, team in
            asked.withLock { $0.append(path) }
            return path == realAccepted && team == "TEAM"
        }
        guard case .windows = reading else { Issue.record("the accepted program was not read"); return }
        #expect(asked.withLock { $0 }.count == 2)
    }

    @Test func usageRunsTheVerifiedRealPath() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "usage-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let marker = folder.appending(path: "ran-as").path
        let program = try usageScript("echo \"$0\" > '\(marker)'\n" + claudeLike)
        defer { try? FileManager.default.removeItem(atPath: program) }
        let link = folder.appending(path: "claude")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: program))
        let real = try #require(PathGuard.realPath(URL(fileURLWithPath: program)))
        let checked = OSAllocatedUnfairLock(initialState: [String]())
        let source = UsageSource(account: "T", dialect: .sdkControl, executables: [link.path], team: "TEAM")

        guard case .windows = UsageReader.read(source, verify: { path, _ in checked.withLock { $0.append(path) }; return true })
        else { Issue.record("not read"); return }
        #expect(checked.withLock { $0 } == [real])
        // Ran as the checked file itself, not through the link (Foundation may drop the "/private" of "/private/var", a
        // system link nobody but root can change, so the two are compared by their real paths).
        let ranAs = try #require(try? String(contentsOfFile: marker, encoding: .utf8)).trimmingCharacters(in: .newlines)
        #expect(!ranAs.hasPrefix(folder.path) && !ranAs.hasPrefix(PathGuard.realPath(folder) ?? folder.path))
        #expect(PathGuard.realPath(URL(fileURLWithPath: ranAs)) == real)
    }

    @Test func usageWithNoVerifiedProgramIsUnreadable() throws {
        let program = try usageScript(claudeLike)
        defer { try? FileManager.default.removeItem(atPath: program) }
        let source = UsageSource(account: "T", dialect: .sdkControl, executables: [program], team: "TEAM")
        #expect(UsageReader.read(source) { _, _ in false } == .unreadable)
        // The real check refuses a script: it carries no signature.
        #expect(UsageReader.read(source) == .unreadable)
    }

    @Test func realVerifierRefusesAWrongTeam() throws {
        // Apple's own programs are signed, but by no developer team.
        #expect(!CodeSignature.isSigned("/bin/ls", team: "Q6L2SF6YDW"))
        let program = try usageScript("exit 0\n")
        defer { try? FileManager.default.removeItem(atPath: program) }
        #expect(!CodeSignature.isSigned(program, team: "Q6L2SF6YDW"))
    }

    /// Claude Code's own program on this Mac: `/opt/homebrew/bin/claude`, when its signature names Anthropic's team (read
    /// without validating). A wrapper script or a local rebuild leaves the positive sample off rather than failing it.
    static let installedClaude: String? = {
        guard let real = PathGuard.realPath(URL(fileURLWithPath: "/opt/homebrew/bin/claude")) else { return nil }
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: real) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String == "Q6L2SF6YDW" else { return nil }
        return real
    }()

    /// The positive sample: a vendor program on this Mac passes with its own team and fails with another's.
    @Test(.enabled(if: SecurityHardeningTests.installedClaude != nil))
    func realVerifierAcceptsTheVendorTeam() throws {
        let claude = try #require(Self.installedClaude)
        #expect(CodeSignature.isSigned(claude, team: "Q6L2SF6YDW"))
        #expect(!CodeSignature.isSigned(claude, team: "2DC432GLL2"))
    }

    /// The same for the GPT CLI's own program, so a mistyped team ID in the catalog cannot pass unnoticed on a Mac that has it.
    @Test(.enabled(if: SecurityHardeningTests.installedCodex != nil))
    func realVerifierAcceptsTheGPTCLI() throws {
        let codex = try #require(Self.installedCodex)
        #expect(CodeSignature.isSigned(codex, team: try #require(AITool.codex.usage?.team)))
    }

    /// The first catalog candidate for the GPT CLI whose signature names OpenAI's team (read without validating).
    static let installedCodex: String? = AITool.codex.usage?.executables.lazy.compactMap { path -> String? in
        var code: SecStaticCode?
        var info: CFDictionary?
        guard FileManager.default.isExecutableFile(atPath: path), let real = PathGuard.realPath(URL(fileURLWithPath: path)),
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: real) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String == "2DC432GLL2" else { return nil }
        return real
    }.first

    @Test func codexRunsWithHooksOff() {
        #expect(UsageSource.Dialect.appServer.arguments == ["app-server", "-c", "features.hooks=false"])
        #expect(AITool.codex.usage?.team == "2DC432GLL2")
        #expect(AITool.claudeCode.usage?.team == "Q6L2SF6YDW")
        #expect(AITool.codex.usage?.executables.allSatisfy { !$0.hasSuffix("/bin/codex") || !$0.contains(".app/") } == true)
    }
}
