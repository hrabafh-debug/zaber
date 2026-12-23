import AppKit
import AVFoundation
import ScreenCaptureKit
import Testing
@testable import Zaber
@testable import ZaberCore

/// Skutečné nahrávání okna jiného programu: ZABER_NAHRAVANI=<číslo okna> [ZABER_DELKA=<sekundy>] ZABER_VYSTUP=<složka>
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ZABER_NAHRAVANI"] != nil)) struct RealRecording {
    @Test func windowWithSound() async throws {
        _ = NSApplication.shared
        let environment = ProcessInfo.processInfo.environment
        let id = CGWindowID(environment["ZABER_NAHRAVANI"]!)!, output = URL(filePath: environment["ZABER_VYSTUP"]!)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let window = try #require(content.windows.first { $0.windowID == id })
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let size = RecordingController.pixelSize(filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        var options = ScreenRecorder.Options(width: size.width, height: size.height, region: window.frame)
        options.systemAudio = true; options.tracksWindow = id
        let store = LibraryStore(root: output)
        let item = ShotItem(number: 1, name: "Zkouška", createdAt: Date(), source: .recording, pixelWidth: size.width, pixelHeight: size.height, scale: 2, duration: 0)
        let draft = try await store.beginRecording(item, project: MovieProject(duration: 0, hasSystemAudio: true))
        let recorder = try ScreenRecorder(draft: draft, filter: filter, options: options) { print("CHYBA", $0) }
        try await recorder.start()
        try await Task.sleep(for: .seconds(Double(environment["ZABER_DELKA"] ?? "20")!))
        try await recorder.stop()
        let finished = try await store.finishRecording(draft)
        print("NAHRÁNO", finished.duration!, "ztracené snímky", recorder.droppedFrames, store.movieURL(finished.id).path)
        #expect(try await store.movieSource(finished).cursor.samples.count > 0)
    }
}

/// Obnova po skutečně násilném ukončení: ZABER_OBNOVA=<složka knihovny>
@Test(.enabled(if: ProcessInfo.processInfo.environment["ZABER_OBNOVA"] != nil)) func recoversKilledRecording() async throws {
    let app = AppModel(root: URL(filePath: ProcessInfo.processInfo.environment["ZABER_OBNOVA"]!), defaults: UserDefaults(suiteName: "zaber-obnova")!)
    app.readText = { _ in [] }
    await app.recoverRecordings()
    await app.reload()
    let item = try #require(app.items.first)
    print("OBNOVENO", item.duration!, app.notice ?? "-")
    #expect(item.duration! > 5)
}
