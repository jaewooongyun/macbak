import AppKit
import Darwin
import Foundation
import os

// MARK: - Draft

/// The issue being written. It lives as long as the app, so closing the sheet (or taking pictures) keeps it.
///
/// Attachments are copies named `첨부 N.<ext>` in a folder of the draft's own, so a public issue never carries the
/// original file name and removing a row never touches the person's file.
@MainActor
@Observable
final class IssueDraft {
    enum Kind: String, CaseIterable, Identifiable {
        case bug, idea
        var id: Self { self }
        var title: String { self == .bug ? "버그" : "제안" }
    }

    enum Stage: Equatable {
        case form, login, posting, result(GitHubCLI.Outcome)
    }

    /// Why a file was not added.
    enum Refusal: Equatable {
        case format, count, unreadable
    }

    struct Attachment: Identifiable, Equatable {
        let id = UUID()
        /// The app's copy, or the original when it is too large to copy.
        let url: URL
        let name: String
        let bytes: Int64
        var tooLarge: Bool { bytes > IssueDraft.attachmentLimit }
        var isVideo: Bool { ["mp4", "mov", "webm"].contains(url.pathExtension.lowercased()) }
    }

    /// GitHub's limit for an image or a video on a free plan.
    nonisolated static let attachmentLimit: Int64 = 10_000_000
    nonisolated static let maxAttachments = 10
    nonisolated static let formats: Set<String> = ["png", "gif", "jpg", "jpeg", "svg", "mp4", "mov", "webm"]
    /// Draft folders are kept a day after their last change, then removed at launch.
    nonisolated static let retention: TimeInterval = 86_400

    var kind = Kind.bug
    var title = ""
    var body = ""
    var includesSystemInfo = true
    var stage = Stage.form
    private(set) var attachments: [Attachment] = []
    /// `Macbak-issue-<bundle id>` in the temporary folder: the verify copy and the person's app never share it.
    let root: URL
    private(set) var folder: URL
    private var counter = 0

