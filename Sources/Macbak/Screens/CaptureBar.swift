import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI

// MARK: - Session

/// Taking pictures and recordings of the main window for an issue report. The sheet folds away and a small bar stays at
/// the bottom of the window while the person moves around the app; '돌아가기' brings the sheet back with what was taken.
@MainActor
@Observable
final class CaptureSession {
    enum Mode: Hashable { case photo, record }
    enum Permission: Equatable { case ask, waiting }

    /// Leaving record mode drops a pending permission wait, so access given later does not start a recording.
    var mode = Mode.photo { didSet { if mode != .record { permission = nil } } }
    private(set) var photos = 0
    private(set) var recordings = 0
    private(set) var isRecording = false
    private(set) var isFinishing = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var bytes: Int64 = 0
    private(set) var countdown: Int?
    private(set) var permission: Permission?
    /// One line instead of the count: a refused file or a picture that could not be taken.
    private(set) var message: String?

    weak var window: NSWindow?
    let draft: IssueDraft
    /// Closes the bar and brings the sheet back.
    var onReturn: () -> Void = {}

    private var recorder: WindowRecorder?
    private var countdownTask: Task<Void, Never>?
    /// Pictures being taken: going back waits for them as for a recording, so none lands after the sheet is back.
    private var snapping = 0
    private var returning = false
    private var returned = false

    init(window: NSWindow?, draft: IssueDraft) {
        self.window = window
        self.draft = draft
    }

    /// The snapshots' states.
    static func fixture(draft: IssueDraft, photos: Int = 0, recording: (TimeInterval, Int64)? = nil, permission: Permission? = nil) -> CaptureSession {
        let session = CaptureSession(window: nil, draft: draft)
        session.photos = photos
        if let recording {
            session.mode = .record
            session.isRecording = true
            (session.elapsed, session.bytes) = recording
        }
        if let permission {
            session.mode = .record
            session.permission = permission
        }
        return session
    }

    var summary: String {
        if let message { return message }
        let parts = [photos > 0 ? "찍은 것 \(photos)장" : nil, recordings > 0 ? "기록 \(recordings)개" : nil].compactMap { $0 }
        return parts.isEmpty ? "찍을 화면으로 가면 됩니다" : parts.joined(separator: " · ")
    }

    /// Takes a picture now, or starts recording; a countdown going is dropped, so it cannot start a second one later.
    func go() {
        cancelCountdown()
        take()
    }

    /// Nothing once the bar is going away.
    private func take() {
        guard !returning else { return }
        switch mode {
        case .photo: snap()
        case .record: record()
        }
    }

