import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import ZaberCore

/// A test recording: a white flash and a beep together at the given times.
func makeMovie(_ url: URL, duration: Double, marks: [Double], fps: Int = 20, size: Int = 160) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1])
    writer.add(video); writer.add(audio)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    func frame(_ value: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        memset(CVPixelBufferGetBaseAddress(buffer!)!, Int32(value), CVPixelBufferGetDataSize(buffer!))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        return buffer!
    }
    nonisolated(unsafe) let black = frame(0), white = frame(255), writing = (video, adaptor, audio)
    async let pictures: Void = {
        for index in 0..<Int(duration * Double(fps)) {
            while !writing.0.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            let time = Double(index) / Double(fps)
            writing.1.append(marks.contains { time >= $0 - 0.001 && time < $0 + 0.149 } ? white : black, withPresentationTime: CMTime(value: Int64(index), timescale: Int32(fps)))
        }
        writing.0.markAsFinished()
    }()
    async let sound: Void = {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, chunk = 4800
        for index in 0..<Int(duration * 10) {
            while !writing.2.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            let data = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))!
            data.frameLength = AVAudioFrameCount(chunk)
            for sample in 0..<chunk {
                let time = Double(index * chunk + sample) / 48000
                data.floatChannelData![0][sample] = marks.contains { time >= $0 && time < $0 + 0.15 } ? Float(sin(time * 2 * .pi * 1000)) * 0.8 : 0
            }
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: CMTime(value: Int64(index * chunk), timescale: 48000), decodeTimeStamp: .invalid)
            var buffer: CMSampleBuffer?
            CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                                 sampleCount: chunk, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer)
            CMSampleBufferSetDataBufferFromAudioBufferList(buffer!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: data.audioBufferList)
            writing.2.append(buffer!)
        }
        writing.2.markAsFinished()
    }()
    _ = try await (pictures, sound)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error! }
}

/// The times when the picture lights up and when the sound starts.
func measureMarks(_ url: URL, threshold: Float = 0.3) async throws -> (flashes: [Double], beeps: [Double]) {
    let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset)
    let video = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .video)[0], outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
    let audio = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .audio)[0], outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48000])
    reader.add(video); reader.add(audio)
    reader.startReading()
    var flashes: [Double] = [], beeps: [Double] = [], lit = false, loud = -1.0
    while let sample = video.copyNextSampleBuffer() {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), middle = row * (CVPixelBufferGetHeight(buffer) / 2) + CVPixelBufferGetWidth(buffer) / 2
        let bright = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.load(fromByteOffset: middle, as: UInt8.self) > 120
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        if bright, !lit { flashes.append(sample.presentationTimeStamp.seconds) }
        lit = bright
    }
    while let sample = audio.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var length = 0, pointer: UnsafeMutablePointer<CChar>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
        let start = sample.presentationTimeStamp.seconds
        pointer!.withMemoryRebound(to: Float.self, capacity: length / 4) { values in
            for index in 0..<length / 4 where abs(values[index]) > threshold {
                let time = start + Double(index) / 48000
                if time - loud > 0.1 { beeps.append(time) }
                loud = time
            }
        }
    }
    return (flashes, beeps)
}