    static var defaultRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Macbak-issue-\(Bundle.main.bundleIdentifier ?? "Macbak")")
    }

    init(root: URL = IssueDraft.defaultRoot) {
        self.root = root
        folder = root.appendingPathComponent(UUID().uuidString)
    }

    /// The issue text: the kind, the description and, if kept on, the system line. Nothing else about the Mac.
    var text: String {
        var parts = ["종류: \(kind.title)", body.trimmingCharacters(in: .whitespacesAndNewlines)]
        if includesSystemInfo { parts.append(SystemInfo.line) }
        return parts.joined(separator: "\n\n")
    }

    var canPost: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty && !attachments.contains(where: \.tooLarge)
    }

    func add(_ url: URL) -> Refusal? {
        // A link is judged and copied as the file it points to: copied as itself, its size and kind said nothing about
        // what gh would upload.
        let url = url.resolvingSymlinksInPath()
        let ext = url.pathExtension.lowercased()
        guard Self.formats.contains(ext) else { return .format }
        guard attachments.count < Self.maxAttachments else { return .count }
        // A regular file only: a folder named like a picture would be copied whole, past the size limit.
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values?.isRegularFile == true, let size = values?.fileSize else { return .unreadable }
        counter += 1
        let name = "첨부 \(counter).\(ext)"
        let bytes = Int64(size)
        guard bytes <= Self.attachmentLimit else {
            // Shown so it can be removed; never copied, and posting stays off while it is there.
            attachments.append(Attachment(url: url, name: name, bytes: bytes))
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: url, to: copy)
            attachments.append(Attachment(url: copy, name: name, bytes: bytes))
            touch()
            return nil
        } catch {
            return .unreadable
        }
    }

    /// Adds a file the app made in the draft folder (a picture or a recording), under the next attachment name. Past
    /// the count, or when it cannot be moved there, the file is removed instead.
    @discardableResult
    func adopt(_ file: URL) -> Refusal? {
        guard attachments.count < Self.maxAttachments else {
            try? FileManager.default.removeItem(at: file)
            return .count
        }
        // The name is used up either way, so a failed one is never asked for again.
        counter += 1
        let name = "첨부 \(counter).\(file.pathExtension.lowercased())"
        let target = folder.appendingPathComponent(name)
        // A file that did not arrive is refused, not listed as one gh cannot find. Only what this call moved is removed.
        guard (try? FileManager.default.moveItem(at: file, to: target)) != nil else {
            try? FileManager.default.removeItem(at: file)
            return .unreadable
        }
        guard let size = (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
            try? FileManager.default.removeItem(at: target)
            return .unreadable
        }
        attachments.append(Attachment(url: target, name: name, bytes: Int64(size)))
        touch()
        return nil
    }

    /// Where the app writes a new picture or recording before adopting it.
    func newFileURL(extension ext: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("새 파일 \(UUID().uuidString).\(ext)")
    }

    /// Removes a row and the app's copy. Not while posting: gh may still be reading it.
    func remove(_ id: Attachment.ID) {
        guard stage != .posting, let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        let attachment = attachments.remove(at: index)
        if attachment.url.path.hasPrefix(folder.path) { try? FileManager.default.removeItem(at: attachment.url) }
    }

    /// Starts a new draft. `keepingFiles` leaves the copies for Finder (an issue whose attachments only partly went up).
    func clear(keepingFiles: Bool = false) {
        if !keepingFiles { try? FileManager.default.removeItem(at: folder) }
        kind = .bug
        title = ""
        body = ""
        includesSystemInfo = true
        stage = .form
        attachments = []
        counter = 0
        folder = root.appendingPathComponent(UUID().uuidString)
    }

    /// Marks the draft folder as just used: copies added, or handed to Finder for the browser.
    func touch() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let marker = folder.appendingPathComponent(".touched")
        if !FileManager.default.createFile(atPath: marker.path, contents: nil) {
            try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: marker.path)
        }
    }

    /// Removes draft folders under `root` not touched for a day, except `keeping` (the draft open now). Only what the app
    /// makes there goes: a real folder named by a UUID, under a root that is a real folder of this user's. A root that is a
    /// link or someone else's is left alone, so nothing it points to is listed or removed.
    nonisolated static func removeExpired(in root: URL, keeping: URL, now: Date = .now) {
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return }
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.standardizedFileURL.path != keeping.standardizedFileURL.path {
            guard UUID(uuidString: folder.lastPathComponent) != nil, lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR
            else { continue }
            let marker = folder.appendingPathComponent(".touched")
            let touched = (try? FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date)
                ?? (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(touched) > retention { try? FileManager.default.removeItem(at: folder) }
        }
    }

    // MARK: Posting

    enum PostResult: Equatable {
        case done(GitHubCLI.Outcome)
        /// gh's account is not the one the sheet showed: nothing was posted.
        case accountChanged(GitHubCLI.Account)
    }

    /// Posts with gh as `shown`, reading the account again first. The two gh calls each read the stored active account,
    /// so a switch made elsewhere in the moment between them goes unnoticed; that window is accepted as it is.
    func post(with gh: GitHubCLI, as shown: String) async -> PostResult {
        stage = .posting
        let title = title, text = text, files = attachments.map(\.url)
        let result: PostResult = await Task.detached {
            let account = gh.account()
            guard account == .signedIn(shown) else { return .accountChanged(account) }
            return .done(gh.create(title: title, body: text, attachments: files))
        }.value
        switch result {
        case .done(let outcome): stage = .result(outcome)
        case .accountChanged: stage = .form
        }
        return result
    }
}

// MARK: - System line

enum SystemInfo {
    /// `Macbak 0.11.0 (16) · macOS 27.0 · Apple 칩`: the version, the system and the chip family, nothing that names
    /// the person or the Mac.
    static var line: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = os.patchVersion == 0 ? "\(os.majorVersion).\(os.minorVersion)" : "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        return "Macbak \(AppUpdater.versionText(Bundle.main.infoDictionary)) · macOS \(system) · \(isAppleChip ? "Apple 칩" : "Intel 칩")"
    }

    /// True on Apple silicon, Rosetta included.
    private static var isAppleChip: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }
}

// MARK: - gh

/// The person's GitHub CLI, used to post as the account it is signed in to.
///
/// Every run gets the inherited environment without gh's token and host variables, so an issue only ever goes up with
/// the stored login the sheet shows, to github.com. gh's own error text is never shown or kept.
struct GitHubCLI: Sendable {
    enum Account: Equatable, Sendable {
        case signedIn(String)
        case signedOut
        /// gh could not say (an old gh without `--json`, or the check failed): the browser takes over.
        case unknown
    }