    /// The same after three seconds, to open a popover meanwhile.
    func goLater() {
        guard countdown == nil, !returning else { return }
        // Set before the task runs: a second press finds it, and a cancel before the first run leaves nothing behind.
        countdown = 3
        countdownTask = Task {
            for left in stride(from: 3, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                countdown = left
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            countdown = nil
            take()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown = nil
    }

    private func snap() {
        guard let window else { return }
        message = nil
        snapping += 1
        Task {
            defer {
                snapping -= 1
                returnWhenDone()
            }
            guard let png = await WindowPicture.capture(window) else {
                message = "찍지 못했습니다"
                return
            }
            let file = draft.newFileURL(extension: "png")
            guard (try? png.write(to: file)) != nil else {
                message = "찍지 못했습니다"
                return
            }
            switch draft.adopt(file) {
            case nil: photos += 1
            case .count: message = "첨부는 \(IssueDraft.maxAttachments)개까지입니다"
            case .format, .unreadable: message = "찍지 못했습니다"
            }
        }
    }

    private func record() {
        guard !isRecording else { return }
        if CGPreflightScreenCaptureAccess() { startRecording() } else { permission = .ask }
    }

    /// Lists the app in System Settings and opens the pane; recording starts once access is given.
    func openSettings() {
        _ = CGRequestScreenCaptureAccess()
        if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(pane)
        }
        permission = .waiting
        Task {
            while permission == .waiting {
                try? await Task.sleep(for: .seconds(1))
                if permission == .waiting, CGPreflightScreenCaptureAccess() {
                    permission = nil
                    startRecording()
                }
            }
        }
    }

    func cancelPermission() { permission = nil }

    private func startRecording() {
        guard let window, !isRecording else { return }
        message = nil
        let file = draft.newFileURL(extension: "mp4")
        let recorder = WindowRecorder(url: file, progress: { [weak self] elapsed, bytes in
            Task { @MainActor in
                self?.elapsed = elapsed
                self?.bytes = bytes
            }
        }, done: { [weak self] url in
            Task { @MainActor in self?.finished(url) }
        })
        self.recorder = recorder
        isRecording = true
        elapsed = 0
        bytes = 0
        let number = window.windowNumber
        Task {
            do {
                try await recorder.start(windowNumber: number)
            } catch {
                recorder.finish()
            }
        }
    }

    func stopRecording() {
        cancelCountdown()
        guard isRecording, !isFinishing else { return }
        isFinishing = true
        recorder?.finish()
    }

    private func finished(_ url: URL?) {
        isRecording = false
        isFinishing = false
        recorder = nil
        if let url, WindowRecorder.fileSize(url) > 0 {
            switch draft.adopt(url) {
            case nil: recordings += 1
            case .count: message = "첨부는 \(IssueDraft.maxAttachments)개까지입니다"
            case .format, .unreadable: message = "기록하지 못했습니다"
            }
        } else {
            if let url { try? FileManager.default.removeItem(at: url) }
            message = "기록하지 못했습니다"
        }
        returnWhenDone()
    }

    /// Back to the sheet; a recording is finished first and joins the draft.
    func back() {
        returning = true
        cancelCountdown()
        permission = nil
        if isRecording { stopRecording() }
        returnWhenDone()
    }

    /// Brings the sheet back, once, after going back was asked and nothing is still being taken.
    private func returnWhenDone() {
        guard returning, !returned, !isRecording, snapping == 0 else { return }
        returned = true
        onReturn()
    }
}

// MARK: - Picture

enum WindowPicture {
    /// A PNG of the main window as seen, with its popovers and an attached sheet when screen recording is already allowed
    /// (the bar and other windows stay out), or drawn by the window itself when it is not. Never asks for access.
    @MainActor static func capture(_ window: NSWindow) async -> Data? {
        if CGPreflightScreenCaptureAccess() {
            var numbers = [window.windowNumber] + (window.childWindows ?? []).map(\.windowNumber)
            if let sheet = window.attachedSheet { numbers.append(sheet.windowNumber) }
            if let png = await screen(main: window.windowNumber, with: numbers) { return png }
        }
        return drawn(window)
    }

    @MainActor static func drawn(_ window: NSWindow) -> Data? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        // Drawn this way the window's backdrop and materials come out transparent (measured: alpha 0 to 0.07), so dark
        // mode's light text vanished on a viewer's white. The window colour, in the window's own appearance, goes under;
        // CGContext.draw blends over it (NSImageRep.draw(in:) copies and would put the transparency back).
        guard let image = rep.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var background = NSColor.windowBackgroundColor.cgColor
        window.effectiveAppearance.performAsCurrentDrawingAppearance { background = NSColor.windowBackgroundColor.cgColor }
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(background)
        context.fill(whole)
        context.draw(image, in: whole)
        guard let flat = context.makeImage() else { return nil }
        let picture = NSBitmapImageRep(cgImage: flat)
        picture.size = rep.size
        return picture.representation(using: .png, properties: [:])
    }

