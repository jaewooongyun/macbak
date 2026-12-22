import Foundation
import SwiftUI

/// Updates an edition (`scripts/edition.sh`) from the releases of its private repository, with the person's own gh login:
/// asks once a day, shows a newer version, and installs it when told to. `tools/install.sh`, in the app's bundle, does the
/// downloading, the checks and the swap; this decides when.
@MainActor
@Observable
final class GitHubUpdate {
    enum Step: Equatable { case checking, downloading, waiting, installing }

    enum Prepared: Equatable, Sendable {
        /// The path of the downloaded and checked app.
        case ready(String)
        case failed(String)
    }

    /// What it does outside itself, so a test can stand in for gh, the installer and quitting.
    struct Actions {
        /// nil when this Mac has no gh.
        var latest: @Sendable (_ repository: String) async -> GitHubCLI.LatestRelease?
        var prepare: @Sendable (_ repository: String, _ tag: String) async -> Prepared
        /// Starts the script that waits for this app to end; `gaveUp` gets its reason when it stops while the app still runs.
        var swap: @MainActor (_ newApp: String, _ gaveUp: @escaping @MainActor @Sendable (String) -> Void) throws -> Void
        var quit: @MainActor () -> Void
    }

    /// Set at launch from `--update-problem <reason>`: the swap failed and the script opened this copy again. The main window
    /// clears it once it has opened Settings on the reason.
    static var launchProblem: String?

    let repository: String
    private(set) var step: Step?
    /// The tag of a release newer than this copy.
    private(set) var found: String?
    private(set) var checkedAt: Date?
    private var checkProblem: String?
    private var installProblem: String?

    /// A clean-up from a screen, and the scheduled one. Quitting in the middle of either would leave it half done.
    @ObservationIgnored var isCleaning: () -> Bool = { false }
    @ObservationIgnored var isLoopRunning: () -> Bool = { false }
    @ObservationIgnored private let version: String
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let actions: Actions
    @ObservationIgnored private var daily: Task<Void, Never>?

    private enum Keys {
        static let repository = "githubUpdate.repository"
        static let checkedAt = "githubUpdate.checkedAt"
        static let found = "githubUpdate.found"
    }

    /// - Parameters:
    ///   - version: this copy's, as people see it (`0.11.2`).
    ///   - defaults: keeps the last check and its answer; nil keeps nothing (snapshots).
    init(repository: String, version: String, defaults: UserDefaults?, actions: Actions, problem: String? = nil) {
        self.repository = repository
        self.version = version
        self.defaults = defaults
        self.actions = actions
        installProblem = problem
        // Another repository's answer says nothing about this one.
        guard let defaults, defaults.string(forKey: Keys.repository) == repository else { return }
        checkedAt = defaults.object(forKey: Keys.checkedAt) as? Date
        found = defaults.string(forKey: Keys.found).flatMap { isNewer($0) ? $0 : nil }
    }

    var newVersion: String? { found.map { String($0.dropFirst()) } }
    /// Why the last install or check failed, and what to do about it.
    var problem: String? { installProblem ?? checkProblem }
    /// Whether there is anything to show in the menu bar panel.
    var hasNews: Bool { newVersion != nil || problem != nil }

    // MARK: Checking

