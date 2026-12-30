import Foundation
import Testing
@testable import Macbak

private let changes = """
    ## New Features

    - Set reasoning effort with `--effort` in `codex exec` and `codex review`. (#68370)
    - The default context is now 164 files, up from 32, in version 2.1.9.
    - Press `Ctrl+X O` to hide the
      sidebar and keep the chat.

    ## Bug Fixes

    - Fixed `/export` silently omitting messages.
    """

/// An answer as `--output-format json` gives it, with the parts a test changes.
private func answer(title: String = "추론 강도를 정합니다", line: String = "`codex exec`에서 씁니다.",
                    source: String = "Set reasoning effort with `--effort` in `codex exec`",
                    type: String = "command", items: [[String: String]] = [item("codex exec")],
                    others: [[String: String]] = [], details: [String] = [], fixes: [String] = [], isError: Bool = false) -> Data {
    let raw: [String: Any] = ["kind": "command", "title": title, "line": line, "source": source, "visual": ["type": type, "items": items],
                              "others": others, "details": details, "fixes": fixes]
    return try! JSONSerialization.data(withJSONObject: ["type": "result", "is_error": isError, "structured_output": raw, "session_id": "x"])
}

private func item(_ after: String, before: String = "", source: String = "Set reasoning effort with `--effort` in") -> [String: String] {
    ["label": "값", "before": before, "after": after, "source": source]
}

private func read(_ output: Data) -> ReleaseDigest? {
    if case .digest(let digest) = ReleaseDigest.read(output, notes: changes) { digest } else { nil }
}

