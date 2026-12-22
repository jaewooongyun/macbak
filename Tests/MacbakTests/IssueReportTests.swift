import Darwin
import Foundation
import Testing
@testable import Macbak

/// A stand-in for gh: it keeps each call's arguments, environment and standard input in its folder and answers as the
/// `FAKE_GH_*` variables say. The real gh is never run.
private struct FakeGH {
    let gh: GitHubCLI
    let folder: URL

    static let script = #"""
    #!/bin/sh
    d="$FAKE_GH_DIR"
    n=$(ls "$d" | grep -c '^call\.[0-9]*\.args$')
    c="$d/call.$((n+1))"
    printf '%s\n' "$@" > "$c.args"
    env > "$c.env"
    case "$1 $2" in
    "auth status")
      case "$FAKE_GH_ACCOUNT" in
        old) echo "unknown flag: --json" >&2; exit 1;;
        out) echo '{"hosts":{"github.com":[{"state":"error","active":true,"host":"github.com","login":"tester"}]}}'; exit 1;;
        *) echo "{\"hosts\":{\"github.com\":[{\"state\":\"success\",\"active\":true,\"host\":\"github.com\",\"login\":\"${FAKE_GH_ACCOUNT:-tester}\"}]}}";;
      esac;;
    "repo view") echo "{\"viewerPermission\":\"${FAKE_GH_PERMISSION:-WRITE}\"}";;
    "issue create")
      if [ "$3" = "--help" ]; then
        if [ -n "$FAKE_GH_OLD" ]; then echo "  -t, --title string"; else echo "  -a, --attach file"; fi
        exit 0
      fi
      cat > "$c.stdin"
      u="https://github.com/owner/repo/issues/42"
      case "$FAKE_GH_CREATE" in
        partly) echo "$u"; echo "failed to upload" >&2; exit 1;;
        unconfirmed) echo "error connecting" >&2; exit 1;;
        rejected) echo "upload rejected" >&2; exit 1;;
        rejectedAfter) echo "$u"; echo "upload rejected" >&2; exit 1;;
        *) echo "$u";;
      esac;;
    "auth login")
      echo $$ > "$d/login.pid"
      echo "! First copy your one-time code: 1A2B-3C4D" >&2
      echo "Press Enter to open https://github.com/login/device in your browser..." >&2
      if [ "$FAKE_GH_LOGIN" = "wait" ]; then exec sleep 30; fi
      sleep 1
      exit 0;;
    esac
    """#

    init(_ variables: [String: String] = [:], parent: [String: String] = [:]) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("fake-gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("gh").path
        try Self.script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        // A small environment of the test's own: nothing from the machine reaches the files the fake writes.
        let inherited = ["PATH": "/usr/bin:/bin", "FAKE_GH_DIR": folder.path].merging(variables) { $1 }.merging(parent) { $1 }
        gh = GitHubCLI(path: path, repository: "owner/repo", inherited: inherited)
    }

    /// Each call as (arguments, environment, standard input), in order.
    var calls: [(arguments: [String], environment: [String: String], input: String?)] {
        var result: [(arguments: [String], environment: [String: String], input: String?)] = []
        var n = 1
        while let arguments = try? String(contentsOf: folder.appendingPathComponent("call.\(n).args"), encoding: .utf8) {
            let env = (try? String(contentsOf: folder.appendingPathComponent("call.\(n).env"), encoding: .utf8)) ?? ""
            let pairs = env.split(separator: "\n").compactMap { line -> (String, String)? in
                let halves = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return halves.count == 2 ? (String(halves[0]), String(halves[1])) : nil
            }
            let input = try? String(contentsOf: folder.appendingPathComponent("call.\(n).stdin"), encoding: .utf8)
            result.append((arguments.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init),
                           Dictionary(pairs) { $1 }, input))
            n += 1
        }
        return result
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private func fakeGH(_ variables: [String: String] = [:], parent: [String: String] = [:]) throws -> FakeGH {
    try FakeGH(variables, parent: parent)
}

private func makeFile(_ name: String, bytes: Int64, in folder: URL) throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: UInt64(bytes))
    try handle.close()
    return url
}

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("issue-test-\(UUID().uuidString)")
}

/// Waits on the main actor, letting the callbacks it waits for run, until `done` or five seconds.
@MainActor
private func wait(until done: () -> Bool) async throws {
    let deadline = Date.now.addingTimeInterval(5)
    while !done(), Date.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
}

@MainActor
@Suite struct IssueReportTests {
    private let issue = URL(string: "https://github.com/owner/repo/issues/42")!

    private func draft(in root: URL) -> IssueDraft {
        let draft = IssueDraft(root: root)
        draft.title = "업데이트 창이 잘립니다"
        draft.body = "설정 창 아래가 보이지 않습니다."
        return draft
    }

    // MARK: Posting

    @Test func postSucceeded() async throws {
        let fake = try fakeGH()
        let root = temporaryFolder()
        defer { fake.remove(); try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root)
        let picture = try makeFile("화면 기록 2026-12-17.png", bytes: 1_000, in: root.appendingPathComponent("originals"))
        #expect(draft.add(picture) == nil)

        let result = await draft.post(with: fake.gh, as: "tester")
        #expect(result == .done(.posted(issue)))
        #expect(draft.stage == .result(.posted(issue)))

        let calls = fake.calls
        #expect(calls.map { Array($0.arguments.prefix(2)) } == [["auth", "status"], ["issue", "create"]])
        let create = try #require(calls.last)
        #expect(create.arguments == ["issue", "create", "--repo", "github.com/owner/repo", "--title", "업데이트 창이 잘립니다",
                                     "--body-file", "-", "--attach", draft.attachments[0].url.path])
        // The copy goes up under its attachment name, never the original's.
        #expect(draft.attachments[0].url.lastPathComponent == "첨부 1.png")
        #expect(create.input == draft.text)
    }

    @Test func postPartlyFailed() async throws {
        let fake = try fakeGH(["FAKE_GH_CREATE": "partly"])
        let root = temporaryFolder()
        defer { fake.remove(); try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root)
        let result = await draft.post(with: fake.gh, as: "tester")
        #expect(result == .done(.partly(issue)))
        #expect(draft.stage == .result(.partly(issue)))
    }

    @Test func postUnconfirmed() async throws {
        let fake = try fakeGH(["FAKE_GH_CREATE": "unconfirmed"])
        let root = temporaryFolder()
        defer { fake.remove(); try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root)
        let result = await draft.post(with: fake.gh, as: "tester")
        #expect(result == .done(.unconfirmed))
        // Tried once: an issue that may be up is never posted again on its own.
        #expect(fake.calls.filter { $0.arguments.prefix(2) == ["issue", "create"] }.count == 1)
        #expect(draft.title == "업데이트 창이 잘립니다")
    }

    @Test func postStopsWhenTheAccountChanged() async throws {
        let fake = try fakeGH(["FAKE_GH_ACCOUNT": "someone"])
        let root = temporaryFolder()
        defer { fake.remove(); try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root)
        let result = await draft.post(with: fake.gh, as: "tester")
        #expect(result == .accountChanged(.signedIn("someone")))
        #expect(draft.stage == .form)
        #expect(!fake.calls.contains { $0.arguments.prefix(2) == ["issue", "create"] })
    }

    @Test func uploadRejectedIsNotSuccess() async throws {
        for (mode, expected) in [("rejected", GitHubCLI.Outcome.unconfirmed), ("rejectedAfter", .partly(issue))] {
            let fake = try fakeGH(["FAKE_GH_CREATE": mode])
            defer { fake.remove() }
            let outcome = fake.gh.create(title: "제목", body: "내용", attachments: [])
            #expect(outcome == expected)
            #expect(outcome != .posted(issue))
        }
        #expect(GitHubCLI.outcome(status: nil, stdout: Data(), repository: "owner/repo") == .unconfirmed)
        // GitHub's own spelling of the repository's name comes back, not the build's.
        #expect(GitHubCLI.outcome(status: 0, stdout: Data("\(issue)".utf8), repository: "Owner/Repo") == .posted(issue))
        // Another repository's address is not this issue.
        #expect(GitHubCLI.outcome(status: 0, stdout: Data("https://github.com/other/repo/issues/42".utf8), repository: "owner/repo") == .unconfirmed)
    }

    @Test func checkLinkUsesGhAccount() throws {
        let url = try #require(GitHubCLI.checkURL(repository: "owner/repo", login: "tester"))
        #expect(url.absoluteString == "https://github.com/owner/repo/issues?q=is:issue+author:tester")
    }

    // MARK: Account and access

    @Test func accountNeedsSuccessState() throws {
        func account(_ json: String, status: Int32 = 0) -> GitHubCLI.Account {
            GitHubCLI.account(fromStatus: status, json: Data(json.utf8))
        }
        #expect(account(#"{"hosts":{"github.com":[{"state":"success","active":true,"login":"tester"}]}}"#) == .signedIn("tester"))
        #expect(account(#"{"hosts":{"github.com":[{"state":"error","active":true,"login":"tester"}]}}"#, status: 1) == .signedOut)
        #expect(account(#"{"hosts":{"github.com":[{"state":"success","active":false,"login":"old"},{"state":"error","active":true,"login":"tester"}]}}"#) == .signedOut)
        #expect(account(#"{"hosts":{}}"#, status: 1) == .signedOut)
        #expect(account(#"{"hosts":{"example.com":[{"state":"success","active":true,"login":"tester"}]}}"#) == .signedOut)

        let fake = try fakeGH(["FAKE_GH_ACCOUNT": "out"])
        defer { fake.remove() }
        #expect(fake.gh.account() == .signedOut)
        #expect(GitHubCLI.route(gh: true, account: .signedOut, attachments: false, supportsAttach: true, canAttach: true) == .login)
    }

    @Test func attachNeedsWriteAccess() throws {
        for permission in ["ADMIN", "MAINTAIN", "WRITE"] {
            #expect(GitHubCLI.canAttach(permissionJSON: Data(#"{"viewerPermission":"\#(permission)"}"#.utf8)))
        }
        for json in [#"{"viewerPermission":"TRIAGE"}"#, #"{"viewerPermission":"READ"}"#, #"{"viewerPermission":null}"#, "", "nope"] {
            #expect(!GitHubCLI.canAttach(permissionJSON: Data(json.utf8)))
        }
        let reader = try fakeGH(["FAKE_GH_PERMISSION": "READ"])
        let writer = try fakeGH(["FAKE_GH_PERMISSION": "WRITE"])
        defer { reader.remove(); writer.remove() }
        #expect(!reader.gh.canAttach())
        #expect(writer.gh.canAttach())
        #expect(reader.calls.first?.arguments == ["repo", "view", "github.com/owner/repo", "--json", "viewerPermission"])

        let signedIn = GitHubCLI.Account.signedIn("tester")
        #expect(GitHubCLI.route(gh: true, account: signedIn, attachments: true, supportsAttach: true, canAttach: false) == .browser)
        #expect(GitHubCLI.route(gh: true, account: signedIn, attachments: true, supportsAttach: true, canAttach: true) == .gh)
        // Without attachments the access does not matter.
        #expect(GitHubCLI.route(gh: true, account: signedIn, attachments: false, supportsAttach: false, canAttach: false) == .gh)
        #expect(GitHubCLI.route(gh: false, account: signedIn, attachments: false, supportsAttach: true, canAttach: true) == .browser)
    }

    @Test func oldGhFallsBackToBrowser() throws {
        let fake = try fakeGH(["FAKE_GH_ACCOUNT": "old", "FAKE_GH_OLD": "1"])
        defer { fake.remove() }
        let account = fake.gh.account()
        #expect(account == .unknown)
        #expect(!fake.gh.supportsAttach())
        #expect(GitHubCLI.route(gh: true, account: account, attachments: false, supportsAttach: false, canAttach: false) == .browser)
        #expect(GitHubCLI.route(gh: true, account: .signedIn("tester"), attachments: true, supportsAttach: false, canAttach: true) == .browser)
        #expect(GitHubCLI.account(fromStatus: 1, json: Data("unknown flag: --json".utf8)) == .unknown)
    }

    @Test func hostAndTokenEnvCleared() async throws {
        let parent = ["GH_HOST": "example.invalid", "GH_TOKEN": "fake-token-1", "GITHUB_TOKEN": "fake-token-2",
                      "GH_ENTERPRISE_TOKEN": "fake-token-3", "GITHUB_ENTERPRISE_TOKEN": "fake-token-4", "GH_DEBUG": "1",
                      "GH_FORCE_TTY": "1", "KEEP_ME": "yes"]
        let fake = try fakeGH(parent: parent)
        defer { fake.remove() }
        _ = fake.gh.account()
        _ = fake.gh.canAttach()
        _ = fake.gh.create(title: "제목", body: "내용", attachments: [])
        let login = GitHubLogin()
        var ended = false
        login.start(fake.gh, code: { _ in }, end: { _ in ended = true })
        try await wait { ended }

        let calls = fake.calls
        #expect(calls.map { Array($0.arguments.prefix(2)) } == [["auth", "status"], ["repo", "view"], ["issue", "create"], ["auth", "login"]])
        for call in calls {
            // The keys this test injected, not the implementation's own list: dropping one there must fail here.
            for name in parent.keys where name != "KEEP_ME" { #expect(call.environment[name] == nil, "\(name) in \(call.arguments.prefix(2))") }
            #expect(call.environment["GH_PROMPT_DISABLED"] == "1")
            #expect(call.environment["GH_BROWSER"] == "/usr/bin/true")
            #expect(call.environment["KEEP_ME"] == "yes")
        }
        #expect(calls[2].arguments.contains("github.com/owner/repo"))
        #expect(calls[3].arguments == ["auth", "login", "--hostname", "github.com", "--web", "--clipboard=false", "--skip-ssh-key"])
    }

    // MARK: Login

    @Test func loginReadsTheCode() async throws {
        #expect(GitHubLogin.code(in: "! First copy your one-time code: 1A2B-3C4D\n") == "1A2B-3C4D")
        #expect(GitHubLogin.code(in: "no code here 1a2b-3c4d") == nil)

        let fake = try fakeGH()
        defer { fake.remove() }
        let login = GitHubLogin()
        var codes: [String] = []
        var outcome: Bool?
        login.start(fake.gh, code: { codes.append($0) }, end: { outcome = $0 })
        try await wait { outcome != nil }
        #expect(codes == ["1A2B-3C4D"])
        #expect(outcome == true)
    }

    @Test func cancelStopsLogin() async throws {
        let fake = try fakeGH(["FAKE_GH_LOGIN": "wait"])
        defer { fake.remove() }
        let login = GitHubLogin()
        var code: String?
        var ended = false
        login.start(fake.gh, code: { code = $0 }, end: { _ in ended = true })
        try await wait { code != nil }
        #expect(code == "1A2B-3C4D")
        let text = try String(contentsOf: fake.folder.appendingPathComponent("login.pid"), encoding: .utf8)
        let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == 0)

        login.cancel()
        try await wait { kill(pid, 0) != 0 }
        #expect(kill(pid, 0) != 0)
        #expect(!login.isRunning)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!ended)
    }

    // MARK: Where reports go, and who reads them

    /// The addresses a report uses: gh's arguments, the browser draft, the page to check on it. With the release page beside them.
    private func addresses(_ info: [String: Any]) throws -> (gh: [String], browser: String, check: String, releases: String) {
        let fake = try fakeGH()
        defer { fake.remove() }
        let repository = try #require(AppInfo.issueRepository(in: info))
        _ = GitHubCLI(path: fake.gh.path, repository: repository, inherited: fake.gh.inherited).create(title: "제목", body: "글", attachments: [])
        return (try #require(fake.calls.last).arguments,
                try #require(GitHubCLI.browserURL(repository: repository, title: "제목", body: "글")).url.absoluteString,
                try #require(GitHubCLI.checkURL(repository: repository, login: "tester")).absoluteString,
                try #require(AppInfo.releasesURL(in: info)).absoluteString)
    }

    @Test func issuesGoToTheirOwnRepositoryWhenTheBuildNamesOne() throws {
        let used = try addresses(["MacbakRepository": "hooli/app", "MacbakIssues": "hooli/help", "MacbakIssuesPrivate": true])
        #expect(Array(used.gh.prefix(4)) == ["issue", "create", "--repo", "github.com/hooli/help"])
        #expect(used.browser.hasPrefix("https://github.com/hooli/help/issues/new?"))
        #expect(used.check == "https://github.com/hooli/help/issues?q=is:issue+author:tester")
        // The versions stay where the app is released.
        #expect(used.releases == "https://github.com/hooli/app/releases")
    }

    @Test func issuesStayWithTheReleaseRepositoryOtherwise() throws {
        let used = try addresses(["MacbakRepository": "hooli/app"])
        #expect(Array(used.gh.prefix(4)) == ["issue", "create", "--repo", "github.com/hooli/app"])
        #expect(used.browser.hasPrefix("https://github.com/hooli/app/issues/new?"))
        #expect(used.check == "https://github.com/hooli/app/issues?q=is:issue+author:tester")
        #expect(used.releases == "https://github.com/hooli/app/releases")
        #expect(!AppInfo.issuesArePrivate(in: ["MacbakRepository": "hooli/app"]))
        // A run from the build folder names no repository; the sheet then has nowhere to post.
        #expect(AppInfo.issueRepository(in: [:]) == nil)
    }

    @Test func privateIssuesAreNeverCalledPublic() {
        #expect(AppInfo.issuesArePrivate(in: ["MacbakIssuesPrivate": true]))
        let words = IssueWording.membersOnly
        for text in [words.eyebrow, words.form, words.attachments, words.settings] {
            #expect(!text.contains("공개"))
            #expect(!text.contains("누구나"))
            #expect(!text.isEmpty)
        }
    }

    /// Word for word what the app said before editions.
    @Test func publicIssueWordingIsUnchanged() {
        let words = IssueWording.current
        #expect(words.eyebrow == "GitHub 공개 이슈")
        #expect(words.form == "누구나 볼 수 있는 글입니다. 회사 이름과 개인 경로, 파일 이름은 빼고 쓰면 됩니다.")
        #expect(words.attachments == "이미지와 동영상은 각각 10 MB까지 올릴 수 있습니다(PNG, JPG, GIF, SVG, MP4, MOV, WebM). 끌어 놓거나 ⌘V로 붙여도 됩니다. 첨부도 공개되니 회사 이름과 경로, 알림이 찍히지 않았는지 한 번 보면 좋습니다. 브라우저에서 이어 쓰면 파일은 직접 끌어 놓아야 합니다.")
        #expect(words.settings == "GitHub 공개 이슈로 올립니다. 창을 열면 이 Mac의 gh가 GitHub에 로그인한 계정을 묻고 로그인과 올리기도 GitHub에 접속합니다. gh의 사용 통계 전송은 끄고 부릅니다. 동영상 기록에만 화면 기록 권한을 씁니다.")
    }

    // MARK: Draft

    @Test func attachmentLimitEdges() throws {
        let root = temporaryFolder()
        let originals = root.appendingPathComponent("originals")
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root.appendingPathComponent("drafts"))

        let atLimit = try makeFile("a.mp4", bytes: IssueDraft.attachmentLimit, in: originals)
        let overLimit = try makeFile("b.mov", bytes: IssueDraft.attachmentLimit + 1, in: originals)
        #expect(draft.add(atLimit) == nil)
        #expect(draft.add(overLimit) == nil)
        #expect(!draft.attachments[0].tooLarge)
        #expect(FileManager.default.fileExists(atPath: draft.folder.appendingPathComponent("첨부 1.mp4").path))
        #expect(draft.attachments[1].tooLarge)
        // Too large: shown, never copied, and posting waits until it is removed.
        #expect(draft.attachments[1].url == overLimit)
        #expect(!FileManager.default.fileExists(atPath: draft.folder.appendingPathComponent("첨부 2.mov").path))
        #expect(!draft.canPost)
        draft.remove(draft.attachments[1].id)
        #expect(draft.canPost)
        #expect(FileManager.default.fileExists(atPath: overLimit.path))

        #expect(draft.add(try makeFile("notes.txt", bytes: 10, in: originals)) == .format)
        for n in 0..<9 { #expect(draft.add(try makeFile("p\(n).png", bytes: 10, in: originals)) == nil) }
        #expect(draft.attachments.count == IssueDraft.maxAttachments)
        #expect(draft.add(try makeFile("one-more.png", bytes: 10, in: originals)) == .count)
    }

    /// A link goes in as the file it points to: kind, size and the copy are the target's.
    @Test func linkIsTakenAsItsTarget() throws {
        let root = temporaryFolder()
        let originals = root.appendingPathComponent("originals")
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root.appendingPathComponent("drafts"))
        let picture = try makeFile("real.png", bytes: 2_000, in: originals)
        let link = originals.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: picture)
        #expect(draft.add(link) == nil)
        let copy = draft.attachments[0].url
        #expect(draft.attachments[0].bytes == 2_000)
        #expect((try? copy.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false)
        #expect((try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 2_000)

        let text = try makeFile("notes.txt", bytes: 10, in: originals)
        let disguised = originals.appendingPathComponent("disguised.png")
        try FileManager.default.createSymbolicLink(at: disguised, withDestinationURL: text)
        #expect(draft.add(disguised) == .format)
    }

    /// A folder named like a picture is refused, not copied whole; a picture that cannot be moved in is refused, not listed.
    @Test func foldersAndLostFilesAreRefused() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft(in: root.appendingPathComponent("drafts"))
        let folder = root.appendingPathComponent("originals/album.png")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try makeFile("inside.png", bytes: 20_000_000, in: folder)
        #expect(draft.add(folder) == .unreadable)
        #expect(draft.attachments.isEmpty)

        let missing = draft.newFileURL(extension: "png")
        #expect(draft.adopt(missing) == .unreadable)
        #expect(draft.attachments.isEmpty)
        // A failure uses up its name and leaves nothing there, so the next picture still goes in.
        let made = draft.newFileURL(extension: "png")
        try Data(count: 10).write(to: made)
        #expect(draft.adopt(made) == nil)
        #expect(draft.attachments.map(\.name) == ["첨부 2.png"])
        #expect(!FileManager.default.fileExists(atPath: draft.folder.appendingPathComponent("첨부 1.png").path))
        // A file already at the next name stays: a failed move removes only the file that was offered.
        let there = draft.folder.appendingPathComponent("첨부 3.png")
        try Data(count: 7).write(to: there)
        let offered = draft.newFileURL(extension: "png")
        try Data(count: 10).write(to: offered)
        #expect(draft.adopt(offered) == .unreadable)
        #expect((try? Data(contentsOf: there))?.count == 7)
        #expect(!FileManager.default.fileExists(atPath: offered.path))
    }

    /// Going back to photos while waiting for screen recording access drops the wait.
    @Test func photoModeDropsThePermissionWait() {
        let session = CaptureSession.fixture(draft: draft(in: temporaryFolder()), permission: .waiting)
        session.mode = .photo
        #expect(session.permission == nil)
    }

    @Test func recorderReadsTheFileSizeAsItGrows() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("growing.mp4")
        FileManager.default.createFile(atPath: url.path, contents: Data(count: 10))
        #expect(WindowRecorder.fileSize(url) == 10)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 500_000))
        try handle.close()
        // The same URL again: a cached read answered 10 here, so the bar showed 0.0 MB and the size limit never hit.
        #expect(WindowRecorder.fileSize(url) == 500_010)
    }

    @Test func cancellingTheCountdownTakesNothing() async {
        let session = CaptureSession.fixture(draft: draft(in: temporaryFolder()))
        session.goLater()
        session.cancelCountdown()
        #expect(session.countdown == nil)
        try? await Task.sleep(for: .seconds(1.3))
        #expect(session.countdown == nil && session.photos == 0)
    }

    @Test func aSavedNoticeGoesAfterItsTime() async {
        let session = CaptureSession.fixture(draft: draft(in: temporaryFolder()), photos: 1)
        session.show(.photo)
        #expect(session.notice == .photo)
        session.show(.recording(12))
        #expect(session.notice == .recording(12))
        try? await Task.sleep(for: .seconds(CaptureSession.noticeSeconds + 0.4))
        #expect(session.notice == nil)
    }

    /// Leaving the bar during the three-second countdown stops it: nothing is taken after the bar has gone.
    @Test func leavingStopsTheCountdown() async throws {
        let session = CaptureSession(window: nil, draft: draft(in: temporaryFolder()))
        var returns = 0
        session.onReturn = { returns += 1 }
        session.goLater()
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.countdown == 3)
        session.back()
        #expect(session.countdown == nil)
        #expect(returns == 1)
        // Before, the countdown went on to 2 here and took the picture after the bar closed.
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(session.countdown == nil)
        session.goLater()
        #expect(session.countdown == nil)
    }

    /// Taking at once during a countdown drops it, so a stop afterwards is not followed by a second recording.
    @Test func takingNowDropsTheCountdown() async throws {
        let session = CaptureSession(window: nil, draft: draft(in: temporaryFolder()))
        // Dropped before its task ever ran: nothing comes back, and a second press meanwhile is ignored.
        session.goLater()
        #expect(session.countdown == 3)
        session.goLater()
        session.go()
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(session.countdown == nil)

        session.goLater()
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.countdown == 3)
        session.go()
        #expect(session.countdown == nil)
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(session.countdown == nil)
        session.goLater()
        try await Task.sleep(for: .milliseconds(100))
        session.stopRecording()
        #expect(session.countdown == nil)
    }

    @Test func browserURLFitsLimit() throws {
        let short = try #require(GitHubCLI.browserURL(repository: "owner/repo", title: "제목 a+b", body: "내용 & 1+1"))
        #expect(!short.copyText)
        let items = URLComponents(url: short.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "title" }?.value == "제목 a+b")
        #expect(items.first { $0.name == "body" }?.value == "내용 & 1+1")
        #expect(!short.url.absoluteString.contains("+"))
        #expect(!short.url.absoluteString.contains("labels"))
        #expect(short.url.absoluteString.hasPrefix("https://github.com/owner/repo/issues/new?"))

        let long = try #require(GitHubCLI.browserURL(repository: "owner/repo", title: "제목", body: String(repeating: "가", count: 2_000)))
        #expect(long.copyText)
        #expect(long.url.absoluteString.count <= GitHubCLI.browserLimit)
        #expect(!long.url.absoluteString.contains("body="))
    }

    @Test func bodyCarriesOnlyAllowedInfo() throws {
        let draft = IssueDraft(root: temporaryFolder())
        draft.kind = .idea
        draft.body = "  설정에 다크 모드 미리 보기를 넣어 주십시오.\n"
        let parts = draft.text.components(separatedBy: "\n\n")
        #expect(parts.count == 3)
        #expect(parts[0] == "종류: 제안")
        #expect(parts[1] == "설정에 다크 모드 미리 보기를 넣어 주십시오.")
        #expect(parts[2].range(of: #"^Macbak .+ · macOS [0-9]+\.[0-9]+(\.[0-9]+)? · (Apple|Intel) 칩$"#, options: .regularExpression) != nil)
        #expect(!draft.text.contains(NSUserName()))
        #expect(!draft.text.contains(NSHomeDirectory()))

        draft.includesSystemInfo = false
        #expect(draft.text == "종류: 제안\n\n설정에 다크 모드 미리 보기를 넣어 주십시오.")
    }

    @Test func recordingSizeIsEvenAndCapped() {
        #expect(WindowRecorder.size(points: CGSize(width: 1181, height: 801), scale: 1) == (1180, 800))
        let wide = WindowRecorder.size(points: CGSize(width: 1600, height: 1000), scale: 2)
        #expect(wide.width == WindowRecorder.maxWidth)
        #expect(wide.height == 1200)
        #expect(wide.width % 2 == 0 && wide.height % 2 == 0)
    }

    @Test func retentionKeepsActiveAndHanded() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let twoDaysAgo = Date.now.addingTimeInterval(-2 * 86_400)
        func folder(_ name: String, touched: Date) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let marker = url.appendingPathComponent(".touched")
            FileManager.default.createFile(atPath: marker.path, contents: nil)
            try FileManager.default.setAttributes([.modificationDate: touched], ofItemAtPath: marker.path)
            return url
        }
        let expired = try folder(UUID().uuidString, touched: twoDaysAgo)
        let active = try folder(UUID().uuidString, touched: twoDaysAgo)
        let handed = IssueDraft(root: root)
        try FileManager.default.createDirectory(at: handed.folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: handed.folder.path)
        handed.touch()

        IssueDraft.removeExpired(in: root, keeping: active)
        #expect(!FileManager.default.fileExists(atPath: expired.path))
        #expect(FileManager.default.fileExists(atPath: active.path))
        #expect(FileManager.default.fileExists(atPath: handed.folder.path))
        // Another app's folder (the verify copy's) sits beside this root, never under it.
        #expect(FileManager.default.fileExists(atPath: root.path))
    }

    /// An old draft-shaped folder: a UUID name, its `.touched` marker two days old.
    private func oldDraft(in parent: URL, named name: String = UUID().uuidString) throws -> URL {
        let url = parent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let marker = url.appendingPathComponent(".touched")
        FileManager.default.createFile(atPath: marker.path, contents: nil)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: marker.path)
        return url
    }

    @Test func retentionIgnoresALinkedRoot() throws {
        let base = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let elsewhere = base.appendingPathComponent("elsewhere")
        let theirs = try oldDraft(in: elsewhere)
        let root = base.appendingPathComponent("root")
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: elsewhere)

        IssueDraft.removeExpired(in: root, keeping: root.appendingPathComponent(UUID().uuidString))
        #expect(FileManager.default.fileExists(atPath: theirs.path))
    }

    @Test func retentionRemovesOnlyUUIDFolders() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try oldDraft(in: root)
        let named = try oldDraft(in: root, named: "notes")
        let file = root.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: file.path)
        let target = try oldDraft(in: temporaryFolder())
        defer { try? FileManager.default.removeItem(at: target.deletingLastPathComponent()) }
        let link = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        IssueDraft.removeExpired(in: root, keeping: root.appendingPathComponent(UUID().uuidString))
        #expect(!FileManager.default.fileExists(atPath: draft.path))
        #expect(FileManager.default.fileExists(atPath: named.path))
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent(".touched").path))
    }

    @Test func retentionWithoutRootDoesNothing() {
        let root = temporaryFolder()
        IssueDraft.removeExpired(in: root, keeping: root.appendingPathComponent(UUID().uuidString))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
