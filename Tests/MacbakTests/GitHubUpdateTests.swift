import Foundation
import Testing
@testable import Macbak

/// Stands in for gh, the installer and quitting, and writes down what was asked, in order.
@MainActor
private final class Outside {
    var log: [String] = []
    var answer: GitHubCLI.LatestRelease? = .tag("v2.0")
    var prepared = GitHubUpdate.Prepared.ready("/tmp/new.app")
    var swapFails = false
    var gaveUp: (@MainActor @Sendable (String) -> Void)?

    var actions: GitHubUpdate.Actions {
        GitHubUpdate.Actions(latest: { [self] repository in await ask(repository) },
                             prepare: { [self] repository, tag in await prepare(repository, tag) },
                             swap: { [self] newApp, gaveUp in
                                 log.append("swap \(newApp)")
                                 self.gaveUp = gaveUp
                                 if swapFails { throw CocoaError(.executableNotLoadable) }
                             },
                             quit: { [self] in log.append("quit") })
    }

    private func ask(_ repository: String) -> GitHubCLI.LatestRelease? {
        log.append("latest \(repository)")
        return answer
    }

    private func prepare(_ repository: String, _ tag: String) -> GitHubUpdate.Prepared {
        log.append("prepare \(repository) \(tag)")
        return prepared
    }

    func update(repository: String = "hooli/app", version: String = "1.0", defaults: UserDefaults? = nil) -> GitHubUpdate {
        GitHubUpdate(repository: repository, version: version, defaults: defaults, actions: actions)
    }
}

@MainActor
private func settle(_ done: () -> Bool) async throws {
    let deadline = Date.now.addingTimeInterval(5)
    while !done(), Date.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
}