@Suite(.timeLimit(.minutes(1))) struct ReleaseDigestTests {
    // MARK: Holding the answer against the change log

    @Test func keepsWhatTheChangeLogBearsOut() throws {
        let other = ["kind": "shortcut", "title": "사이드바", "line": "숨깁니다.", "source": "Press Ctrl+X O to hide the sidebar and"]
        let digest = try #require(read(answer(others: [other], details: ["세부"], fixes: ["빠지던 문제"])))
        #expect(digest == ReleaseDigest(kind: .command, title: "추론 강도를 정합니다", line: "`codex exec`에서 씁니다.",
                                        visual: .init(style: .command, items: [.init(label: "값", after: "codex exec")]), details: ["세부"],
                                        others: [.init(kind: .shortcut, title: "사이드바", line: "숨깁니다.")], fixes: ["빠지던 문제"]))
    }

    @Test func dropsWhatItDoesNot() throws {
        #expect(ReleaseDigest.read(answer(source: "Added a time machine to every session"), notes: changes) == .unreadable)
        // Too short to tell where it is from.
        #expect(ReleaseDigest.read(answer(source: "effort"), notes: changes) == .unreadable)
        #expect(ReleaseDigest.read(answer(title: ""), notes: changes) == .unreadable)
        let made = ["kind": "model", "title": "없는 것", "line": "없습니다.", "source": "Added a time machine to every session"]
        #expect(try #require(read(answer(others: [made]))).others.isEmpty)
    }

    @Test(arguments: [
        ("change", "164", "32", true), ("change", "64", "32", false), ("change", "164", "", false), ("value", "2.1.9", "", true),
        ("value", "2.1", "", false), ("value", "1.9", "", false), ("value", "", "", false), ("keys", "Ctrl+X O", "", true), ("command", "codex exe", "", false),
        ("command", "--effort", "", true),
    ])
    func drawsOnlyValuesOfTheChangeLog(type: String, after: String, before: String, isDrawn: Bool) throws {
        let digest = try #require(read(answer(type: type, items: [item(after, before: before)])))
        #expect((digest.visual != nil) == isDrawn)
    }

    @Test func takesAWholeLineHoweverShort() {
        let notes = "## What's changed\n\n- Fix typo\n"
        func outcome(_ source: String) -> DigestOutcome { ReleaseDigest.read(answer(source: source, items: []), notes: notes) }
        #expect(outcome("- Fix typo") != .unreadable && outcome("Fix `typo`") != .unreadable)
        #expect(outcome("typo") == .unreadable && outcome("") == .unreadable && outcome("-") == .unreadable)
    }

    @Test(arguments: [("cd out && rm -rf *", false), ("sudo codex", false), ("codex confirm", true)])
    func neverDrawsACommandThatDeletes(command: String, isDrawn: Bool) throws {
        let line = "Improved auto mode to check a command such as `\(command)` before it runs"
        let outcome = ReleaseDigest.read(answer(source: line, items: [item(command, source: line)]), notes: "- " + line)
        guard case .digest(let digest) = outcome else { Issue.record("no digest"); return }
        #expect((digest.visual != nil) == isDrawn)
    }

    @Test func oneWrongValueHidesTheWholePicture() throws {
        #expect(try #require(read(answer(items: [item("codex exec"), item("codex fly")]))).visual == nil)
        #expect(try #require(read(answer(items: []))).visual == nil)
        #expect(try #require(read(answer(items: [item("codex exec", source: "Added a time machine to it")]))).visual == nil)
    }

    @Test func setsApartOnlyNamesTheChangeLogHas() throws {
        let digest = try #require(read(answer(title: "`--effort`와 `--speed`", details: ["`codex review`"], fixes: ["`/import` 문제", "2", "3", "4"])))
        #expect(digest.title == "`--effort`와 --speed")
        #expect(digest.details == ["`codex review`"])
        #expect(digest.fixes == ["/import 문제", "2", "3"])
    }

    @Test func tellsARefusalFromAnAnswerItDoesNotKnow() {
        #expect(ReleaseDigest.read(answer(isError: true), notes: changes) == .refused)
        #expect(ReleaseDigest.read(Data(#"{"is_error":true,"result":"limit"}"#.utf8), notes: changes) == .refused)
        #expect(ReleaseDigest.read(Data(#"{"is_error":true,"subtype":"error_max_structured_output_retries"}"#.utf8), notes: changes) == .unreadable)
        #expect(ReleaseDigest.read(Data(#"{"is_error":false,"result":"text"}"#.utf8), notes: changes) == .unreadable)
        #expect(ReleaseDigest.read(Data("not json".utf8), notes: changes) == .unreadable)
    }

    // MARK: What is asked

    @Test func cutsALongChangeLogAtALine() {
        #expect(DigestRequest.input(changes) == changes)
        let line = "- 한 줄에 글자가 조금 있습니다\n"
        let cut = DigestRequest.input(String(repeating: line, count: 3_000))
        #expect(cut.utf8.count <= DigestRequest.maxInput && cut.utf8.count > DigestRequest.maxInput - 100)
        #expect((cut + "\n").replacing(line, with: "").isEmpty)
    }

    @Test func givesTheModelNoToolsAndNoSettings() throws {
        let arguments = DigestRequest.arguments(.gptCLI, "0.180.0", isSmall: false)
        func value(_ option: String) -> String? { arguments.firstIndex(of: option).map { arguments[$0 + 1] } }
        #expect(value("--model") == "sonnet" && value("--effort") == "medium")
        #expect(value("--tools") == "" && value("--setting-sources") == "")
        #expect(["-p", "--safe-mode", "--strict-mcp-config", "--no-session-persistence"].allSatisfy(arguments.contains))
        #expect(arguments.last == "Turn the change log of GPT CLI 0.180.0 into the card.")
        // `Process` takes Hangul apart on the way, and `==` calls the two the same, so only the bytes tell.
        #expect(arguments.allSatisfy { $0.utf8.allSatisfy { $0 < 128 } })
        let written = try #require(value("--json-schema"))
        let schema = try #require(JSONSerialization.jsonObject(with: Data(written.utf8)) as? [String: Any])
        #expect(Set(try #require(schema["required"] as? [String])) == ["kind", "title", "line", "source", "visual", "details", "others", "fixes"])
    }

    /// With fewer than three changes there are no next two, and the model must not have to make them up.
    @Test func asksForTheNextTwoOnlyWhenThereAreThree() throws {
        /// The fewest of the next two, and of the things to draw.
        func least(isSmall: Bool) throws -> [Int?] {
            let schema = try #require(JSONSerialization.jsonObject(with: Data(DigestRequest.schema(isSmall: isSmall).utf8)) as? [String: Any])
            let properties = schema["properties"] as? [String: Any], drawn = (properties?["visual"] as? [String: Any])?["properties"] as? [String: Any]
            return [properties?["others"], drawn?["items"]].map { ($0 as? [String: Any])?["minItems"] as? Int }
        }
        #expect(try least(isSmall: false) == [2, 1] && least(isSmall: true) == [0, 0])
        let program = try Program()
        for (notes, isSmall) in [(changes, false), ("- One\n- Two\n", true)] {
            _ = program.programs.digest(.claudeCode, "2.1.358", notes: notes)
            #expect(program.log.contains("name each change once") == isSmall)
        }
    }

    // MARK: The program

    /// A stand-in for Claude Code that notes how it was started.
    private final class Program {
        let folder = FileManager.default.temporaryDirectory.appending(path: "digest-\(UUID().uuidString)")
        let path: String
        var log: String { (try? String(contentsOf: folder.appending(path: "log"), encoding: .utf8)) ?? "" }
        var input: String? { try? String(contentsOf: folder.appending(path: "input"), encoding: .utf8) }

        /// - Parameter signIn: what `auth status` prints, and its exit code.
        init(signIn: String = #"{"loggedIn":true,"authMethod":"claude.ai","email":"someone@example.com","orgName":"Example"}"#, exit code: Int = 0,
             digest: String = "/bin/cat \"$dir/answer\"") throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try answer().write(to: folder.appending(path: "answer"))
            try Data(signIn.utf8).write(to: folder.appending(path: "signin"))
            path = try usageScript(#"""
                dir='\#(folder.path)'
                { echo "== $1"; echo "cwd=$(pwd)"; env | sed 's/^/env /'; for each in "$@"; do printf 'arg %s\n' "$each"; done; } >> "$dir/log"
                case "$1" in
                  --version) echo '2.1.358 (Claude Code)' ;;
                  auth) /bin/cat "$dir/signin"; exit \#(code) ;;
                  -p) /bin/cat > "$dir/input"; \#(digest) ;;
                esac
                """#)
        }

        deinit {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(atPath: path)
        }

        var programs: ToolPrograms {
            ToolPrograms(home: "/Users/someone", verify: { _, team in team == "TEAM" }, source: { [path] _ in
                UsageSource(account: "T", dialect: .sdkControl, executables: [path], team: "TEAM")
            })
        }
    }

    @Test func writesADigestWithThePersonsProgram() throws {
        let program = try Program()
        guard case .digest(let digest) = program.programs.digest(.gptCLI, "0.180.0", notes: changes) else { Issue.record("no digest"); return }
        #expect(digest.title == "추론 강도를 정합니다")
        #expect(program.input == changes)
        // The sign-in is asked first, every time.
        #expect(program.log.components(separatedBy: "\n").filter { $0.hasPrefix("== ") } == ["== auth", "== -p"])
    }

    @Test func startsEveryProgramTheSameWay() throws {
        setenv("ANTHROPIC_API_KEY", "not-a-key", 1)
        defer { unsetenv("ANTHROPIC_API_KEY") }
        let program = try Program()
        #expect(program.programs.installedVersion(.claudeCode) == "2.1.358")
        #expect(program.programs.connection() == .ready)
        _ = program.programs.digest(.claudeCode, "2.1.358", notes: changes)

        let runs = program.log.components(separatedBy: "== ").dropFirst()
        #expect(runs.count == 4)
        for run in runs {
            let lines = run.components(separatedBy: "\n")
            #expect(lines.contains("cwd=/"))
            // The shell adds the last three itself.
            let names = Set(lines.filter { $0.hasPrefix("env ") }.map { $0.dropFirst(4).prefix { $0 != "=" } }).subtracting(["PWD", "SHLVL", "_"])
            #expect(names == ["PATH", "HOME", "USER", "TMPDIR", "LANG", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"])
            #expect(lines.contains("env HOME=/Users/someone"))
        }
        func arguments(_ run: String) -> String { run.components(separatedBy: "\narg ").dropFirst().joined(separator: "\u{1}").trimmingCharacters(in: .newlines) }
        #expect(runs.map(arguments) == [["--version"], ["auth", "status", "--json"], ["auth", "status", "--json"],
                                        DigestRequest.arguments(.claudeCode, "2.1.358", isSmall: false)].map { $0.joined(separator: "\u{1}") })
    }

    @Test(arguments: [
        (#"{"loggedIn":true,"authMethod":"claude.ai"}"#, 0, .ready), (#"{"loggedIn":false,"authMethod":"none"}"#, 1, .signedOut),
        (#"{"loggedIn":true,"authMethod":"api_key"}"#, 0, .notSubscription), (#"{"loggedIn":true,"authMethod":"api_key_helper"}"#, 0, .notSubscription),
        (#"{"loggedIn":true}"#, 0, .notSubscription), (#"{"signedIn":true}"#, 0, .unknown), ("", 1, .unknown),
    ] as [(String, Int, ClaudeConnection)])
    func writesOnlyWithASubscription(signIn: String, code: Int, connection: ClaudeConnection) throws {
        let program = try Program(signIn: signIn, exit: code)
        #expect(program.programs.connection() == connection)
        let outcome = program.programs.digest(.claudeCode, "2.1.358", notes: changes)
        if connection == .ready {
            guard case .digest = outcome else { Issue.record("no digest"); return }
        } else {
            #expect(outcome == .notConnected(connection))
            #expect(!program.log.contains("== -p") && program.input == nil)
        }
    }

    @Test func runsNoProgramOfAnotherSigner() throws {
        let program = try Program()
        var programs = program.programs
        programs.verify = { _, _ in false }
        #expect(programs.connection() == .missing)
        #expect(programs.installedVersion(.claudeCode) == nil)
        #expect(programs.digest(.claudeCode, "2.1.358", notes: changes) == .notConnected(.missing))
        #expect(program.log.isEmpty)
    }

    @Test func givesUpOnAProgramThatFailsOrHangs() throws {
        let failing = try Program(digest: "exit 1"), refusing = try Program(digest: #"echo '{"is_error":true}'; exit 1"#)
        let hanging = try Program(digest: "exec /bin/sleep 30")
        #expect(failing.programs.digest(.claudeCode, "1.0.0", notes: changes) == .unreadable)
        #expect(refusing.programs.digest(.claudeCode, "1.0.0", notes: changes) == .refused)
        var programs = hanging.programs
        programs.digestTimeout = .milliseconds(500)
        let started = Date.now
        #expect(programs.digest(.claudeCode, "1.0.0", notes: changes) == .unreadable)
        #expect(Date.now.timeIntervalSince(started) < 5)
        // All three were started, so none of these is the answer for a program that is not there.
        #expect([failing, refusing, hanging].allSatisfy { $0.log.contains("== -p") })
    }
}
