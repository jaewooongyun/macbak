import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What gh says about this Mac, read each time the sheet opens.
struct GitHubStatus: Equatable, Sendable {
    var found = true
    var account = GitHubCLI.Account.unknown
    var supportsAttach = false
    var canAttach = false

    static func read(_ gh: GitHubCLI?) async -> GitHubStatus {
        guard let gh else { return GitHubStatus(found: false) }
        return await Task.detached {
            let account = gh.account()
            guard case .signedIn = account else { return GitHubStatus(account: account) }
            async let supports = gh.supportsAttach()
            async let can = gh.canAttach()
            return GitHubStatus(account: account, supportsAttach: await supports, canAttach: await can)
        }.value
    }

    func route(attachments: Bool) -> GitHubCLI.Route {
        GitHubCLI.route(gh: found, account: account, attachments: attachments, supportsAttach: supportsAttach, canAttach: canAttach)
    }

    var login: String? {
        if case .signedIn(let name) = account { name } else { nil }
    }
}

/// The issue report: a form that posts a public GitHub issue with the person's gh, or fills the browser's new-issue page
/// when gh cannot. The draft outlives the sheet.
struct IssueSheet: View {
    var width: CGFloat = 560
    var repository = AppInfo.repository
    /// The snapshots' state; nil reads gh when the sheet opens.
    var preset: GitHubStatus?
    var presetCode: String?
    var presetWaiting = false

    @Environment(IssueDraft.self) private var draft
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    /// The sheet's own window, whose parent is the main window the pictures are taken of.
    @State private var hostWindow: NSWindow?
    @State private var status: GitHubStatus?
    @State private var login = GitHubLogin()
    @State private var code: String?
    @State private var waiting = false
    /// One line above the buttons: a refused file, a changed account, or what the browser hand-off left to do.
    @State private var note: String?
    @State private var importing = false

    private var gh: GitHubCLI? {
        guard let repository, let path = GitHubCLI.find() else { return nil }
        return GitHubCLI(path: path, repository: repository)
    }

    var body: some View {
        Group {
            switch draft.stage {
            case .form: form
            case .login: loginPage
            case .posting: posting
            case .result(let outcome): result(outcome)
            }
        }
        .padding(24)
        .frame(width: width)
        .interactiveDismissDisabled(draft.stage == .posting)
        .background(HostWindowReader { hostWindow = $0 })
        .onAppear {
            code = presetCode
            waiting = presetWaiting
            if let preset { status = preset } else { refresh() }
        }
        .onDisappear {
            login.cancel()
            if draft.stage == .login { draft.stage = .form }
        }
    }

    private func refresh() {
        let gh = gh
        Task { status = await GitHubStatus.read(gh) }
    }

    private var route: GitHubCLI.Route? {
        status?.route(attachments: !draft.attachments.isEmpty)
    }

    // MARK: Form

