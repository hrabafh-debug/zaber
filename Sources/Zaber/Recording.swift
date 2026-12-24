import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import ZaberCore

/// Manages recording from choosing the area to saving it to the library.
final class RecordingController {
    private enum State { case idle, preparing, recording, finishing }

    private let model: AppModel
    private var state = State.idle
    private var recorder: ScreenRecorder?
    private var draft: LibraryStore.Draft?
    /// The source ended while still starting up.
    private var earlyFailure: (any Error)?
    private var panels: [NSPanel] = []
    private var screen: NSScreen?
    var hiddenWindows: () -> Set<CGWindowID> = { [] }
    var onStateChange: () -> Void = {}
    var onFinished: (ShotItem, NSScreen?) -> Void = { _, _ in }

    init(model: AppModel) { self.model = model }

    var isActive: Bool { state != .idle }

    /// Shortcut and button alike: starts or stops.
    func toggle() async {
        switch state {
        case .idle: await start()
        case .recording: await stop()
        case .preparing, .finishing: break
        }
    }

    private func start() async {
        state = .preparing
        do {
            guard try await begin() else { cleanUp(); return }
            state = .recording
            model.recordingSince = Date()
            onStateChange()
            if let earlyFailure { await stop(after: earlyFailure) }
        } catch {
            if let draft { try? await model.store.discard(draft) }
            cleanUp()
            model.reportError(L("Recording couldn't be started"), error)
        }
    }

    private func begin() async throws -> Bool {
        if model.recordsMicrophone { guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecordingError.microphoneDenied } }
        if model.recordsCamera { guard await AVCaptureDevice.requestAccess(for: .video) else { throw RecordingError.cameraDenied } }
        let camera = model.recordsCamera ? AVCaptureDevice.default(for: .video) : nil
        if model.recordsCamera, camera == nil { throw RecordingError.cameraMissing }

        // What will be recorded.
        guard var screen = NSScreen.underMouse ?? NSScreen.screens.first else { throw CaptureError.noDisplay }
        var area: CGRect?, window: WindowInfo?
        if model.recordKind != .screen {
            let windows = Capture.windows()
            let shots = try await Capture.displays(NSScreen.screens, excluding: hiddenWindows())
            switch await SelectionOverlay(shots: shots, windows: windows, mode: model.recordKind == .area ? .area : .window).run() {
            case .cancelled: return false
            case .area(_, _, let rect, let id):
                area = rect
                screen = NSScreen.screens.first { $0.displayID == id } ?? screen
            case .window(let target): window = target
            }
        }
        self.screen = screen

