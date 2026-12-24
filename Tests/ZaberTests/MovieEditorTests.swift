import AppKit
import AVFoundation
import Testing
@testable import Zaber
@testable import ZaberCore

extension Fixture {
    /// A made-up recording with a mouse and camera, created from a sample image.
    func recording(seconds: Double = 8) async throws -> ShotItem {
        let image = sampleImage(1600, 1000, title: "Order overview (sample)")
        let item = ShotItem(number: app.nextNumber(), name: "Sample recording", createdAt: Date(), source: .recording, pixelWidth: 1600, pixelHeight: 1000, scale: 2, duration: 0)
        let draft = try await app.store.beginRecording(item, project: MovieProject(duration: 0, style: FrameStyle(background: Palette.backgrounds[5].value), hasSystemAudio: true))
        var plain = MovieProject(duration: seconds, style: FrameStyle(background: .none)); plain.showsCursor = false
        let made = root.appending(path: "source.mp4")
        try await MovieExport.write(project: plain, source: .still(image), format: .mp4, maxSide: 1600, to: made)
        try FileManager.default.moveItem(at: made, to: draft.screen)
        try await MovieExport.write(project: plain, source: .still(sampleImage(640, 360, hue: 0.05, title: "Kamera")), format: .mp4, maxSide: 640, to: made)
        try FileManager.default.moveItem(at: made, to: draft.camera)
        let samples = stride(from: 0, to: seconds, by: 0.05).map { time in
            CursorTrack.Sample(time: time, x: 0.3 + 0.05 * time, y: 0.4 + 0.1 * sin(time), click: abs(time - 3) < 0.01)
        }
        try Data(samples.map(\.line).joined().utf8).write(to: draft.cursor)
        let finished = try await app.store.finishRecording(draft)
        app.insert(finished)
        return finished
    }

    func movie(_ item: ShotItem) async throws -> MovieWindow {
        let source = try await app.store.movieSource(item)
        let project = try await app.store.movie(item.id) ?? MovieProject(duration: item.duration ?? 6, style: FrameStyle(background: Palette.backgrounds[6].value))
        return MovieWindow(model: MovieModel(item: item, source: source, project: project, store: app.store), app: app)
    }
}