    private var form: some View {
        @Bindable var draft = draft
        return VStack(alignment: .leading, spacing: 16) {
            SheetHeader(eyebrow: "GitHub 공개 이슈", tint: .orange,
                        info: "누구나 볼 수 있는 글입니다. 회사 이름과 개인 경로, 파일 이름은 빼고 쓰면 됩니다.", title: "문제 보고") {
                Button(action: openBrowser) {
                    HStack(spacing: 3) {
                        Text("브라우저에서 열기")
                        Image(systemName: "arrow.up.right")
                    }
                }
                .buttonStyle(.borderless)
                .disabled(repository == nil)
            }
            Picker("종류", selection: $draft.kind) {
                ForEach(IssueDraft.Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)
            FieldBox("제목") {
                TextField("제목", text: $draft.title).textFieldStyle(.roundedBorder).labelsHidden()
            }
            FieldBox("내용") {
                TextEditor(text: $draft.body)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                    .frame(height: 96)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            }
            attachments
            VStack(alignment: .leading, spacing: 4) {
                Divider()
                HStack(spacing: 6) {
                    Text("앱 · 시스템 정보 붙이기")
                    InfoButton(text: "아래 한 줄만 붙입니다. 경로와 검사 결과, 앱과 시뮬레이터 이름은 붙이지 않습니다.")
                    Spacer(minLength: 8)
                    Toggle("앱 · 시스템 정보 붙이기", isOn: $draft.includesSystemInfo).labelsHidden().toggleStyle(.switch)
                }
                .padding(.top, 8)
                Text(SystemInfo.line)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .opacity(draft.includesSystemInfo ? 1 : 0.4)
            }
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                footerStatus
                Spacer(minLength: 8)
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(route == .browser ? "브라우저에서 열기" : "올리기", action: post)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canPost || route == nil || repository == nil)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { add(urls) }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in add([url]) }
                }
            }
            return true
        }
        .onPasteCommand(of: [.fileURL, .png, .tiff]) { _ in paste() }
    }

    private var attachments: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("첨부").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                InfoButton(text: "이미지와 동영상은 각각 10 MB까지 올릴 수 있습니다(PNG, JPG, GIF, SVG, MP4, MOV, WebM). 끌어 놓거나 ⌘V로 붙여도 됩니다. 첨부도 공개되니 회사 이름과 경로, 알림이 찍히지 않았는지 한 번 보면 좋습니다. 브라우저에서 이어 쓰면 파일은 직접 끌어 놓아야 합니다.")
            }
            let rows = VStack(spacing: 0) {
                ForEach(draft.attachments) { attachment in
                    if attachment.id != draft.attachments.first?.id { Divider() }
                    AttachmentRow(attachment: attachment) { draft.remove(attachment.id) }
                }
            }
            // Past four rows (44 pt each) the list scrolls, so ten attachments leave the buttons below on screen; the
            // half row showing says there is more.
            if draft.attachments.count > 4 {
                ScrollView { rows }.frame(height: 200)
            } else if !draft.attachments.isEmpty {
                rows
            }
            HStack(spacing: 8) {
                Button { importing = true } label: { Label("이미지 · 동영상", systemImage: "plus") }
                Button(action: startCapture) { Label("화면 찍기 · 기록", systemImage: "camera.viewfinder") }
                    .disabled(hostWindow?.sheetParent == nil)
            }
        }
    }

    @ViewBuilder private var footerStatus: some View {
        if let status, let route {
            switch route {
            case .gh:
                Text("**@\(status.login ?? "")** 계정으로 올립니다").font(.caption).foregroundStyle(.secondary)
            case .login:
                Text("올리기 전에 GitHub에 로그인합니다").font(.caption).foregroundStyle(.secondary)
            case .browser:
                HStack(spacing: 4) {
                    Text(status.login == nil ? "브라우저에서 이어 씁니다" : "첨부는 브라우저에서 올립니다")
                        .font(.caption).foregroundStyle(.secondary)
                    InfoButton(text: browserReason(status))
                }
            }
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("GitHub 계정을 확인하는 중").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func browserReason(_ status: GitHubStatus) -> String {
        let after = "올리면 브라우저의 새 이슈 창에 글을 채우고 첨부가 든 폴더를 Finder에서 엽니다."
        if !status.found { return "이 Mac에 GitHub CLI(gh)가 없어 앱에서 바로 올릴 수 없습니다. " + after }
        if status.login == nil { return "gh에서 로그인한 계정을 읽지 못했습니다. " + after }
        if !status.supportsAttach { return "이 Mac의 gh는 첨부를 올리지 못하는 판입니다. gh를 업데이트하면 앱에서 바로 올립니다. " + after }
        return "gh는 저장소에 쓰기 권한이 있는 계정만 첨부를 올립니다. " + after
    }

    // MARK: Login

    private var loginPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(eyebrow: "문제 보고", tint: .orange, title: "GitHub 로그인")
            HStack(spacing: 6) {
                Text("브라우저에서 아래 코드를 넣고 승인하면 됩니다")
                InfoButton(text: "이 Mac의 gh로 로그인하고 그 로그인은 gh에 남습니다. 승인하면 양식으로 돌아와 올릴 계정을 보여 줍니다.")
            }
            ZStack {
                if let code {
                    Text(code).font(.system(size: 34, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(code.map { "일회용 코드 \($0)" } ?? "코드를 받는 중")
            if waiting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("GitHub에서 승인을 기다리는 중").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Button("로그인 없이 브라우저에서 이어 쓰기") {
                    stopLogin()
                    openBrowser()
                }
                .buttonStyle(.link)
                Spacer(minLength: 8)
                Button("돌아가기", action: stopLogin).keyboardShortcut(.cancelAction)
                if !waiting {
                    Button("코드 복사하고 GitHub 열기", action: copyCodeAndOpen)
                        .keyboardShortcut(.defaultAction)
                        .disabled(code == nil)
                }
            }
        }
    }

    // MARK: Posting and result

    private var posting: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(eyebrow: "GitHub 공개 이슈", tint: .orange, title: "문제 보고")
            VStack(alignment: .leading, spacing: 8) {
                Text(draft.attachments.isEmpty ? "올리는 중" : "첨부 \(draft.attachments.count)개 올리는 중")
                ProgressView().progressViewStyle(.linear)
            }
        }
    }

    private func result(_ outcome: GitHubCLI.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch outcome {
            case .posted(let url):
                SheetHeader(eyebrow: "GitHub 공개 이슈", tint: .orange, title: "이슈를 올렸습니다")
                IssueLink(url: url)
                HStack(spacing: 8) {
                    Spacer()
                    Button("닫기") {
                        draft.clear()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .partly(let url):
                SheetHeader(eyebrow: "GitHub 공개 이슈", tint: .orange, title: "이슈를 올렸습니다")
                IssueLink(url: url)
                HStack(spacing: 6) {
                    Text("첨부 일부는 빠졌을 수 있습니다").foregroundStyle(.secondary)
                    InfoButton(text: "올라간 이슈에서 첨부를 확인하십시오. 빠진 파일은 Finder에서 이슈 창으로 끌어 놓으면 됩니다. 사본은 하루 뒤 지웁니다.")
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Finder에서 보기") {
                        draft.touch()
                        NSWorkspace.shared.activateFileViewerSelecting(draft.attachments.filter { !$0.tooLarge }.map(\.url))
                    }
                    Button("닫기") {
                        draft.clear(keepingFiles: true)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .unconfirmed:
                SheetHeader(eyebrow: "GitHub 공개 이슈", tint: .orange, title: "올라갔는지 확인하지 못했습니다")
                HStack(spacing: 6) {
                    Text("다시 올리기 전에 GitHub에서 확인하십시오").foregroundStyle(.secondary)
                    InfoButton(text: "GitHub에 이미 올라갔을 수 있습니다. 같은 글이 두 번 올라가지 않게 먼저 확인하십시오. 양식으로 돌아가면 글은 그대로 있습니다.")
                }
                HStack(spacing: 8) {
                    Spacer()
                    if let repository {
                        Button("GitHub에서 확인") {
                            let page = status?.login.flatMap { GitHubCLI.checkURL(repository: repository, login: $0) }
                                ?? URL(string: "https://github.com/\(repository)/issues")
                            if let page { NSWorkspace.shared.open(page) }
                        }
                    }
                    Button("양식으로") { draft.stage = .form }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    // MARK: Actions

    private func post() {
        note = nil
        switch route {
        case .gh:
            guard let gh, let name = status?.login else { return }
            Task {
                if case .accountChanged = await draft.post(with: gh, as: name) {
                    status = await GitHubStatus.read(gh)
                    note = "gh 계정이 바뀌었습니다. 아래 계정을 확인하고 다시 누르십시오"
                }
            }
        case .login: startLogin()
        case .browser: openBrowser()
        case nil: break
        }
    }

    /// Folds the sheet away for the capture bar; its '돌아가기' brings the sheet back.
    private func startCapture() {
        guard let window = hostWindow?.sheetParent else { return }
        CaptureBar.show(over: window, draft: draft, navigation: navigation)
        dismiss()
    }

    private func startLogin() {
        guard let gh else { return }
        code = nil
        waiting = false
        draft.stage = .login
        login.start(gh, code: { code = $0 }, end: { succeeded in
            waiting = false
            Task {
                status = await GitHubStatus.read(gh)
                draft.stage = .form
                if !succeeded { note = "로그인하지 못했습니다" }
            }
        })
    }

    private func stopLogin() {
        login.cancel()
        waiting = false
        draft.stage = .form
    }

    private func copyCodeAndOpen() {
        guard let code, let device = URL(string: "https://github.com/login/device") else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        NSWorkspace.shared.open(device)
        waiting = true
    }

    /// The new-issue page with the title and text; attachments wait in Finder to be dragged in.
    private func openBrowser() {
        guard let repository, let link = GitHubCLI.browserURL(repository: repository, title: draft.title, body: draft.text) else { return }
        var lines: [String] = []
        if link.copyText {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(draft.text, forType: .string)
            lines.append("내용은 복사해 두었습니다. 붙여 넣으면 됩니다")
        }
        let files = draft.attachments.filter { !$0.tooLarge }.map(\.url)
        if !files.isEmpty {
            draft.touch()
            NSWorkspace.shared.activateFileViewerSelecting(files)
            lines.append("첨부는 Finder 창에서 이슈 창으로 끌어 놓으면 됩니다")
        }
        NSWorkspace.shared.open(link.url)
        note = lines.isEmpty ? "브라우저에서 열었습니다" : lines.joined(separator: ". ")
    }

    private func add(_ urls: [URL]) {
        for url in urls {
            if let refusal = draft.add(url) { note = Self.text(refusal) }
        }
    }

    /// ⌘V: copied files, or a copied picture as a PNG.
    private func paste() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            add(urls)
            return
        }
        guard let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let file = draft.newFileURL(extension: "png")
        guard (try? png.write(to: file)) != nil else { return }
        if let refusal = draft.adopt(file) { note = Self.text(refusal) }
    }

    private static func text(_ refusal: IssueDraft.Refusal) -> String {
        switch refusal {
        case .format: "PNG, JPG, GIF, SVG, MP4, MOV, WebM만 붙일 수 있습니다"
        case .count: "첨부는 \(IssueDraft.maxAttachments)개까지입니다"
        case .unreadable: "파일을 읽지 못했습니다"
        }
    }
}

/// A small label above a field, like the form's other titles.
private struct FieldBox<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content
        }
    }
}

/// The posted issue as `owner/repo #42`, opening it on GitHub.
private struct IssueLink: View {
    let url: URL

    var body: some View {
        let parts = url.pathComponents
        let name = parts.count >= 5 ? "\(parts[1])/\(parts[2]) #\(parts[4])" : url.absoluteString
        Link(destination: url) {
            HStack(spacing: 6) {
                Text(name).font(.title3.weight(.medium).monospacedDigit())
                Image(systemName: "arrow.up.right")
            }
        }
    }
}

private struct AttachmentRow: View {
    let attachment: IssueDraft.Attachment
    let remove: () -> Void

    @MainActor private static let thumbnails = NSCache<NSURL, NSImage>()

    var body: some View {
        HStack(spacing: 10) {
            thumbnail
                .frame(width: 48, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.name).font(.callout.weight(.medium))
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(attachment.tooLarge ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            Button(action: remove) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(attachment.name) 빼기")
        }
        .padding(.vertical, 6)
    }

    private var detail: String {
        // Decimal units, as GitHub counts its 10 MB.
        let size = attachment.bytes < 1_000_000 ? "\(max(1, attachment.bytes / 1_000)) KB"
            : (Double(attachment.bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " MB"
        return "\(attachment.isVideo ? "동영상" : "이미지") · \(size)" + (attachment.tooLarge ? " · 10 MB 넘음" : "")
    }

    @ViewBuilder private var thumbnail: some View {
        if !attachment.isVideo, !attachment.tooLarge, let image = image {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: attachment.isVideo ? "play.fill" : "photo").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var image: NSImage? {
        let key = attachment.url as NSURL
        if let cached = Self.thumbnails.object(forKey: key) { return cached }
        guard let loaded = NSImage(contentsOf: attachment.url) else { return nil }
        Self.thumbnails.setObject(loaded, forKey: key)
        return loaded
    }
}
