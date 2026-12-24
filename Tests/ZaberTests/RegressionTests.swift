import AppKit
import AVFoundation
import ImageIO
import Testing
@testable import Zaber
@testable import ZaberCore

nonisolated private func solid(_ luma: UInt8) -> CVPixelBuffer {
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
    CVPixelBufferLockBaseAddress(b!, []); memset(CVPixelBufferGetBaseAddress(b!)!, Int32(luma), CVPixelBufferGetBytesPerRow(b!) * 240); CVPixelBufferUnlockBaseAddress(b!, [])
    return b!
}

@Suite(.serialized) struct RegressionTests {
    @Test func splitWhilePlayingKeepsPosition() async throws {
        let f = Fixture(); defer { f.clean() }
        let model = try await f.movie(try await f.recording(seconds: 8)).model
        await model.waitForBuild()
        model.seek(4); try await Task.sleep(for: .milliseconds(300))
        model.play(); try await Task.sleep(for: .milliseconds(700))
        let before = model.time
        model.split(); await model.waitForBuild(); try await Task.sleep(for: .milliseconds(500))
        #expect(model.time >= before)
        model.close()
    }

    @Test func clickToggleWhilePlayingKeepsPosition() async throws {
        let f = Fixture(); defer { f.clean() }
        let model = try await f.movie(try await f.recording(seconds: 8)).model
        await model.waitForBuild()
        model.seek(4); try await Task.sleep(for: .milliseconds(300))
        model.play(); try await Task.sleep(for: .milliseconds(700))
        let before = model.time
        model.change { $0.clickVolume = 0 }; await model.waitForBuild(); try await Task.sleep(for: .milliseconds(500))
        #expect(model.time >= before)
        model.close()
    }

    @Test func lateFrameIsNotLost() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "probe-\(UUID()).mov"); defer { try? FileManager.default.removeItem(at: url) }
        let w = try SampleWriter(url: url, width: 320, height: 240)
        func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        w.append(picture: solid(0), at: t(0)); try await Task.sleep(for: .milliseconds(100))
        w.repeatPicture(at: t(1.0)); try await Task.sleep(for: .milliseconds(100))
        // The change happened at 0.98 s but is delivered only after the tick at 1.00 s.
        w.append(picture: solid(255), at: t(0.98)); try await Task.sleep(for: .milliseconds(100))
        for s in [1.5, 2.0, 2.5] { w.repeatPicture(at: t(s)); try await Task.sleep(for: .milliseconds(50)) }
        try await w.finish(at: t(3))
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url)); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let image = try await g.image(at: t(2.2)).image
        var p = [UInt8](repeating: 0, count: 4)
        CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(p[0] > 200)
    }

    @Test func deletingLastOfFilterShowsRest() async throws {
        let f = Fixture(); defer { f.clean() }
        await f.app.reload()
        await f.app.add(sampleImage(20, 20), source: .area, scale: 1)
        let web = try #require(await f.app.add(sampleImage(20, 20), source: .web, scale: 1))
        f.app.section = .all; f.app.filter = .web
        await f.app.moveToTrash(web)
        #expect(!f.app.visibleItems.isEmpty)
        await f.app.restoreTrashed()
    }

    @Test func hiddenFixedPopupStaysHidden() async throws {
        _ = NSApplication.shared
        let html = "<!doctype html><meta name=viewport content='width=device-width'><title>x</title><style>body{margin:0;background:#fff}</style><div style='position:fixed;inset:0;background:#f00;visibility:hidden'></div><div style='height:3000px;background:#00f'></div>"
        for whole in [false, true] {
            let shot = try await WebCapture(options: WebOptions(width: 820, wholePage: whole)).capture { $0.loadHTMLString(html, baseURL: nil) }
            var p = [UInt8](repeating: 0, count: 4)
            CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                .draw(shot.image.cropping(to: CGRect(x: 200, y: 200, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(p[2] > 200 && p[0] < 60)
        }
    }

    @Test func animationFollowsLaterBlur() async throws {
        // An open video editor holds the image from the moment it was opened.
        let f = Fixture(); defer { f.clean() }
        let image = sampleImage(), item = try #require(await f.app.add(sampleImage(), source: .area, scale: 1))
        let movie = try await f.movie(item)
        let blur = Annotation(kind: .blur, start: CGPoint(x: 300, y: 50), end: CGPoint(x: 1100, y: 160), color: RGBA(0, 0, 0), width: 4)
        try await f.app.store.save(EditDocument(annotations: [blur]), image: image, for: item.id)
        movie.model.replace(try await f.app.store.movieSource(item))
        let text = try await Analyzer.readText(try #require(movie.model.source.still)).map(\.text).joined(separator: " ")
        #expect(!text.contains("Sample"))
        movie.model.close()
    }

    @Test func dragWithPauseIsOneUndo() async throws {
        let f = Fixture(); defer { f.clean() }
        let model = try await f.movie(try await f.recording(seconds: 6)).model
        await model.waitForBuild()
        let original = model.project, z = original.zooms[0]
        model.beginDrag()
        model.moveZoom(z.id, to: TimeSpan(z.span.start + 0.1, z.span.end + 0.1)); try await Task.sleep(for: .seconds(1.2))
        model.moveZoom(z.id, to: TimeSpan(z.span.start + 0.2, z.span.end + 0.2)); model.endDrag()
        model.undo()
        #expect(model.project == original)
        model.close()
    }

    @Test func hungPageCanBeCancelled() async throws {
        _ = NSApplication.shared
        let done = Task { try? await WebCapture(options: WebOptions(width: 390)).capture { $0.loadHTMLString("<!doctype html><title>x</title><body>a<script>addEventListener('load',()=>setTimeout(()=>{const e=Date.now()+15000;while(Date.now()<e);},20))</script>", baseURL: nil) } }
        try await Task.sleep(for: .seconds(1)); let start = Date(); done.cancel(); _ = await done.value
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func gifIsWrittenFrameByFrame() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "zaber-\(UUID()).gif"); defer { try? FileManager.default.removeItem(at: url) }
        var project = MovieProject(duration: 3, style: FrameStyle(background: Palette.backgrounds[6].value)); project.motion = .float
        try await MovieExport.write(project: project, source: .still(sampleImage(1600, 1000)), format: .gif, maxSide: 640, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 45 && CGImageSourceGetStatus(source) == .statusComplete)
        let delays = (0..<45).map { ((CGImageSourceCopyPropertiesAtIndex(source, $0, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0 }
        #expect(abs(delays.reduce(0, +) - 3) < 0.001)
        let last = try #require(CGImageSourceCreateImageAtIndex(source, 44, nil))
        #expect(try await Analyzer.readText(last).map(\.text).joined(separator: " ").contains("Sample"))
        if let folder = ProcessInfo.processInfo.environment["ZABER_OUTPUT"] { try? FileManager.default.copyItem(at: url, to: URL(filePath: folder).appending(path: "sample.gif")) }
    }

    @Test func spaceKeepsAreaWhenThereAreNoWindows() {
        let overlay = SelectionOverlay(shots: [], windows: [], mode: .area); overlay.toggleMode()
        #expect(overlay.mode == .area)
    }
}