@MainActor
@Suite struct GitHubUpdateTests {
    /// Settings of the test's own, gone when it ends.
    private func withDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let name = "github-update-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(defaults)
    }

    @Test func ghUpdateNeedsItsOwnMethodAndRepository() {
        func decide(_ info: [String: Any], at path: String = "/Applications/Hooli Macbak.app", readOnly: Bool = false) -> UpdaterAvailability {
            UpdaterAvailability.decide(bundlePath: path, info: info, readOnlyVolume: readOnly)
        }
        func isOff(_ availability: UpdaterAvailability) -> Bool { if case .off(let reason) = availability { !reason.isEmpty } else { false } }
        let edition: [String: Any] = ["MacbakUpdate": "gh", "MacbakRepository": "hooli/app"]
        #expect(decide(edition) == .gh("hooli/app"))
        // Every build names its repository; that alone is no updater. Nor is a method without one, or an unknown method.
        #expect(isOff(decide(["MacbakRepository": "hooli/app"])))
        #expect(isOff(decide(["MacbakUpdate": "gh"])))
        #expect(isOff(decide(["MacbakUpdate": "gh", "MacbakRepository": ""])))
        #expect(isOff(decide(["MacbakUpdate": "svn", "MacbakRepository": "hooli/app"])))
        // The public build, which names its repository as well, stays with Sparkle.
        #expect(decide(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "key", "MacbakRepository": "owner/repo"]) == .on)
        // The same places as Sparkle: a build folder, a disk image, a random folder.
        #expect(isOff(decide(edition, at: "/Users/someone/macbak/.build/debug")))
        #expect(isOff(decide(edition, readOnly: true)))
        #expect(isOff(decide(edition, at: "/private/var/folders/x/T/AppTranslocation/1234/d/Hooli Macbak.app")))

        // Both check buttons go through the one updater: enabled, and handed over.
        let github = GitHubUpdate.fixture()
        let updater = AppUpdater.fixture(github)
        #expect(updater.github === github)
        #expect(updater.canCheck)
        #expect(updater.disabledReason == nil)
        #expect(!AppUpdater.fixture(.fixture(step: .downloading)).canCheck)
    }

    @Test func latestReleaseIsReadFromGitHubJSON() {
        func read(_ status: Int32, _ json: String) -> GitHubCLI.LatestRelease { GitHubCLI.latestRelease(status: status, json: Data(json.utf8)) }
        #expect(read(0, #"{"url":"https://api.github.com/x","tag_name":"v0.12.0","draft":false}"#) == .tag("v0.12.0"))
        // The tag goes into an address and a file name, so only the form releases have gets through.
        for tag in ["0.12.0", "v", "v1..2", "v1.2-beta", "v1.2/../../x", "--help", "v1.2\\nv3", "v+1"] {
            #expect(read(0, #"{"tag_name":"\#(tag)"}"#) == .unanswered, "\(tag)")
        }
        #expect(read(0, "") == .unanswered)
        #expect(read(0, "[]") == .unanswered)
    }

    @Test func onlyANewerVersionIsOffered() async {
        let outside = Outside()
        let update = outside.update(version: "0.11.2")
        for (tag, offered) in [("v0.12.0", "0.12.0"), ("v0.11.10", "0.11.10"), ("v1", "1"), ("v0.11.2", nil), ("v0.11.2.0", nil), ("v0.11.1", nil), ("v0.9", nil)] {
            outside.answer = .tag(tag)
            await update.check()
            #expect(update.newVersion == offered, "\(tag)")
            #expect(update.problem == nil)
        }
        // A version taken back is no longer offered; nothing found, nothing to install.
        outside.log = []
        await update.install()
        #expect(outside.log.isEmpty)
    }

    @Test func ghProblemsAreToldApart() async {
        func read(_ status: Int32, _ json: String) -> GitHubCLI.LatestRelease { GitHubCLI.latestRelease(status: status, json: Data(json.utf8)) }
        #expect(read(4, "") == .signedOut)
        #expect(read(1, #"{"message":"Bad credentials","status":"401"}"#) == .signedOut)
        #expect(read(1, #"{"message":"Not Found","documentation_url":"https://docs.github.com","status":"404"}"#) == .notFound)
        #expect(read(1, #"{"message":"API rate limit exceeded","status":"403"}"#) == .unanswered)
        #expect(read(1, "") == .unanswered)

        let outside = Outside()
        let update = outside.update()
        await update.check()
        var said: Set<String> = []
        for answer in [nil, .signedOut, .unanswered, .notFound] as [GitHubCLI.LatestRelease?] {
            outside.answer = answer
            await update.check()
            said.insert(update.problem ?? "")
            // What was found before is still there to install, unless GitHub says there is no such release.
            #expect(update.newVersion == (answer == .notFound ? nil : "2.0"))
        }
        #expect(said.count == 4)
        #expect(!said.contains(""))
        #expect(said.contains { $0.contains("brew install gh") })
        #expect(said.contains { $0.hasPrefix("GitHub에 로그인") })
        // Being offline is no news in the daily check, only when asked for.
        outside.answer = .unanswered
        await update.check(asked: false)
        #expect(update.problem == nil)
        outside.answer = .signedOut
        await update.check(asked: false)
        #expect(update.problem != nil)
    }

    @Test func installWaitsForARunningCleanUp() async throws {
        for busy in ["screen", "loop"] {
            let outside = Outside()
            let update = outside.update()
            await update.check()
            outside.log = []
            var cleaning = busy == "screen", looping = busy == "loop"
            update.isCleaning = { cleaning }
            update.isLoopRunning = { looping }
            let install = Task { await update.install() }
            try await settle { update.step == .waiting }
            // Longer than the pause between two looks.
            try await Task.sleep(for: .milliseconds(700))
            #expect(update.step == .waiting, "\(busy)")
            #expect(outside.log == ["prepare hooli/app v2.0"], "\(busy)")
            // A second press while it waits does nothing.
            await update.install()
            cleaning = false
            looping = false
            await install.value
            #expect(outside.log == ["prepare hooli/app v2.0", "swap /tmp/new.app", "quit"], "\(busy)")
            #expect(update.step == .installing)
            // The app did not quit after all: the script says so and the button comes back.
            let gaveUp = try #require(outside.gaveUp)
            gaveUp("앱이 종료되지 않아 업데이트하지 않았습니다.")
            #expect(update.step == nil)
            #expect(update.problem == "앱이 종료되지 않아 업데이트하지 않았습니다.")
            #expect(update.newVersion == "2.0")
        }
        // Refused by the script, or the script did not start: this copy stays open and says why.
        let outside = Outside()
        let update = outside.update()
        await update.check()
        outside.prepared = .failed("받은 파일이 체크섬과 다릅니다.")
        await update.install()
        #expect(update.problem == "받은 파일이 체크섬과 다릅니다.")
        outside.prepared = .ready("/tmp/new.app")
        outside.swapFails = true
        await update.install()
        #expect(update.problem?.hasPrefix("설치를 시작하지 못했습니다") == true)
        #expect(!outside.log.contains("quit"))
        #expect(update.step == nil)
    }

    @Test func aDayPassesBetweenAutomaticChecks() async throws {
        try await withDefaults { defaults in
            let outside = Outside()
            let day = 86_400.0, start = Date(timeIntervalSinceReferenceDate: 800_000_000)
            var update = outside.update(defaults: defaults)
            await update.checkIfDue(now: start)
            #expect(outside.log.count == 1)
            await update.checkIfDue(now: start + 3_600)
            // Opened again within the day.
            update = outside.update(defaults: defaults)
            await update.checkIfDue(now: start + day - 1)
            #expect(outside.log.count == 1)
            await update.checkIfDue(now: start + day)
            #expect(outside.log.count == 2)
            // The clock was set back: the last check would lie in the future for as long.
            await update.checkIfDue(now: start - day * 30)
            #expect(outside.log.count == 3)
            // No answer is no check; the next hour asks again.
            outside.answer = .unanswered
            await update.checkIfDue(now: start + day * 3)
            await update.checkIfDue(now: start + day * 3 + 3_600)
            #expect(outside.log.count == 5)
            // The button asks whatever the time.
            await update.check(now: start + day * 3 + 3_601)
            #expect(outside.log.count == 6)
        }
    }

    @Test func aFoundVersionSurvivesARestart() async throws {
        try await withDefaults { defaults in
            let outside = Outside()
            await outside.update(defaults: defaults).check()
            #expect(outside.update(defaults: defaults).newVersion == "2.0")
            // Installed meanwhile, by hand or by the update.
            #expect(outside.update(version: "2.0", defaults: defaults).newVersion == nil)
            // Another repository's answer is not this one's: nothing offered, and asked right away.
            let moved = outside.update(repository: "hooli/other", defaults: defaults)
            #expect(moved.newVersion == nil)
            #expect(moved.checkedAt == nil)
            // No newer version any more: gone after a restart too.
            for gone in [.tag("v1.0"), .notFound] as [GitHubCLI.LatestRelease] {
                outside.answer = .tag("v2.0")
                await outside.update(defaults: defaults).check()
                #expect(outside.update(defaults: defaults).newVersion == "2.0")
                outside.answer = gone
                await outside.update(defaults: defaults).check()
                let restarted = outside.update(defaults: defaults)
                #expect(restarted.newVersion == nil, "\(gone)")
                // Settings says "최신 버전입니다" by this date.
                #expect((restarted.checkedAt == nil) == (gone == .notFound), "\(gone)")
            }
        }
        // Why the last swap failed stays until the person presses something, the daily check included.
        let outside = Outside()
        let update = GitHubUpdate(repository: "hooli/app", version: "1.0", defaults: nil, actions: outside.actions, problem: "이유")
        await update.checkIfDue()
        #expect(update.problem == "이유")
        await update.check()
        #expect(update.problem == nil)
    }

    @Test func installerAnswersAreReadFromTheLastLine() {
        func read(_ status: Int32?, _ text: String) -> GitHubUpdate.Prepared { GitHubUpdate.Actions.prepared(status: status, stdout: Data(text.utf8)) }
        #expect(read(0, "받는 중\nready:/tmp/macbak-update.a/Hooli Macbak.app\n") == .ready("/tmp/macbak-update.a/Hooli Macbak.app"))
        #expect(read(1, "받은 파일이 체크섬과 다릅니다.\n") == .failed("받은 파일이 체크섬과 다릅니다."))
        for answer in [read(1, "ready:/tmp/x.app\n"), read(1, ""), read(0, ""), read(0, "ready:relative.app"), read(nil, "")] {
            guard case .failed(let reason) = answer else { Issue.record("\(answer)"); continue }
            #expect(!reason.isEmpty)
        }
    }

    @Test func installerGetsNoStandIns() {
        let inherited = ["HOME": "/Users/someone", "MACBAK_OPEN": "/tmp/x", "MACBAK_INSTALL_DIR": "/tmp", "MACBAK_SWAP_WAIT": "0", "MACBAK_GH": "/tmp/gh"]
        #expect(GitHubUpdate.Actions.scriptEnvironment(from: inherited, gh: "/opt/homebrew/bin/gh") == ["HOME": "/Users/someone", "MACBAK_GH": "/opt/homebrew/bin/gh"])
        #expect(GitHubUpdate.Actions.scriptEnvironment(from: inherited, gh: nil) == ["HOME": "/Users/someone"])
    }

    /// The script takes the same variables away from gh as the app does.
    @Test func installerRunsGHLikeTheApp() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/install.sh")
        let text = try String(contentsOf: script, encoding: .utf8)
        let removed = text.matches(of: /-u ([A-Z_]+)/).map { String($0.output.1) }
        #expect(Set(removed) == GitHubCLI.removedVariables)
        for (name, value) in GitHubCLI.addedVariables { #expect(text.contains("\(name)=\(value)"), "\(name)") }
    }
}