    /// The listed windows from the display the main window is mostly on, cut to the area they cover there.
    nonisolated static func screen(main: Int, with numbers: [Int]) async -> Data? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let windows = content.windows.filter { numbers.contains(Int($0.windowID)) }
        guard let mainWindow = windows.first(where: { Int($0.windowID) == main }) else { return nil }
        func overlap(_ display: SCDisplay) -> CGFloat {
            let shared = display.frame.intersection(mainWindow.frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let display = content.displays.max(by: { overlap($0) < overlap($1) }) else { return nil }
        let area = windows.map(\.frame).reduce(mainWindow.frame) { $0.union($1) }.intersection(display.frame)
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
        let filter = SCContentFilter(display: display, including: windows)
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        configuration.width = Int(area.width * scale)
        configuration.height = Int(area.height * scale)
        configuration.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

// MARK: - Recording

/// Records one window to an MP4 (H.264, about 2 Mbps, no sound) and stops by itself near GitHub's 10 MB limit.
///
/// Everything after `start` runs on one serial queue, and the file is finished once, by whichever comes first: the
/// person stopping, the size limit, or the stream ending (the window closed, or an error).
final class WindowRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let stopBytes: Int64 = 9_000_000
    /// Wide enough to read the app, small enough for a minute or more under the limit.
    static let maxWidth = 1_920

    private let queue = DispatchQueue(label: "Macbak.WindowRecorder")
    private let url: URL
    private let progress: @Sendable (TimeInterval, Int64) -> Void
    private let done: @Sendable (URL?) -> Void
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var startTime: CMTime?
    private var lastFrame: CMTime?
    /// The last picture written, to write once more at the stop.
    private var lastPicture: CMSampleBuffer?
    /// The latest sample of any kind: idle ones too say what time it is.
    private var lastSample: CMTime?
    private var lastReport = CMTime.zero
    private var ended = false

    init(url: URL, progress: @escaping @Sendable (TimeInterval, Int64) -> Void, done: @escaping @Sendable (URL?) -> Void) {
        self.url = url
        self.progress = progress
        self.done = done
    }

    /// The file's size as it is now. Not `URL.resourceValues`: a URL keeps the values it read first, so the same URL
    /// asked again while the file grows answered its first size (measured: 0.0 MB for the whole recording, and the
    /// size limit never stopped it).
    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// Pixel size for the window: its own size, scaled down past `maxWidth`, in even numbers as H.264 needs.
    static func size(points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        var width = points.width * scale, height = points.height * scale
        if width > CGFloat(maxWidth) {
            height *= CGFloat(maxWidth) / width
            width = CGFloat(maxWidth)
        }
        return (max(2, Int(width) & ~1), max(2, Int(height) & ~1))
    }

    func start(windowNumber: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { Int($0.windowID) == windowNumber }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let size = Self.size(points: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.capturesAudio = false
        configuration.showsCursor = true
        configuration.queueDepth = 6

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_000_000,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        // A stop while this was looking for the window has already finished the file: start nothing. A stop between
        // here and the stream running found nothing to stop yet, so the stream is stopped once it runs.
        let stopped = queue.sync {
            if !ended {
                self.writer = writer
                self.input = input
                self.stream = stream
            }
            return ended
        }
        guard !stopped else { return }
        try await stream.startCapture()
        if queue.sync(execute: { ended }) { try? await stream.stopCapture() }
    }

    func finish() {
        queue.async { self.end() }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { self.end() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !ended, sampleBuffer.isValid, let writer, let input else { return }
        let time = sampleBuffer.presentationTimeStamp
        if time.isValid { lastSample = time }
        // Only complete frames carry a picture; the others say nothing changed, and still move the time on.
        if let infos = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = infos.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete {
            if startTime == nil {
                guard writer.startWriting() else {
                    end()
                    return
                }
                writer.startSession(atSourceTime: time)
                startTime = time
            }
            if input.isReadyForMoreMediaData, input.append(sampleBuffer) {
                lastFrame = time
                lastPicture = sampleBuffer
            }
        }
        guard let startTime, time.isValid, (time - lastReport).seconds >= 1 else { return }
        lastReport = time
        let bytes = Self.fileSize(url)
        progress((time - startTime).seconds, bytes)
        if bytes >= Self.stopBytes { end() }
    }

    /// On the queue only. Stops the stream and finishes the file, once.
    private func end() {
        guard !ended else { return }
        ended = true
        // The stop time, read before the stream stops: on the clock the frames carry, else the latest sample's.
        let stop = stream?.synchronizationClock.map(CMClockGetTime) ?? lastSample
        stream?.stopCapture { _ in }
        guard let writer, let input, startTime != nil, writer.status == .writing else {
            writer?.cancelWriting()
            done(nil)
            return
        }
        // Left to itself the file ends at the last new frame, so a still screen at the end (an error left showing) was
        // cut off. The last picture is written once more at the stop and the file ends there; a stop time that does not
        // fit the frames is ignored.
        if let stop, let lastFrame, let lastPicture, stop > lastFrame, (stop - lastFrame).seconds < 3_600 {
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: stop, decodeTimeStamp: .invalid)
            var again: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: lastPicture, sampleTimingEntryCount: 1,
                                                     sampleTimingArray: &timing, sampleBufferOut: &again) == noErr,
               let again, input.isReadyForMoreMediaData {
                input.append(again)
            }
            writer.endSession(atSourceTime: stop)
        }
        self.lastPicture = nil
        input.markAsFinished()
        // The writer's status is read back on the queue: the writer may not be captured by the completion handler.
        writer.finishWriting {
            self.queue.async { self.done(self.writer?.status == .completed ? self.url : nil) }
        }
    }
}

// MARK: - Bar

/// The bar's window: a panel of its own at the bottom of the main window, following it when it moves. Not a child window,
/// so the window pictures never include it.
@MainActor
enum CaptureBar {
    private static var panel: BarPanel?
    private static var observers: [NSObjectProtocol] = []
    private(set) static var session: CaptureSession?

    static func show(over window: NSWindow, draft: IssueDraft, navigation: AppNavigation) {
        close()
        let session = CaptureSession(window: window, draft: draft)
        session.onReturn = {
            close()
            MainWindow.showSheet(.report, isReturn: true, navigation: navigation)
        }
        let hosting = NSHostingController(rootView: CaptureBarView(session: session))
        hosting.sizingOptions = [.preferredContentSize]
        let panel = BarPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 52),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = hosting
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        self.panel = panel
        self.session = session
        let center = NotificationCenter.default
        let follow: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { CaptureBar.place() } }
        observers = [
            center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main, using: follow),
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main, using: follow),
            center.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main, using: follow),
            // Closing the window (⌘W, ⌘Q, the close button) ends capturing without reopening it for the sheet; a
            // recording still finishes and joins the draft, which outlives the window.
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    CaptureBar.session?.onReturn = { CaptureBar.close() }
                    CaptureBar.session?.back()
                }
            },
        ]
        place()
        panel.orderFront(nil)
    }

    static func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel?.orderOut(nil)
        panel = nil
        session = nil
    }

    /// Bottom centre of the main window, inside it.
    private static func place() {
        guard let panel, let window = session?.window else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.minY + 16))
    }

    /// Borderless panels refuse key status by default; the bar's ⓘ and buttons need it.
    private final class BarPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

