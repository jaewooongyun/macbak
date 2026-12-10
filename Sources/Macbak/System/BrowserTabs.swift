import Foundation

/// The tabs a browser has open, read and closed through the browser's own scripting, and only when a person asks.
/// - Important: Titles and addresses are shown on screen and never kept, logged or written anywhere. They never go into
///   a command's arguments, which process auditing may record: the closing script carries them on standard input. The
///   first request makes macOS ask whether Macbak may control that browser; until that is allowed nothing is read.
/// - Note: Scripting tells no tab's memory, and page processes tell no tab: the list is for closing tabs a person
///   recognises, beside the page processes sized on the map. Safari's tabs have no id, only a position in their window,
///   so a Safari tab closes only while the tab at that position still has the same address and title; a Chromium tab,
///   found by its id, while it has the same address. Texts travel as code points and are compared as such.
enum BrowserTabs {
    /// Safari's terms (tabs by position, `name`) or Chromium's (tabs by id, `title`).
    enum Dialect: Sendable, Equatable {
        case safari, chromium

        var titleTerm: String { self == .safari ? "name" : "title" }
    }

    struct Tab: Identifiable, Sendable, Equatable {
        let window: String
        /// Safari: the tab's position in its window; Chromium: the tab's id.
        let key: String
        let title: String
        let url: String
        var id: String { window + "/" + key }
    }

    enum Failure: Error, Equatable {
        case notAllowed
        case failed(String)

        var text: String {
            switch self {
            case .notAllowed: "이 브라우저를 제어할 권한이 없습니다 · 시스템 설정 > 개인정보 보호 및 보안 > 자동화에서 Macbak의 브라우저를 켜 주세요"
            case .failed(let detail): "탭을 읽지 못했습니다 (\(detail))"
            }
        }
    }

    /// What one close request did.
    struct Closed: Equatable, Sendable {
        var closed = 0
        /// Still open, now showing another address (or, in Safari, title).
        var changed = 0
        /// No longer where it was: closed, or its window gone.
        var missing = 0
        /// There, but its address could not be read or it would not close.
        var failed = 0

        var text: String {
            var parts = ["탭 \(closed)개를 닫았습니다"]
            if changed > 0 { parts.append("\(changed)개는 주소나 제목이 바뀌어 두었습니다") }
            if missing > 0 { parts.append("\(missing)개는 이미 없었습니다") }
            if failed > 0 { parts.append("\(failed)개는 닫지 못했습니다") }
            return parts.joined(separator: " · ")
        }
    }

    /// Safari by its bundle id; another browser whose pages are Chromium renderers speaks Chromium's terms.
    nonisolated static func dialect(bundleID: String?, pages: [PageProcesses.Page]) -> Dialect? {
        guard let bundleID, isPlainID(bundleID) else { return nil }
        if bundleID.hasPrefix("com.apple.Safari") { return .safari }
        return pages.contains { $0.path.hasSuffix(" Helper (Renderer)") } ? .chromium : nil
    }

    /// Only letters, digits, dots and dashes go into a script; anything else is never asked.
    nonisolated static func isPlainID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    static let unit = "\u{1F}", record = "\u{1E}"

    /// A text as its code points, comma-separated: only digits and commas, so it can neither break a row nor a script,
    /// and two texts compare equal only when every code point does.
    static let codesHandler = ["on codes(s)", "set c to id of s", "if class of c is integer then set c to {c}",
                               "set AppleScript's text item delimiters to \",\"", "set out to c as text",
                               "set AppleScript's text item delimiters to \"\"", "return out", "end codes"]

    /// A failure to control the browser at all goes to the outer handler; any other ends only that step.
    static let rethrowDenied = "if n is -1743 then error m number n"

    /// Every tab of every window, one record each: window, key, and its title and address as code points.
    nonisolated static func listScript(_ bundleID: String, _ dialect: Dialect) -> [String] {
        let key = dialect == .safari ? "(i as text)" : "(id of t as text)"
        return codesHandler + ["on run", "set u to (ASCII character 31)", "set r to (ASCII character 30)", "set out to \"\"",
                "try", "tell application id \"\(bundleID)\"",
                "repeat with w in windows", "try", "set wid to (id of w as text)", "set i to 0",
                "repeat with t in tabs of w", "set i to i + 1", "try",
                "set out to out & wid & u & \(key) & u & my codes(\(dialect.titleTerm) of t as text) & u & my codes(URL of t as text) & r",
                "on error m number n", rethrowDenied, "end try", "end repeat",
                "on error m number n", rethrowDenied, "end try", "end repeat", "end tell", "return \"ok\" & r & out",
                "on error errorText number errorNumber", "return \"error \" & errorNumber", "end try", "end run"]
    }

    /// A text's code points as the script writes them.
    nonisolated static func codes(_ text: String) -> String {
        text.unicodeScalars.map { String($0.value) }.joined(separator: ",")
    }