    /// Looks every hour whether a day has passed since the last answer, so a restart or a sleep neither skips a day nor asks
    /// twice in one. A check that got no answer does not count, so the next hour asks again.
    func start() {
        guard daily == nil else { return }
        daily = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(for: .seconds(3_600))
            }
        }
    }

    func checkIfDue(now: Date = .now) async {
        // A last check in the future is a clock that was set back.
        if let checkedAt, (0..<86_400).contains(now.timeIntervalSince(checkedAt)) { return }
        await check(asked: false, now: now)
    }

    /// - Parameter asked: the person pressed the button, so being offline is worth a word too.
    func check(asked: Bool = true, now: Date = .now) async {
        guard step == nil else { return }
        step = .checking
        let answer = await actions.latest(repository)
        step = nil
        if asked { installProblem = nil }
        switch answer {
        case .tag(let tag):
            checkProblem = nil
            found = isNewer(tag) ? tag : nil
            checkedAt = now
            defaults?.set(repository, forKey: Keys.repository)
            defaults?.set(now, forKey: Keys.checkedAt)
            defaults?.set(found, forKey: Keys.found)
        case .signedOut: checkProblem = "GitHub에 로그인되어 있지 않습니다. 터미널에서 gh auth login을 실행하십시오."
        case .notFound:
            // Withdrawn, or no longer this account's to see: the version found before cannot be offered either, nor does the
            // last check still say that this copy is the latest.
            found = nil
            checkedAt = nil
            defaults?.removeObject(forKey: Keys.found)
            defaults?.removeObject(forKey: Keys.checkedAt)
            checkProblem = "릴리스를 찾지 못했습니다. 아직 릴리스가 없거나 이 계정에 저장소를 볼 권한이 없습니다."
        case .unanswered: checkProblem = asked ? "GitHub에서 새 버전을 확인하지 못했습니다. 네트워크 연결을 확인한 뒤 다시 누르십시오." : nil
        case nil: checkProblem = "GitHub CLI(gh)를 찾지 못했습니다. brew install gh로 설치한 뒤 gh auth login을 실행하십시오."
        }
    }

    private func isNewer(_ tag: String) -> Bool {
        GitHubCLI.isVersionTag(tag) && ReleaseNotes.isOlder(version, than: String(tag.dropFirst()))
    }

    // MARK: Installing

    /// Downloads, waits for a clean-up to end, then starts the swap and quits; the script opens the new copy.
    func install() async {
        guard step == nil, let tag = found else { return }
        installProblem = nil
        step = .downloading
        switch await actions.prepare(repository, tag) {
        case .failed(let reason): stop(reason)
        case .ready(let newApp):
            step = .waiting
            while isCleaning() || isLoopRunning() { try? await Task.sleep(for: .milliseconds(500)) }
            // No `await` from the last look to the quit, so no clean-up starts in between.
            step = .installing
            do {
                try actions.swap(newApp) { [weak self] in self?.stop($0) }
                actions.quit()
            } catch {
                stop("설치를 시작하지 못했습니다. 다시 누르십시오.")
            }
        }
    }

    private func stop(_ reason: String) {
        step = nil
        installProblem = reason
    }
}

// MARK: - The real gh, installer and quit

extension GitHubUpdate.Actions {
    /// - Parameter bundle: the app to replace, which also holds the script.
    static func live(_ bundle: Bundle) -> Self {
        let app = bundle.bundlePath
        let script = bundle.resourceURL?.appendingPathComponent("install.sh").path ?? ""
        return Self(latest: { repository in
            await Task.detached {
                GitHubCLI.find().map { GitHubCLI(path: $0, repository: repository).latestRelease() }
            }.value
        }, prepare: { repository, tag in
            await Task.detached {
                // Ten minutes for the download, on a slow connection.
                let output = Command.run("/bin/bash", ["-p", script, "--prepare", repository, tag, app], timeout: .seconds(600),
                                         environment: scriptEnvironment(from: ProcessInfo.processInfo.environment, gh: GitHubCLI.find()),
                                         inheritsEnvironment: false, maxBytes: 1_000_000)
                return prepared(status: output?.status, stdout: output?.stdout ?? Data())
            }.value
        }, swap: { newApp, gaveUp in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-p", script, "--swap", newApp, app, "\(ProcessInfo.processInfo.processIdentifier)"]
            process.environment = scriptEnvironment(from: ProcessInfo.processInfo.environment, gh: nil)
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            // Only when this app did not quit: the script ends after it otherwise. A few lines, so they fit in the pipe.
            process.terminationHandler = { _ in
                let reason = lastLine(pipe.fileHandleForReading.readDataToEndOfFile()) ?? "업데이트하지 못했습니다."
                Task { @MainActor in gaveUp(reason) }
            }
            try process.run()
        }, quit: { QuitPolicy.quit() })
    }

