import Darwin
import Foundation

/// What a person's rule may name, checked twice: its shape when it is stored, and whether it may act each time a scan,
/// the executor's allowed roots or a deletion reads it. A rules file written by an older Macbak, or edited by hand, can
/// hold anything; nothing in it acts unless it passes here.
enum RulePath {
    /// A relative path of plain folder names: not empty, not absolute, no empty, `.` or `..` component, no trailing `/`.
    /// Existence is not asked: a rule is stored as the person approved it.
    static func isWellFormed(_ relative: String) -> Bool {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasSuffix("/") else { return false }
        return relative.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { $0 != "" && $0 != "." && $0 != ".." }
    }

    /// Whether a stored rule may act now: well formed, and every component below the home a real folder on the home's
    /// volume, read with `lstat` one by one so that no link anywhere on the way passes, even one that stays inside the
    /// home. The folder must resolve to exactly the path walked, strictly below the home.
    static func isActive(_ relative: String, home: URL) -> Bool {
        guard isWellFormed(relative), let homeReal = PathGuard.realPath(home) else { return false }
        var homeInfo = stat()
        guard lstat(homeReal, &homeInfo) == 0 else { return false }
        var path = homeReal
        for part in relative.split(separator: "/") {
            path += "/" + part
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_dev == homeInfo.st_dev else { return false }
        }
        guard let real = PathGuard.realPath(URL(fileURLWithPath: path)) else { return false }
        return real == path && real.hasPrefix(homeReal + "/")
    }
}

/// Whether a folder belongs to a git work tree: inside one (a `.git` file or folder in it or in a parent below the home)
/// or holding one (a `.git` anywhere below it). A rule hands a whole folder to a tick, so a person's source would go with
/// it either way.
/// - Note: The home's own `.git` (a dotfiles repository) does not count; it would make every folder a work tree.
enum GitBoundary {
    enum State: Sendable, Equatable {
        case clear
        case workTree
        /// The walk below could not finish or read everything: treated as a work tree by every caller.
        case unknown
    }

    static func state(of folder: URL, home: URL, budget: Duration = .seconds(5)) -> State {
        guard let homeReal = PathGuard.realPath(home), let real = PathGuard.realPath(folder),
              real.hasPrefix(homeReal + "/") else { return .unknown }
        if SpaceMap.isInMediaStore(real) { return .unknown }
        var path = real
        while path.count > homeReal.count, path.hasPrefix(homeReal + "/") {
            if hasGit(path) { return .workTree }
            path = (path as NSString).deletingLastPathComponent
        }
        // A file holds nothing; only its parents count (and its own name, a work tree's `.git` file).
        var info = stat()
        guard lstat(real, &info) == 0 else { return .unknown }
        if info.st_mode & S_IFMT != S_IFDIR { return (real as NSString).lastPathComponent.lowercased() == ".git" ? .workTree : .clear }
        return holdsGit(URL(fileURLWithPath: real), budget: budget)
    }

    /// A walk below the folder that stops at the first `.git` (any case), never follows links and counts an unreadable
    /// item, one that is not its to open or the budget running out as unknown.
    private static func holdsGit(_ folder: URL, budget: Duration) -> State {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: budget)
        var failed = false
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [],
                                                          errorHandler: { _, _ in failed = true; return false }) else { return .unknown }
        var found: State?
        walker.forEachItem { item in
            // The Music and TV apps' stores are not looked into: stopped before the walk lists one.
            if clock.now >= deadline || SpaceMap.isMediaStore(item) {
                found = .unknown
            } else if item.lastPathComponent.lowercased() == ".git" {
                found = .workTree
            }
            return found == nil
        }
        return found ?? (failed ? .unknown : .clear)
    }

    static let workTreeReason = "git 작업 트리 안에 있거나 품고 있어 지우지 않습니다"
    static let unknownReason = "git 작업 트리인지 확인하지 못해 지우지 않습니다"

    /// Why a folder may not go as part of a person's rule, or nil when it is clear.
    static func refusal(_ folder: URL, home: URL) -> String? {
        switch state(of: folder, home: home) {
        case .clear: nil
        case .workTree: workTreeReason
        case .unknown: unknownReason
        }
    }

    private static func hasGit(_ path: String) -> Bool {
        var info = stat()
        return lstat(path + "/.git", &info) == 0
    }
}

/// The Cache Directory Tagging Specification's mark: a `CACHEDIR.TAG` file a tool puts in a folder it can make again
/// (SwiftPM, Cargo, uv and others). It names the file format, not who wrote it, so it is evidence shown to a person and
/// one proof among others, never a verdict by itself.
enum CacheTag {
    static let signature = Data("Signature: 8a477f597d28d172789f06886806bc55".utf8)

    /// A regular file (not a link) whose first bytes are the specification's signature.
    static func isTagged(_ folder: URL) -> Bool {
        let path = folder.appending(path: "CACHEDIR.TAG").path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: signature.count)) == signature
    }

    /// Direct children a tool tags for the whole output: SwiftPM's `index-build`, inside a `.build` only. Any other
    /// child's tag speaks for that child only, not for the folders beside it.
    static let outputChildren: Set<String> = ["index-build"]

    /// The folder, or one of its known direct children (`outputChildren`), carries the mark.
    static func marks(_ folder: URL) -> Bool {
        isTagged(folder) || folder.lastPathComponent == ".build" && outputChildren.contains { name in
            let child = folder.appending(path: name)
            return (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true && isTagged(child)
        }
    }

    /// Words a secret's file is named by, checked only on the kinds of files secrets are written in: a build output is
    /// full of generated files named after types (`NSPersistentHistoryToken.h-2UH4…`, `NSURLCredentialStorage.h-…` in a
    /// module cache, measured 2026-12-10), which are not secrets.
    static let secretWords = ["credentials", "token", "secret", "password", "passwd", "apikey", "api-key", "api_key", "private-key", "private_key"]
    static let secretFileExtensions: Set<String> = ["", "json", "txt", "yaml", "yml", "ini", "conf", "cfg", "toml", "properties", "env"]

    /// A file a key or a secret usually lives in, which the deep alarm names do not all catch: a `.env` file, PEM,
    /// PKCS#12 and plain `.key` files (a Keynote `.key` is a folder, so not this), and a data or settings file named
    /// with a secret's word (`aws-credentials.json`, `api-token`). A generated `NSURLCredentialStorage.h-…` in a module
    /// cache holds "credentials" in its name too (measured 2026-12-10), so the words count on those kinds of file only.
    @Sendable static func isSecretFile(_ url: URL, isFolder: Bool) -> Bool {
        guard !isFolder else { return false }
        let name = url.lastPathComponent.lowercased()
        if name.hasPrefix(".env") || [".pem", ".p12", ".pfx", ".key"].contains(where: name.hasSuffix) { return true }
        return secretWords.contains(where: name.contains) && secretFileExtensions.contains((name as NSString).pathExtension)
    }
}