struct CaptureBarView: View {
    let session: CaptureSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let permission = session.permission { permissionRow(permission) }
            HStack(spacing: 8) {
                if session.isRecording { recordingRow } else { idleRow }
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
        .fixedSize()
    }

    @ViewBuilder private var idleRow: some View {
        Image(systemName: "exclamationmark.bubble").foregroundStyle(.orange).frame(width: 22)
        VStack(alignment: .leading, spacing: 1) {
            Text("문제 보고").font(.callout.weight(.semibold))
            Text(session.countdown.map { "\($0)초 뒤 \(session.mode == .photo ? "찍습니다" : "기록합니다")" } ?? session.summary)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize()
        InfoButton(text: "Macbak 창만 담고 이 막대는 담지 않습니다. 팝오버를 담으려면 3초 뒤를 누르고 그사이에 열면 됩니다. 기록은 화면 기록 권한이 필요합니다.")
        Divider().frame(height: 24)
        Picker("찍는 방식", selection: Bindable(session).mode) {
            Text("사진").tag(CaptureSession.Mode.photo)
            Text("기록").tag(CaptureSession.Mode.record)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Button(action: session.goLater) { BarLabel(title: "3초 뒤", symbol: "timer") }
            .accessibilityLabel(session.mode == .photo ? "3초 뒤 찍기" : "3초 뒤 기록 시작")
        Button(action: session.go) {
            if session.mode == .photo {
                BarLabel(title: "찍기", symbol: "camera")
            } else {
                BarLabel(title: "기록 시작", symbol: "record.circle")
            }
        }
        .keyboardShortcut(.defaultAction)
        Divider().frame(height: 24)
        Button(action: session.back) { Text("돌아가기").fixedSize() }
            .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private var recordingRow: some View {
        Circle().fill(.red).frame(width: 8, height: 8).padding(.horizontal, 7).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
            Text(session.isFinishing ? "마무리하는 중" : "기록 중").font(.callout.weight(.semibold))
            Text("\(Self.time(session.elapsed)) · \((Double(session.bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1)))) MB")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        InfoButton(text: "9 MB가 되면 저절로 멈춥니다. 기록하는 동안에도 창 안을 옮겨 다닐 수 있습니다.")
        Divider().frame(height: 24)
        Button(action: session.stopRecording) { BarLabel(title: "멈춤", symbol: "stop.fill") }
            .keyboardShortcut(.defaultAction)
            .disabled(session.isFinishing)
    }

    private func permissionRow(_ permission: CaptureSession.Permission) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("기록하려면 화면 기록 권한이 필요합니다").font(.callout.weight(.medium))
                InfoButton(text: "시스템 설정의 화면 및 시스템 오디오 기록에서 Macbak을 켜면 됩니다. 사진은 권한 없이 찍습니다.")
            }
            if permission == .waiting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("시스템 설정에서 Macbak을 켜면 이어서 기록합니다").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("취소", action: session.cancelPermission)
                if permission == .ask { Button("시스템 설정 열기", action: session.openSettings) }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private static func time(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}

/// An icon and a title on a bar button. Not `Label`: measured at its ideal size it came out narrower than its title, and
/// the bar showed '3…'.
private struct BarLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(title)
        }
        .fixedSize()
    }
}
