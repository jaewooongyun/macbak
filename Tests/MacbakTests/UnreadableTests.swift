import Foundation
import Testing
@testable import Macbak

/// A folder macOS refuses to list holds unknown things, not nothing: the general scan records it apart from empty and
/// missing folders, once, and the disk screen says so.
@Suite(.timeLimit(.minutes(1))) struct UnreadableTests {
    /// A dot folder the `.[!.]*/*` pattern lists, made unreadable; permissions are put back before the sandbox goes.
    static func locked(_ box: Sandbox, _ relative: String) throws -> URL {
        try box.file(relative + "/inside/x", bytes: 10)
        let url = box.root.appending(path: relative)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }

    static func unlock(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test func theFixtureReallyDeniesListing() throws {
        let box = try Sandbox()
        let url = try Self.locked(box, ".tool")
        defer { Self.unlock(url); box.remove() }
        var denied = false
        do { _ = try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)) } catch {
            denied = GeneralCacheScanner.isDenial(error)
        }
        #expect(denied, "this account can list a 000 folder: the other cells would prove nothing")
    }

    @Test func aDeniedFolderIsRecordedAsDenied() throws {
        let box = try Sandbox()
        let url = try Self.locked(box, ".tool")
        defer { Self.unlock(url); box.remove() }
        #expect(GeneralCacheScanner.denied(home: box.root).contains(".tool"))
        #expect(!GeneralCacheScanner.classify(home: box.root).contains { $0.relative.hasPrefix(".tool/") })
        #expect(DiskScreen.denialText(GeneralCacheScanner.denied(home: box.root))?.contains("1곳") == true)
    }

    @Test func anEmptyFolderIsNotAFailure() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.folder(".empty")
        try box.folder("Library/Application Support/Nothing")
        #expect(GeneralCacheScanner.denied(home: box.root).isEmpty)
        #expect(DiskScreen.denialText([]) == nil)
    }

    @Test func aMissingPathIsNotAFailure() throws {
        let box = try Sandbox()
        defer { box.remove() }
        #expect(!FileManager.default.fileExists(atPath: box.root.appending(path: "go/pkg").path(percentEncoded: false)))
        #expect(GeneralCacheScanner.denied(home: box.root).isEmpty)
        var missing = false
        do { _ = try FileManager.default.contentsOfDirectory(atPath: box.root.appending(path: "go/pkg").path(percentEncoded: false)) } catch {
            missing = !GeneralCacheScanner.isDenial(error)
        }
        #expect(missing)
    }

    /// The scan never looks into the Trash, so a refusal there says nothing it misses.
    @Test func theTrashIsNotCounted() throws {
        let box = try Sandbox()
        let url = try Self.locked(box, ".Trash")
        defer { Self.unlock(url); box.remove() }
        #expect(GeneralCacheScanner.denied(home: box.root).isEmpty)
    }

    @MainActor @Test func theCoordinatorKeepsTheDenials() async throws {
        let box = try Sandbox()
        let url = try Self.locked(box, ".tool")
        defer { Self.unlock(url); box.remove() }
        var scanning = CleanupCoordinator.Scanning()
        scanning.context = { ages in ProjectDiscoveryTests.context(box.root, ages: ages) }
        scanning.area = { area, context in area == .general ? GeneralCacheScanner.scan(context) : [] }
        let coordinator = CleanupCoordinator(scanning: scanning, rules: UserRuleStore(home: box.root))
        await coordinator.scan()
        #expect(coordinator.readFailures == [".tool"])
    }

    @Test func aDeniedPathIsCountedOnce() throws {
        let box = try Sandbox()
        // `.cache` is listed by `.cache/*`, `.cache/huggingface/*` (through it) and `.[!.]*/*`.
        let url = try Self.locked(box, ".cache")
        defer { Self.unlock(url); box.remove() }
        let denied = GeneralCacheScanner.denied(home: box.root)
        #expect(denied.filter { $0 == ".cache" }.count == 1)
        #expect(denied == [".cache"])
    }
}
