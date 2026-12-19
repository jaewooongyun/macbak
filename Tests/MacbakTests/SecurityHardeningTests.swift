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
}