    /// The text from code points as the script writes them; nil when they are not.
    nonisolated static func text(codes: String) -> String? {
        if codes.isEmpty { return "" }
        var scalars = String.UnicodeScalarView()
        for part in codes.split(separator: ",", omittingEmptySubsequences: false) {
            guard part.count <= 7, let value = UInt32(part), let scalar = Unicode.Scalar(value) else { return nil }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// Closes each tab only while the tab it points at still has exactly that address, and in Safari, whose tabs have
    /// only a position, that title too: compared code point by code point. From the last back, so Safari's earlier
    /// positions stay right. Counts what closed, what changed, what was gone and what failed.
    nonisolated static func closeScript(_ tabs: [Tab], bundleID: String, dialect: Dialect) -> [String] {
        var lines = codesHandler + ["on run", "set closed to 0", "set changed to 0", "set missing to 0", "set failed to 0",
                                    "try", "tell application id \"\(bundleID)\""]
        for tab in ordered(tabs).reversed() {
            let pick = dialect == .safari ? "set t to tab \(tab.key) of window id \(tab.window)" : "set t to tab id \(tab.key) of window id \(tab.window)"
            var same = "(my codes(URL of t as text)) is \"\(codes(tab.url))\""
            if dialect == .safari { same += " and (my codes(name of t as text)) is \"\(codes(tab.title))\"" }
            lines += ["try", pick, "set found to true",
                      "on error m number n", rethrowDenied, "set found to false",
                      "if n is -1728 or n is -1719 then", "set missing to missing + 1", "else", "set failed to failed + 1", "end if", "end try",
                      "if found then", "try",
                      "if \(same) then", "close t", "set closed to closed + 1", "else", "set changed to changed + 1", "end if",
                      // Closed or its window gone since it was found: missing, not a failure.
                      "on error m number n", rethrowDenied,
                      "if n is -1728 or n is -1719 then", "set missing to missing + 1", "else", "set failed to failed + 1", "end if",
                      "end try", "end if"]
        }
        return lines + ["end tell", "return \"ok \" & closed & \" \" & changed & \" \" & missing & \" \" & failed",
                        "on error errorText number errorNumber", "return \"error \" & errorNumber", "end try", "end run"]
    }

    /// Within a window, Safari's positions in ascending order; the close script works from the last back.
    nonisolated static func ordered(_ tabs: [Tab]) -> [Tab] {
        tabs.sorted { ($0.window, Int($0.key) ?? 0) < ($1.window, Int($1.key) ?? 0) }
    }

    /// The tabs from the script's reply. Windows and keys are numbers and texts are code points; a row that is not, or
    /// two rows for one tab, make the whole list refused, since closing goes by them.
    nonisolated static func parse(_ reply: String) -> Result<[Tab], Failure> {
        let records = reply.components(separatedBy: record)
        guard let head = records.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { return .failure(.failed("응답 없음")) }
        if head == "error -1743" { return .failure(.notAllowed) }
        guard head == "ok" else { return .failure(.failed(head.isEmpty ? "응답 없음" : head)) }
        var tabs: [Tab] = []
        for line in records.dropFirst() where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fields = line.components(separatedBy: unit)
            guard fields.count == 4, isNumber(fields[0]), isNumber(fields[1]),
                  let title = text(codes: fields[2]), let url = text(codes: fields[3]) else { return .failure(.failed("목록이 온전하지 않음")) }
            tabs.append(Tab(window: fields[0], key: fields[1], title: title, url: url))
        }
        guard Set(tabs.map(\.id)).count == tabs.count else { return .failure(.failed("같은 탭이 두 번 나옴")) }
        return .success(tabs)
    }

    nonisolated static func isNumber(_ text: String) -> Bool {
        !text.isEmpty && text.count < 20 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The reply of the close script.
    nonisolated static func parseClosed(_ reply: String) -> Result<Closed, Failure> {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "error -1743" { return .failure(.notAllowed) }
        let parts = text.split(separator: " ")
        guard parts.count == 5, parts[0] == "ok", let closed = Int(parts[1]), let changed = Int(parts[2]), let missing = Int(parts[3]),
              let failed = Int(parts[4]) else {
            return .failure(.failed(text.isEmpty ? "응답 없음" : text))
        }
        return .success(Closed(closed: closed, changed: changed, missing: missing, failed: failed))
    }

    /// Blocks until the browser answers, up to a minute (the first time macOS asks the person); call it off the main actor.
    nonisolated static func list(bundleID: String, dialect: Dialect) -> Result<[Tab], Failure> {
        guard isPlainID(bundleID) else { return .failure(.failed("알 수 없는 앱")) }
        guard let reply = Command.run("/usr/bin/osascript", listScript(bundleID, dialect).flatMap { ["-e", $0] }, timeout: .seconds(60),
                                      // Code points take about three times the bytes of the text they stand for.
                                      maxBytes: 16_000_000), reply.status == 0 else { return .failure(.failed("응답 없음")) }
        return parse(String(decoding: reply.stdout, as: UTF8.self))
    }

    /// Closes `tabs`, the script read from standard input so no address shows in a command line.
    nonisolated static func close(_ tabs: [Tab], bundleID: String, dialect: Dialect) -> Result<Closed, Failure> {
        guard isPlainID(bundleID), tabs.allSatisfy({ isNumber($0.window) && isNumber($0.key) }) else { return .failure(.failed("알 수 없는 탭")) }
        let script = closeScript(tabs, bundleID: bundleID, dialect: dialect).joined(separator: "\n")
        guard let reply = Command.run("/usr/bin/osascript", ["-"], timeout: .seconds(60), input: Data(script.utf8)), reply.status == 0 else {
            return .failure(.failed("응답 없음"))
        }
        return parseClosed(String(decoding: reply.stdout, as: UTF8.self))
    }
}