@Suite(.serialized) struct MovieEditorTests {
    @Test func editingIsUndoableAndSaved() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        _ = NSApplication.shared
        let item = try await fixture.recording(seconds: 6), window = try await fixture.movie(item), model = window.model
        await model.waitForBuild()
        #expect(model.project.zooms.count == 1 && model.source.camera != nil)
        let original = model.project
        model.seek(4); model.split()
        model.selection = .segment(0); model.deleteSelected()
        #expect(abs(model.project.duration - 2) < 0.1 && model.selection == nil && model.time <= model.project.duration)
        model.seek(1); model.addTitle()
        let title = try #require(model.selectedTitle)
        for text in ["A", "Ah", "Ahoy"] { model.updateTitle(title.id, coalescing: "text") { $0.text = text } }
        model.undo()
        #expect(model.selectedTitle?.text == "Text", "typing is one step")
        model.redo()
        #expect(model.project.titles[0].text == "Ahoy")
        await model.flush()
        #expect(try await fixture.app.store.movie(item.id) == model.project)
        while model.canUndo { model.undo() }
        #expect(model.project == original)
        await model.waitForBuild()
        model.close()
    }

    @Test func playingMovesTimeAndStopsAtEnd() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.movie(try await fixture.recording(seconds: 2)), model = window.model
        model.reportError = { Issue.record("\($0): \($1)") }
        await model.waitForBuild()
        #expect(model.player.currentItem != nil)
        model.play()
        try await Task.sleep(for: .seconds(1))
        #expect(model.isPlaying && model.time > 0.3 && model.time < 1.6, "\(model.time)")
        try await Task.sleep(for: .seconds(1.8))
        #expect(!model.isPlaying && model.time > 1.8, "\(model.time)")
        model.close()
    }

    /// An animated screenshot must not show what is blurred in it.
    @Test func animatedShotKeepsBlur() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let image = sampleImage()
        let item = try #require(await fixture.app.add(image, source: .area, scale: 1))
        let blur = Annotation(kind: .blur, start: CGPoint(x: 300, y: 50), end: CGPoint(x: 1100, y: 160), color: RGBA(0, 0, 0), width: 4)
        let document = EditDocument(annotations: [blur])
        try await fixture.app.store.save(document, image: image, for: item.id)
        let still = try #require(try await fixture.app.store.movieSource(item).still)
        let lines = try await Analyzer.readText(still)
        #expect(!lines.contains { $0.text.contains("Sample") })
        #expect(try await Analyzer.readText(image).contains { $0.text.contains("Sample") })
    }

    @Test func recordingIsNotCopiedAsImage() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let item = try await fixture.recording(seconds: 1)
        #expect(await fixture.app.copy(item) == false)
        #expect(fixture.app.dragProvider(item).registeredTypeIdentifiers == ["public.mpeg-4"])
        #expect(RecordingController.pixelSize(CGSize(width: 2560, height: 1440), scale: 2) == (3840, 2160))
        #expect(RecordingController.pixelSize(CGSize(width: 301.5, height: 99), scale: 1) == (300, 98))
    }
}

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ZABER_SCREENSHOTS"] != nil)) struct MovieScreens {
    /// The system draws video outside the window, so the real screen is captured.
    private func shoot(_ window: NSWindow, _ name: String) async throws {
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(1.2))
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", URL(filePath: ProcessInfo.processInfo.environment["ZABER_SCREENSHOTS"]!).appending(path: "\(name).png").path]
        try process.run()
        while process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func editor() async throws {
        _ = NSApplication.shared
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.movie(try await fixture.recording(seconds: 12)), model = window.model
        await model.waitForBuild()
        model.seek(5); model.addTitle()
        if let id = model.selectedTitle?.id { model.updateTitle(id, coalescing: "text") { $0.text = "Find your orders here" } }
        model.seek(8); model.split(); model.selection = nil
        model.seek(6)
        try await shoot(window, "video")
        window.contentViewController = MovieWindow.hosting(MovieView(model: model, export: { _, _ in }, tab: .recording))
        window.setContentSize(CGSize(width: 1160, height: 780))
        try await shoot(window, "video-footage")
        model.selection = .zoom(model.project.zooms[0].id); model.seek(3.05)
        try await shoot(window, "video-zoom")
        window.setContentSize(CGSize(width: 760, height: 560)); model.selection = .segment(0)
        try await shoot(window, "video-small")
        model.close(); window.close()

        fixture.app.defaultStyle = FrameStyle(background: Palette.backgrounds[6].value)
        let item = try #require(await fixture.app.add(sampleImage(1600, 1000), source: .area, scale: 2))
        let animated = try await fixture.movie(item)
        await animated.model.waitForBuild()
        animated.model.change { $0.yaw = 22; $0.pitch = 10; $0.motion = .float }
        animated.model.seek(2)
        try await shoot(animated, "video-screenshot")
        animated.model.close(); animated.close()
    }
}

/// Stage 5 acceptance: the saved video matches what the preview draws.
@Test func exportMatchesPreview() async throws {
    var project = MovieProject(duration: 3, style: FrameStyle(background: Palette.backgrounds[6].value))
    project.yaw = 18; project.pitch = 8; project.motion = .float
    project.titles = [Title(text: "Sample", span: TimeSpan(0, 3))]
    project.zooms = [Zoom(span: TimeSpan(0.5, 2.8), scale: 1.6, center: CGPoint(x: 0.4, y: 0.4))]
    let source = MovieSource.still(sampleImage()), url = FileManager.default.temporaryDirectory.appending(path: "zaber-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    try await MovieExport.write(project: project, source: source, format: .mp4, maxSide: 3840, to: url)
    let assembly = try await MovieAssembly.make(project: project, source: source)
    func frame(_ asset: AVAsset, _ composition: AVVideoComposition?) async throws -> [UInt8] {
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(value: 90, timescale: 60)).image
        var data = [UInt8](repeating: 0, count: 480 * 320 * 4)
        CGContext(data: &data, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 480 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            .draw(image, in: CGRect(x: 0, y: 0, width: 480, height: 320))
        return data
    }
    let preview = try await frame(assembly.composition, assembly.videoComposition), exported = try await frame(AVURLAsset(url: url), nil)
    let average = Double(zip(preview, exported).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(preview.count)
    print("PREVIEW × EXPORT, average difference:", average)
    #expect(average < 2)
}