    /// Without the variables that stand in for `open` and the folders in the script's own check. With them, or with bash's
    /// startup file and functions from the environment (`-p` ignores both), another program could have the script run its code
    /// under this app's permissions. The script says so when `gh` is nil.
    static func scriptEnvironment(from inherited: [String: String], gh: String?) -> [String: String] {
        var environment = inherited.filter { !$0.key.hasPrefix("MACBAK_") }
        environment["MACBAK_GH"] = gh
        return environment
    }

    /// The script's last line is `ready:<path>`, or the reason beside a failing exit code.
    static func prepared(status: Int32?, stdout: Data) -> GitHubUpdate.Prepared {
        let line = lastLine(stdout)
        guard status == 0, let line, line.hasPrefix("ready:/") else {
            return .failed(status == nil ? "새 버전을 받는 데 너무 오래 걸려 멈췄습니다. 다시 누르십시오."
                           : status == 0 ? "새 버전을 받지 못했습니다." : line ?? "새 버전을 받지 못했습니다.")
        }
        return .ready(String(line.dropFirst("ready:".count)))
    }

    private static func lastLine(_ data: Data) -> String? {
        String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init)
    }
}

extension GitHubUpdate {
    /// Fixed states for snapshots; nothing is asked, downloaded or quit.
    static func fixture(found: String? = nil, step: Step? = nil, problem: String? = nil) -> GitHubUpdate {
        let update = GitHubUpdate(repository: "owner/repo", version: "1.0", defaults: nil,
                                  actions: Actions(latest: { _ in .unanswered }, prepare: { _, _ in .failed("") }, swap: { _, _ in }, quit: {}),
                                  problem: problem)
        update.found = found
        update.step = step
        update.checkedAt = .now
        return update
    }
}

// MARK: - gh

extension GitHubCLI {
    enum LatestRelease: Equatable, Sendable {
        case tag(String)
        case signedOut
        /// No release yet, or a repository this account cannot see: GitHub answers both alike.
        case notFound
        case unanswered
    }

    /// `v1.2.3`, the only form a release's tag has. It goes into addresses and file names.
    static func isVersionTag(_ tag: String) -> Bool { tag.wholeMatch(of: /v[0-9]+(\.[0-9]+)*/) != nil }

    func latestRelease() -> LatestRelease {
        guard let output = run(["api", "--hostname", "github.com", "repos/\(repository)/releases/latest"], timeout: .seconds(30)) else {
            return .unanswered
        }
        return Self.latestRelease(status: output.status, json: output.stdout)
    }

    /// Measured with gh 2.106: signed out ends in 4 with nothing printed; an error from GitHub ends in 1 with its JSON, whose
    /// `status` is the code as text. A login GitHub no longer takes (401) needs the same answer as none.
    static func latestRelease(status: Int32, json: Data) -> LatestRelease {
        struct Answer: Decodable {
            let tag_name: String?
            let status: String?
        }
        let answer = try? JSONDecoder().decode(Answer.self, from: json)
        if status == 0, let tag = answer?.tag_name, isVersionTag(tag) { return .tag(tag) }
        if status == 4 || answer?.status == "401" { return .signedOut }
        return answer?.status == "404" ? .notFound : .unanswered
    }
}

// MARK: - View

/// The newer version with its button, what the install is doing now, and why the last try failed. The same in Settings and
/// in the menu bar panel.
struct GitHubUpdateRow: View {
    let update: GitHubUpdate

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let version = update.newVersion {
                HStack(spacing: 8) {
                    Text("새 버전 \(version)").monospacedDigit()
                    Spacer(minLength: 8)
                    if let installing {
                        ProgressView().controlSize(.small)
                        Text(installing).foregroundStyle(.secondary)
                    } else {
                        Button("설치") { Task { await update.install() } }
                            .disabled(update.step != nil)
                            .help("새 버전을 받아 확인한 뒤 앱을 끝내고 다시 엽니다.")
                    }
                }
            }
            if let problem = update.problem {
                Text(problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var installing: String? {
        switch update.step {
        case .downloading: "받는 중…"
        case .waiting: "정리가 끝나길 기다리는 중…"
        case .installing: "설치하는 중…"
        case .checking, nil: nil
        }
    }
}