        // The controls and camera preview are on screen but must not be in the recording; that's why they are created before windows are chosen.
        showControls(on: screen)
        let preview = camera == nil ? nil : showCamera(on: screen)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let hidden = hiddenWindows().union(panels.map { CGWindowID($0.windowNumber) })
        let filter: SCContentFilter, region: CGRect
        if let window {
            guard let target = content.windows.first(where: { $0.windowID == window.id }) else { throw CaptureError.windowGone }
            filter = SCContentFilter(desktopIndependentWindow: target)
            region = target.frame
        } else {
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { throw CaptureError.noDisplay }
            filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { hidden.contains($0.windowID) })
            let origin = screen.topLeftFrame
            region = area.map { $0.offsetBy(dx: origin.minX, dy: origin.minY) } ?? origin
        }
        let size = area?.size ?? filter.contentRect.size, pixels = Self.pixelSize(size, scale: CGFloat(filter.pointPixelScale))
        var options = ScreenRecorder.Options(width: pixels.width, height: pixels.height, area: area, region: region)
        options.systemAudio = model.recordsSystemAudio; options.microphone = model.recordsMicrophone
        options.camera = camera?.uniqueID; options.tracksWindow = window?.id

        let now = Date()
        let item = ShotItem(number: model.nextNumber(), name: window.flatMap { $0.title.isEmpty ? nil : $0.title } ?? AppModel.defaultName(now, recording: true), createdAt: now, source: .recording,
                            pixelWidth: pixels.width, pixelHeight: pixels.height, scale: Double(filter.pointPixelScale), duration: 0)
        let project = MovieProject(duration: 0, style: model.defaultStyle, hasSystemAudio: options.systemAudio, hasMicrophone: options.microphone)
        let draft = try await model.store.beginRecording(item, project: project)
        self.draft = draft
        let recorder = try ScreenRecorder(draft: draft, filter: filter, options: options) { [weak self] error in
            Task { @MainActor in await self?.stop(after: error) }
        }
        self.recorder = recorder
        preview?.session = recorder.session
        try await recorder.start()
        return true
    }

    /// Even dimensions with the longer side at most 3840 pixels.
    static func pixelSize(_ size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        let limit = min(1, 3840 / max(1, max(size.width, size.height) * scale))
        func even(_ value: CGFloat) -> Int { max(2, Int((value * scale * limit / 2).rounded(.down)) * 2) }
        return (even(size.width), even(size.height))
    }

    func stop(after failure: (any Error)? = nil) async {
        if state == .preparing { earlyFailure = failure }
        guard state == .recording, let recorder, let draft else { return }
        state = .finishing
        model.recordingSince = nil
        onStateChange()
        panels.forEach { $0.orderOut(nil) }
        // Even if finishing fails, the parts written earlier are on disk and can be completed.
        let problem: (any Error)?
        do { try await recorder.stop(); problem = failure } catch { problem = failure ?? error }
        do {
            let item = try await model.store.finishRecording(draft)
            model.insert(item)
            let screen = screen
            cleanUp()
            onFinished(item, screen)
            if let problem { model.reportError(L("Recording ended early"), RecordingError.interrupted(problem.localizedDescription)) }
        } catch {
            cleanUp()
            model.reportError(L("The recording couldn't be saved"), problem ?? error)
        }
    }

    /// Before the app quits: saves what is running and waits for the write.
    func finish() async {
        if state == .recording { await stop() }
        while state == .finishing { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func cleanUp() {
        panels.forEach { $0.orderOut(nil) }
        panels = []; recorder = nil; draft = nil; screen = nil; earlyFailure = nil
        state = .idle
        model.recordingSince = nil
        onStateChange()
    }

    // MARK: Floating controls

    private func panel(_ size: CGSize, at origin: CGPoint) -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panels.append(panel)
        return panel
    }

    private func showControls(on screen: NSScreen) {
        let size = CGSize(width: 178, height: 48), area = screen.visibleFrame
        let panel = panel(size, at: CGPoint(x: area.midX - size.width / 2, y: area.minY + 18))
        panel.contentView = ClickHost(rootView: RecordingBar(model: model) { [weak self] in Task { await self?.stop() } })
        panel.orderFrontRegardless()
    }

    private func showCamera(on screen: NSScreen) -> AVCaptureVideoPreviewLayer {
        let area = screen.visibleFrame
        let panel = panel(CGSize(width: 150, height: 150), at: CGPoint(x: area.maxX - 174, y: area.minY + 24))
        let view = NSView(), layer = AVCaptureVideoPreviewLayer()
        layer.backgroundColor = .black
        layer.videoGravity = .resizeAspectFill; layer.cornerRadius = 75; layer.masksToBounds = true
        view.layer = layer; view.wantsLayer = true
        view.setAccessibilityLabel(L("Camera preview, recorded separately"))
        panel.contentView = view
        panel.orderFrontRegardless()
        return layer
    }
}

/// The panel usually isn't active, so the first click has to count right away.
final class ClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct RecordingBar: View {
    let model: AppModel
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(Color(.sRGB, red: 1, green: 0.32, blue: 0.24)).frame(width: 10, height: 10).opacity(model.recordingSince == nil ? 0.4 : 1)
            Group {
                if let since = model.recordingSince {
                    TimelineView(.periodic(from: since, by: 1)) { context in Text(Wording.time(context.date.timeIntervalSince(since) + 0.05)) }
                } else {
                    Text("Preparing")
                }
            }
            .monospacedDigit().font(.system(size: 14, weight: .medium)).frame(maxWidth: .infinity, alignment: .leading)
            Button("Stop", action: stop).buttonStyle(GlossyButtonStyle()).disabled(model.recordingSince == nil).help("Stop recording and save")
        }
        .foregroundStyle(.white)
        .padding(.leading, 16).padding(.trailing, 9)
        .frame(width: 178, height: 48)
        .background(Mood.color(0x2A0A14), in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.edge))
        .environment(\.colorScheme, .dark)
    }
}
