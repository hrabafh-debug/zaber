import AppKit
import AVFoundation
import ScreenCaptureKit
import Testing
@testable import Zaber
@testable import ZaberCore

/// Real recording of another program's window: ZABER_RECORD=<window number> [ZABER_LENGTH=<seconds>] ZABER_OUTPUT=<folder>
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ZABER_RECORD"] != nil)) struct RealRecording {
    @Test func windowWithSound() async throws {
        _ = NSApplication.shared
        let environment = ProcessInfo.processInfo.environment
        let id = CGWindowID(environment["ZABER_RECORD"]!)!, output = URL(filePath: environment["ZABER_OUTPUT"]!)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let window = try #require(content.windows.first { $0.windowID == id })
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let size = RecordingController.pixelSize(filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        var options = ScreenRecorder.Options(width: size.width, height: size.height, region: window.frame)
        options.systemAudio = true; options.tracksWindow = id
        let store = LibraryStore(root: output)
        let item = ShotItem(number: 1, name: "Test", createdAt: Date(), source: .recording, pixelWidth: size.width, pixelHeight: size.height, scale: 2, duration: 0)
        let draft = try await store.beginRecording(item, project: MovieProject(duration: 0, hasSystemAudio: true))
        let recorder = try ScreenRecorder(draft: draft, filter: filter, options: options) { print("CHYBA", $0) }
        try await recorder.start()
        try await Task.sleep(for: .seconds(Double(environment["ZABER_LENGTH"] ?? "20")!))
        try await recorder.stop()
        let finished = try await store.finishRecording(draft)
        print("RECORDED", finished.duration!, "dropped frames", recorder.droppedFrames, store.movieURL(finished.id).path)
        #expect(try await store.movieSource(finished).cursor.samples.count > 0)
    }
}

/// Recovery after a truly forced quit: ZABER_RECOVER=<library folder>
@Test(.enabled(if: ProcessInfo.processInfo.environment["ZABER_RECOVER"] != nil)) func recoversKilledRecording() async throws {
    let app = AppModel(root: URL(filePath: ProcessInfo.processInfo.environment["ZABER_RECOVER"]!), defaults: UserDefaults(suiteName: "zaber-recover")!)
    app.readText = { _ in [] }
    await app.recoverRecordings()
    await app.reload()
    let item = try #require(app.items.first)
    print("RECOVERED", item.duration!, app.notice ?? "-")
    #expect(item.duration! > 5)
}