    enum Outcome: Equatable, Sendable {
        case posted(URL)
        /// The issue is up but gh failed after it, most likely on an attachment.
        case partly(URL)
        /// No issue address came back; it may or may not be up.
        case unconfirmed
    }

    /// How a report goes up.
    enum Route: Equatable {
        case gh, login, browser
    }

    let path: String
    /// `owner/repo`.
    let repository: String
    let inherited: [String: String]

    init(path: String, repository: String, inherited: [String: String] = ProcessInfo.processInfo.environment) {
        self.path = path
        self.repository = repository
        self.inherited = inherited
    }

    /// gh at `MACBAK_GH`, or where Homebrew puts it.
    static func find(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let candidates = [environment["MACBAK_GH"], "/opt/homebrew/bin/gh", "/usr/local/bin/gh"].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let removedVariables: Set<String> = ["GH_HOST", "GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN",
                                                "GH_DEBUG", "GH_FORCE_TTY"]
    static let addedVariables = ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_TELEMETRY": "0", "GH_BROWSER": "/usr/bin/true"]

    /// The whole environment a gh run gets.
    static func environment(from inherited: [String: String]) -> [String: String] {
        inherited.filter { !removedVariables.contains($0.key) }.merging(addedVariables) { $1 }
    }

    /// Always with the host, so `GH_HOST` or a gh default could not point it elsewhere.
    var repositoryArgument: String { "github.com/\(repository)" }

    private func run(_ arguments: [String], timeout: Duration, input: Data? = nil) -> Command.Output? {
        Command.run(path, arguments, timeout: timeout, environment: Self.environment(from: inherited), inheritsEnvironment: false,
                    maxBytes: 1_000_000, input: input)
    }

    // MARK: Questions

    func account() -> Account {
        guard let output = run(["auth", "status", "--json", "hosts", "--hostname", "github.com"], timeout: .seconds(15)) else { return .unknown }
        return Self.account(fromStatus: output.status, json: output.stdout)
    }

    /// The active github.com login whose state is success; signed out when there is none. gh exits 1 when signed out,
    /// so the JSON decides, and output that is not that JSON means an old gh.
    static func account(fromStatus status: Int32, json: Data) -> Account {
        struct Status: Decodable {
            struct Entry: Decodable {
                let state: String?
                let active: Bool?
                let login: String?
            }
            let hosts: [String: [Entry]]
        }
        guard let decoded = try? JSONDecoder().decode(Status.self, from: json) else { return .unknown }
        let entry = decoded.hosts["github.com"]?.first { $0.active == true && $0.state == "success" }
        return entry?.login.map(Account.signedIn) ?? .signedOut
    }

    /// Whether the account may attach files: gh uploads them through the repository, which needs write access.
    func canAttach() -> Bool {
        guard let output = run(["repo", "view", repositoryArgument, "--json", "viewerPermission"], timeout: .seconds(15)),
              output.status == 0 else { return false }
        return Self.canAttach(permissionJSON: output.stdout)
    }

    static func canAttach(permissionJSON: Data) -> Bool {
        struct Permission: Decodable { let viewerPermission: String? }
        let permission = (try? JSONDecoder().decode(Permission.self, from: permissionJSON))?.viewerPermission
        return ["ADMIN", "MAINTAIN", "WRITE"].contains(permission ?? "")
    }

    /// Whether this gh can attach files at all (`--attach` came in a recent version).
    func supportsAttach() -> Bool {
        guard let output = run(["issue", "create", "--help"], timeout: .seconds(15)) else { return false }
        return String(decoding: output.stdout, as: UTF8.self).contains("--attach")
    }

    /// gh posts when it can; attachments need a gh with `--attach` and write access, or the browser takes them.
    static func route(gh: Bool, account: Account, attachments: Bool, supportsAttach: Bool, canAttach: Bool) -> Route {
        guard gh else { return .browser }
        switch account {
        case .unknown: return .browser
        case .signedOut: return .login
        case .signedIn:
            return attachments && !(supportsAttach && canAttach) ? .browser : .gh
        }
    }

    // MARK: Posting

    func create(title: String, body: String, attachments: [URL]) -> Outcome {
        let arguments = ["issue", "create", "--repo", repositoryArgument, "--title", title, "--body-file", "-"]
            + attachments.flatMap { ["--attach", $0.path] }
        let output = run(arguments, timeout: .seconds(300), input: Data(body.utf8))
        return Self.outcome(status: output?.status, stdout: output?.stdout ?? Data(), repository: repository)
    }

    /// Exit 0 with the issue address is a success; another exit with the address means the issue is up but something
    /// after it failed; no address means it cannot be told.
    static func outcome(status: Int32?, stdout: Data, repository: String) -> Outcome {
        guard let url = issueURL(in: String(decoding: stdout, as: UTF8.self), repository: repository) else { return .unconfirmed }
        return status == 0 ? .posted(url) : .partly(url)
    }

    static func issueURL(in text: String, repository: String) -> URL? {
        let prefix = NSRegularExpression.escapedPattern(for: "https://github.com/\(repository)/issues/")
        guard let regex = try? NSRegularExpression(pattern: prefix + "[0-9]+"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return URL(string: String(text[range]))
    }

    /// The account's issues on the repository, to see whether an unconfirmed one went up. By gh's account: the
    /// browser may be signed in to another.
    static func checkURL(repository: String, login: String) -> URL? {
        URL(string: "https://github.com/\(repository)/issues?q=is:issue+author:\(login)")
    }

    // MARK: Browser

    static let browserLimit = 8_000

    /// The new-issue page with the title and the text filled in. When that is too long for a link, only the title goes
    /// in and `copyText` says to put the text on the clipboard.
    static func browserURL(repository: String, title: String, body: String) -> (url: URL, copyText: Bool)? {
        func url(_ items: [URLQueryItem]) -> URL? {
            guard var components = URLComponents(string: "https://github.com/\(repository)/issues/new") else { return nil }
            components.queryItems = items
            // `+` would read as a space.
            let query = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components.percentEncodedQuery = query
            return components.url
        }
        if let full = url([URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]),
           full.absoluteString.count <= browserLimit {
            return (full, false)
        }
        return url([URLQueryItem(name: "title", value: title)]).map { ($0, true) }
    }
}

// MARK: - Login

/// `gh auth login` in the background: it prints a one-time code, the person approves it on GitHub, and gh stores the
/// login (in the keychain, for every use of gh on this Mac).
@MainActor
final class GitHubLogin {
    private var process: Process?

    /// The code in gh's output, `ABCD-1234`.
    nonisolated static func code(in text: String) -> String? {
        guard let range = text.range(of: "[A-Z0-9]{4}-[A-Z0-9]{4}", options: .regularExpression) else { return nil }
        return String(text[range])
    }

    /// Starts gh; `code` gets the code once, `end` whether the login went through. Neither is called after `cancel`.
    func start(_ gh: GitHubCLI, code: @escaping @MainActor @Sendable (String) -> Void, end: @escaping @MainActor @Sendable (Bool) -> Void) {
        cancel()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh.path)
        process.arguments = ["auth", "login", "--hostname", "github.com", "--web", "--clipboard=false", "--skip-ssh-key"]
        process.environment = GitHubCLI.environment(from: gh.inherited)
        // gh asks for Enter before opening the browser; an empty input lets it go on, and the app opens the page.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        // Read off the main thread; only the code itself hops over, once.
        let seen = OSAllocatedUnfairLock(initialState: (text: Data(), sent: false))
        let scan: @Sendable (Data) -> Void = { [weak self] chunk in
            let found: String? = seen.withLock { state in
                state.text.append(chunk)
                guard !state.sent, let found = Self.code(in: String(decoding: state.text, as: UTF8.self)) else { return nil }
                state.sent = true
                return found
            }
            if let found { Task { @MainActor [weak self] in if self?.process === process { code(found) } } }
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { scan(chunk) }
        }
        process.terminationHandler = { [weak self] finished in
            let succeeded = finished.terminationReason == .exit && finished.terminationStatus == 0
            // Not reading the rest of the pipe here: a child gh left could hold it open and keep this thread waiting.
            // gh prints the code long before it exits.
            Task { @MainActor [weak self] in
                guard let self, self.process === finished else { return }
                self.process = nil
                end(succeeded)
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            end(false)
        }
    }

    var isRunning: Bool { process?.isRunning ?? false }

    /// Stops gh: SIGTERM, then SIGKILL two seconds later if it is still there.
    func cancel() {
        guard let process else { return }
        self.process = nil
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if kill(pid, 0) == 0, process.isRunning { kill(pid, SIGKILL) }
        }
    }
}