struct MovieTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "zaber-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func cuttingKeepsTimesConsistent() {
        var project = MovieProject(duration: 10)
        let cuts = [project.split(at: 3), project.split(at: 6), project.split(at: 3.02), project.removeSegment(1)]
        #expect(cuts == [true, true, false, true])
        #expect(project.duration == 7 && project.sourceTime(4) == 7)
        #expect(project.outputTime(4) == nil && project.outputTime(8) == 5)
        project.trim(1, start: 1, sourceDuration: 10)
        #expect(project.segments[1].start == 3, "must not overlap the previous segment")
        project.trim(1, end: 99, sourceDuration: 10)
        #expect(project.segments[1].end == 10)
        let removals = [project.removeSegment(0), project.removeSegment(0)]
        #expect(removals == [true, false])
    }

    @Test func zoomIsSmoothAndNeverShowsEdge() {
        var project = MovieProject(duration: 10)
        project.zooms = [Zoom(span: TimeSpan(2, 6), scale: 2, center: CGPoint(x: 0.02, y: 0.98))]
        #expect(project.view(at: 1).scale == 1 && project.view(at: 4).scale == 2)
        var previous = 1.0
        for step in 0...1000 {
            let view = project.view(at: Double(step) / 100)
            #expect(abs(view.scale - previous) < 0.05)
            let half = 0.5 / view.scale
            #expect(view.center.x >= half - 1e-9 && view.center.y <= 1 - half + 1e-9)
            previous = view.scale
        }
    }

    @Test func zoomsComeFromClicks() {
        func click(_ time: Double, _ x: Double, _ y: Double) -> CursorTrack.Sample { .init(time: time, x: x, y: y, click: true) }
        let zooms = MovieProject.automaticZooms(clicks: [click(2, 0.2, 0.2), click(3, 0.25, 0.2), click(4, 0.9, 0.9), click(20, 0.5, 0.5), click(21, 1.4, 0.5)], duration: 21)
        #expect(zooms.count == 3)
        for (a, b) in zip(zooms, zooms.dropFirst()) { #expect(a.span.end <= b.span.start) }
        #expect(zooms.allSatisfy { $0.span.start >= 0 && $0.span.end <= 21 })
        var project = MovieProject(duration: 21); project.zooms = zooms
        #expect(project.freeSpan(at: 2.5, length: 2, sourceDuration: 21) == nil)
        let free = project.freeSpan(at: 10, length: 2, sourceDuration: 21)
        #expect(free == TimeSpan(10, 12))
        project.setZoom(zooms[0].id, span: TimeSpan(-3, 50), sourceDuration: 21)
        #expect(project.zooms[0].span.start == 0 && project.zooms[0].span.end <= zooms[1].span.start)
    }

    /// Between nearby clicks the picture glides without zooming out; after a longer pause it zooms out.
    @Test func closeZoomsPanWithoutPullingBack() {
        func click(_ time: Double, _ x: Double, _ y: Double) -> CursorTrack.Sample { .init(time: time, x: x, y: y, click: true) }
        var project = MovieProject(duration: 20)
        project.zooms = MovieProject.automaticZooms(clicks: [click(2, 0.1, 0.1), click(5.5, 0.9, 0.9), click(14, 0.5, 0.5)], duration: 20)
        #expect(project.zooms.count == 3)
        var last = project.view(at: 2)
        for step in 200...650 {
            let view = project.view(at: Double(step) / 100)
            #expect(abs(view.scale - 1.8) < 1e-9 && abs(view.center.x - last.center.x) < 0.02)
            last = view
        }
        #expect(last.center.x > 0.7 && project.view(at: 10).scale == 1 && project.view(at: 14).scale == 1.8)
    }

    @Test func brokenCursorLinesAreSkipped() {
        let text = CursorTrack.Sample(time: 1, x: 0.5, y: 0.5).line + "nesmysl\nnan 1 1 0\n" + CursorTrack.Sample(time: 2, x: 0.7, y: 0.5, click: true).line + "2.5 0.4"
        let track = CursorTrack(text: text)
        #expect(track.samples.count == 2 && track.clicks.count == 1)
        #expect(abs(track.position(at: 1.5)!.x - 0.6) < 0.001)
        #expect(track.ripple(at: 2.1) != nil && track.ripple(at: 3) == nil)
    }

    @Test func projectSurvivesSaving() throws {
        var project = MovieProject(duration: 5, style: FrameStyle(background: .solid(RGBA(1, 0, 0))))
        project.titles = [Title(text: "Ahoy", span: TimeSpan(0, 2))]; project.motion = .swing
        #expect(try JSONDecoder().decode(MovieProject.self, from: JSONEncoder().encode(project)) == project)
    }

    @Test func exportCutsPictureAndSoundTogether() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.mov")
        try await makeMovie(url, duration: 12, marks: [1, 5, 9])
        var project = MovieProject(duration: 12, style: FrameStyle(background: .solid(RGBA(0.2, 0.3, 0.4))), hasSystemAudio: true)
        project.split(at: 3); project.split(at: 7); project.removeSegment(1)
        project.showsCursor = false
        let output = folder.appending(path: "b.mp4")
        try await MovieExport.write(project: project, source: MovieSource(screen: url, size: CGSize(width: 160, height: 160), duration: 12), format: .mp4, maxSide: 640, to: output)
        #expect(abs(try await AVURLAsset(url: output).load(.duration).seconds - 8) < 0.05)
        let marks = try await measureMarks(output)
        try #require(marks.flashes.count == 2 && marks.beeps.count == 2, "\(marks)")
        for (index, expected) in [1.0, 5.0].enumerated() {
            #expect(abs(marks.flashes[index] - expected) < 0.04 && abs(marks.beeps[index] - expected) < 0.03, "\(marks)")
        }
    }

    @Test func clicksSoundWhereTheyHappened() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.mov")
        try await makeMovie(url, duration: 12, marks: [1, 5, 9])
        // Clicks in a cut-out part, a double click and a click just before the end.
        let clicks = CursorTrack(samples: [1, 5, 9, 9.15, 11.95].map { .init(time: $0, x: 0.5, y: 0.5, click: true) })
        var project = MovieProject(duration: 12)
        #expect(project.clickVolume == MovieProject.defaultClickVolume)
        project.split(at: 3); project.split(at: 7); project.removeSegment(1)
        project.showsCursor = false; project.clickVolume = 1
        #expect(ClickSound.outputTimes(project: project, clicks: clicks.clicks).count == 4)
        let source = MovieSource(screen: url, cursor: clicks, size: CGSize(width: 160, height: 160), duration: 12), output = folder.appending(path: "b.mp4")
        try await MovieExport.write(project: project, source: source, format: .mp4, maxSide: 640, to: output)
        #expect(abs(try await AVURLAsset(url: output).load(.duration).seconds - 8) < 0.05)
        let marks = try await measureMarks(output, threshold: 0.45)
        try #require(marks.beeps.count == 4, "\(marks)")
        for (beep, expected) in zip(marks.beeps, [1, 5, 5.15, 7.95]) { #expect(abs(beep - expected) < 0.03, "\(marks)") }
        #expect(abs(marks.flashes[0] - marks.beeps[0]) < 0.045)

        project.clickVolume = 0
        let silent = try await MovieAssembly.make(project: project, source: source)
        #expect(silent.composition.tracks(withMediaType: .audio).isEmpty)
    }

    @Test func olderProjectsOpenWithoutClicks() throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(MovieProject(duration: 5))) as? [String: Any])
        json["clickVolume"] = nil
        #expect(try JSONDecoder().decode(MovieProject.self, from: JSONSerialization.data(withJSONObject: json)).clickVolume == nil)
        #expect(MovieProject(duration: 5, hasMicrophone: true).clickVolume == 0)
    }

    /// Stage 3 acceptance: sound and picture don't drift apart even after 10 minutes.
    @Test func tenMinutesStayInSync() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.mov")
        let times = stride(from: 30.0, to: 600, by: 60).map { $0 }
        try await makeMovie(url, duration: 600, marks: times, fps: 20, size: 64)
        var project = MovieProject(duration: 600, hasSystemAudio: true); project.showsCursor = false
        let output = folder.appending(path: "b.mp4")
        try await MovieExport.write(project: project, source: MovieSource(screen: url, size: CGSize(width: 64, height: 64), duration: 600), format: .mp4, maxSide: 64, to: output)
        let marks = try await measureMarks(output)
        try #require(marks.flashes.count == times.count && marks.beeps.count == times.count, "\(marks)")
        let drift = zip(marks.flashes, marks.beeps).map { abs($0 - $1) }.max()!
        print("DRIFT AFTER 10 MIN:", drift)
        #expect(drift < 0.045)
    }

    @Test func gifHasRightLength() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.gif")
        var project = MovieProject(duration: 2); project.motion = .float
        project.titles = [Title(text: "Žluťoučký", span: TimeSpan(0, 2), animation: .typing)]
        try await MovieExport.write(project: project, source: .still(solid(300, 200, 0.6)), format: .gif, maxSide: 300, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 30)
        let delays = (0..<30).compactMap { ((CGImageSourceCopyPropertiesAtIndex(source, $0, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFUnclampedDelayTime] as? Double }
        #expect(abs(delays.reduce(0, +) - 2) < 0.02)
    }

    private func solid(_ width: Int, _ height: Int, _ gray: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// A video without motion must look the same as an image made with the same style.
    @Test func frameMatchesStillRenderer() throws {
        let image = solid(800, 500, 0.8), style = FrameStyle(background: .gradient([RGBA(1, 0.5, 0.2), RGBA(0.2, 0.1, 0.6)]), padding: 0.1, cornerRadius: 0.05, shadow: 0.8)
        var project = MovieProject(duration: 2, style: style); project.showsCursor = false
        let renderer = MovieRenderer(project: project, sourceSize: CGSize(width: 800, height: 500), still: image)
        let frame = try #require(MovieRenderer.context.createCGImage(renderer.image(at: 1, screen: nil), from: CGRect(origin: .zero, size: renderer.size)))
        let still = try #require(Renderer.render(image: image, document: EditDocument(style: style)))
        #expect(frame.width == still.width && frame.height == still.height)
        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return data
        }
        let a = pixels(frame), b = pixels(still)
        let different = zip(a, b).count { abs(Int($0) - Int($1)) > 12 }
        #expect(Double(different) / Double(a.count) < 0.002, "\(different)")
    }

    /// Stage 5 acceptance: 60 frames per second at 1440p.
    @Test func renderingIsFastEnough() throws {
        let image = solid(2560, 1440, 0.7)
        var project = MovieProject(duration: 10, style: FrameStyle(background: .gradient([RGBA(1, 0.5, 0.2), RGBA(0.2, 0.1, 0.6)]), padding: 0.08))
        project.motion = .float; project.titles = [Title(text: "Sample", span: TimeSpan(0, 10))]
        project.zooms = [Zoom(span: TimeSpan(0, 10), scale: 1.5, center: CGPoint(x: 0.4, y: 0.4))]
        let renderer = MovieRenderer(project: project, sourceSize: CGSize(width: 2560, height: 1440), cursor: CursorTrack(samples: [.init(time: 0, x: 0.5, y: 0.5, click: true)]), still: image, maxSide: 2560)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(renderer.size.width), Int(renderer.size.height), kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        func render(_ index: Int) { MovieRenderer.context.render(renderer.image(at: Double(index) / 60, screen: nil), to: buffer!, bounds: CGRect(origin: .zero, size: renderer.size), colorSpace: CGColorSpace(name: CGColorSpace.itur_709)) }
        for index in 0..<10 { render(index) }
        let start = ContinuousClock.now
        for index in 0..<120 { render(index) }
        CVPixelBufferLockBaseAddress(buffer!, .readOnly); CVPixelBufferUnlockBaseAddress(buffer!, .readOnly)
        let perFrame = (ContinuousClock.now - start) / 120
        print("FRAME 1440p:", perFrame)
        #expect(perFrame < .milliseconds(16.6))
    }

    @Test func recordingIsFinishedAndRecovered() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(root: folder)
        let item = ShotItem(number: 1, name: "Recording", createdAt: Date(timeIntervalSince1970: 1000), source: .recording, pixelWidth: 1, pixelHeight: 1, scale: 2)
        let draft = try await store.beginRecording(item, project: MovieProject(duration: 0, hasSystemAudio: true))
        try await makeMovie(draft.screen, duration: 6, marks: [1])
        try Data((CursorTrack.Sample(time: 0, x: 0.1, y: 0.1).line + CursorTrack.Sample(time: 3, x: 0.5, y: 0.5, click: true).line).utf8).write(to: draft.cursor)
        #expect(await store.unfinishedRecordings().isEmpty, "the app's own running recording is not recovered")
        #expect(try await store.list().items.isEmpty)
        // A process that is no longer running.
        try Data("99999999".utf8).write(to: draft.folder.appending(path: "pid"))
        let found = try #require(await store.unfinishedRecordings().first)
        let finished = try await store.finishRecording(found)
        #expect(abs(finished.duration! - 6) < 0.2 && finished.pixelWidth == 160)
        let listing = try await store.list()
        #expect(listing.items == [finished] && listing.damaged.isEmpty)
        let project = try #require(try await store.movie(item.id))
        #expect(project.zooms.count == 1 && project.hasSystemAudio)
        #expect(try await store.movieSource(finished).cursor.samples.count == 2)
    }
}

/// Measures a finished file: ZABER_MEASURE=<file.mov>
@Test(.enabled(if: ProcessInfo.processInfo.environment["ZABER_MEASURE"] != nil)) func measureFile() async throws {
    let marks = try await measureMarks(URL(filePath: ProcessInfo.processInfo.environment["ZABER_MEASURE"]!), threshold: 0.006)
    print("FLASHES", marks.flashes, "\nBEEPS", marks.beeps)
    let pairs = marks.flashes.compactMap { flash in marks.beeps.min { abs($0 - flash) < abs($1 - flash) }.map { $0 - flash } }
    print("DIFFERENCE", pairs.map { Int(($0 * 1000).rounded()) }, "ms")
}
