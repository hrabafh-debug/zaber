import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Zdroje jednoho videa: nahrávka s volitelnou kamerou, nebo jediný obrázek.
public struct MovieSource: Sendable {
    public var screen: URL?
    public var camera: URL?
    public var cursor: CursorTrack
    public var still: CGImage?
    public var size: CGSize
    /// Délka záznamu; u obrázku nejdelší možné video.
    public var duration: Double

    public init(screen: URL?, camera: URL? = nil, cursor: CursorTrack = CursorTrack(samples: []), still: CGImage? = nil, size: CGSize, duration: Double) {
        self.screen = screen; self.camera = camera; self.cursor = cursor; self.still = still; self.size = size; self.duration = duration
    }

    public static let longestStill = 60.0

    public static func still(_ image: CGImage) -> MovieSource {
        MovieSource(screen: nil, still: image, size: CGSize(width: image.width, height: image.height), duration: longestStill)
    }
}

public enum MovieError: LocalizedError {
    case noVideo, cannotRead, exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noVideo: "V nahrávce není žádný obraz."
        case .cannotRead: "Nahrávku se nepodařilo přečíst. Soubor je poškozený nebo chybí."
        case .exportFailed(let reason): "Video se nepodařilo vytvořit: \(reason)"
        }
    }
}

/// Sestavené video připravené k přehrání i exportu.
public struct MovieAssembly: @unchecked Sendable {
    // Po sestavení se nic z toho nemění, sdílet mezi vlákny je proto bezpečné.
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    public let audioMix: AVAudioMix
    public let size: CGSize

    public static func make(project: MovieProject, source: MovieSource, maxSide: CGFloat = 3840, frameRate: Int32 = 60) async throws -> MovieAssembly {
        let composition = AVMutableComposition(), mix = AVMutableAudioMix()
        guard let screenTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: 1) else { throw MovieError.noVideo }
        var cameraTrack: AVMutableCompositionTrack?

        let screenURL: URL = if let screen = source.screen { screen } else { try await Carrier.url() }
        let screenAsset = AVURLAsset(url: screenURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await screenAsset.loadTracks(withMediaType: .video).first else { throw MovieError.noVideo }
        try await insert(video, into: screenTrack, project: project)

        var parameters: [AVMutableAudioMixInputParameters] = []
        if source.screen != nil {
            let volumes = (project.hasSystemAudio ? [project.systemVolume] : []) + (project.hasMicrophone ? [project.microphoneVolume] : [])
            for (track, volume) in zip(try await screenAsset.loadTracks(withMediaType: .audio), volumes) where volume > 0 {
                guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try await insert(track, into: target, project: project)
                let input = AVMutableAudioMixInputParameters(track: target)
                input.setVolume(Float(volume), at: .zero)
                parameters.append(input)
            }
            if let camera = source.camera, project.camera.visible {
                let asset = AVURLAsset(url: camera)
                if let track = try? await asset.loadTracks(withMediaType: .video).first {
                    cameraTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: 2)
                    // Stopa svůj soubor nedrží, bez něj by vložení selhalo.
                    if let cameraTrack { try await insert(track, into: cameraTrack, project: project) }
                    withExtendedLifetime(asset) {}
                }
            }
        }
        if let volume = project.clickVolume, volume > 0, let track = try await ClickSound.insert(into: composition, project: project, clicks: source.cursor.clicks) {
            let input = AVMutableAudioMixInputParameters(track: track)
            input.setVolume(Float(volume), at: .zero)
            parameters.append(input)
        }
        mix.inputParameters = parameters

        let renderer = MovieRenderer(project: project, sourceSize: source.size, cursor: source.cursor, still: source.still, maxSide: maxSide)
        let video_ = AVMutableVideoComposition()
        video_.customVideoCompositorClass = MovieCompositor.self
        video_.renderSize = renderer.size
        video_.frameDuration = CMTime(value: 1, timescale: frameRate)
        video_.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video_.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video_.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let duration = try await composition.load(.duration)
        video_.instructions = [MovieInstruction(range: CMTimeRange(start: .zero, duration: duration), renderer: renderer, hasCamera: cameraTrack != nil)]
        return MovieAssembly(composition: composition.copy() as! AVComposition, videoComposition: video_.copy() as! AVVideoComposition,
                             audioMix: mix.copy() as! AVAudioMix, size: renderer.size)
    }

    /// Vloží ponechané úseky. Stopa může začínat později nebo končit dřív než obraz, mezera zůstane prázdná.
    private static func insert(_ track: AVAssetTrack, into target: AVMutableCompositionTrack, project: MovieProject) async throws {
        let available = try await track.load(.timeRange)
        for (index, segment) in project.segments.enumerated() {
            let wanted = CMTimeRange(start: time(segment.start), end: time(segment.end))
            let part = wanted.intersection(available)
            guard part.duration > .zero else { continue }
            try target.insertTimeRange(part, of: track, at: time(project.outputStart(index)) + (part.start - wanted.start))
        }
    }

    public static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
}

final class MovieInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let renderer: MovieRenderer

    init(range: CMTimeRange, renderer: MovieRenderer, hasCamera: Bool) {
        timeRange = range; self.renderer = renderer
        requiredSourceTrackIDs = (hasCamera ? [1, 2] : [1]).map { NSNumber(value: $0) }
    }
}

final class MovieCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferMetalCompatibilityKey as String: true]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    private static let output = CGColorSpace(name: CGColorSpace.itur_709)!

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? MovieInstruction, let buffer = request.renderContext.newPixelBuffer() else {
            return request.finish(with: MovieError.cannotRead)
        }
        autoreleasepool {
            let screen = request.sourceFrame(byTrackID: 1).map { CIImage(cvPixelBuffer: $0) }
            let camera = request.sourceFrame(byTrackID: 2).map { CIImage(cvPixelBuffer: $0) }
            let image = instruction.renderer.image(at: request.compositionTime.seconds, screen: screen, camera: camera)
            MovieRenderer.context.render(image, to: buffer, bounds: CGRect(origin: .zero, size: instruction.renderer.size), colorSpace: Self.output)
        }
        request.finish(withComposedVideoFrame: buffer)
    }
}

/// Prázdné video, které animovanému obrázku dává čas. Vytvoří se jednou a zůstane mezi dočasnými soubory.
enum Carrier {
    static func url() async throws -> URL { try await maker.url() }
    private static let maker = Maker()

    private actor Maker {
        private var task: Task<URL, any Error>?

        func url() async throws -> URL {
            if let url = try? await task?.value, FileManager.default.fileExists(atPath: url.path) { return url }
            let new = Task { try await Self.make() }
            task = new
            return try await new.value
        }

        private static func make() async throws -> URL {
            let url = FileManager.default.temporaryDirectory.appending(path: "zaber-nosic-\(UUID().uuidString).mov")
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            writer.add(input)
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer, writer.startWriting() else { throw MovieError.exportFailed(writer.error?.localizedDescription ?? "nejde zapsat dočasný soubor") }
            writer.startSession(atSourceTime: .zero)
            for second in 0...Int(MovieSource.longestStill) {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(second), timescale: 1))
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: Int64(MovieSource.longestStill), timescale: 1))
            await writer.finishWriting()
            guard writer.status == .completed else { throw MovieError.exportFailed(writer.error?.localizedDescription ?? "nejde zapsat dočasný soubor") }
            return url
        }
    }
}

public enum MovieExport {
    public enum Format: Sendable, Hashable { case mp4, gif }

    /// Vytvoří soubor stranou a na místo ho přesune až hotový.
    public static func write(project: MovieProject, source: MovieSource, format: Format, maxSide: CGFloat, to url: URL,
                             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        // Na stejném disku jako cíl, mezi disky soubor vyměnit nejde.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let temporary = folder.appending(path: "zaber-export-\(UUID().uuidString).\(format == .mp4 ? "mp4" : "gif")")
        defer { try? FileManager.default.removeItem(at: folder) }
        switch format {
        case .mp4:
            let assembly = try await MovieAssembly.make(project: project, source: source, maxSide: maxSide)
            // H.264 přehraje všechno, větší rozměry ale zvládne až HEVC.
            let preset = max(assembly.size.width, assembly.size.height) <= 2560 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetHEVCHighestQuality
            guard let session = AVAssetExportSession(asset: assembly.composition, presetName: preset) else { throw MovieError.exportFailed("formát není k dispozici") }
            session.videoComposition = assembly.videoComposition
            session.audioMix = assembly.audioMix
            session.shouldOptimizeForNetworkUse = true
            nonisolated(unsafe) let running = session
            let watch = Task { for await state in running.states(updateInterval: 0.2) { if case .exporting(let value) = state { progress(value.fractionCompleted) } } }
            defer { watch.cancel() }
            try await session.export(to: temporary, as: .mp4)
        case .gif:
            try await writeGIF(project: project, source: source, maxSide: min(maxSide, 960), to: temporary, progress: progress)
        }
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        progress(1)
    }

    static let gifRate = 15.0

    private static func writeGIF(project: MovieProject, source: MovieSource, maxSide: CGFloat, to url: URL, progress: @Sendable (Double) -> Void) async throws {
        let assembly = try await MovieAssembly.make(project: project, source: source, maxSide: maxSide, frameRate: Int32(gifRate))
        let generator = AVAssetImageGenerator(asset: assembly.composition)
        generator.videoComposition = assembly.videoComposition
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        let count = max(1, Int((project.duration * gifRate).rounded(.down)))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw LibraryError.cannotEncode }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for index in 0..<count {
            try Task.checkCancellation()
            let image = try await generator.image(at: CMTime(value: Int64(index), timescale: Int32(gifRate))).image
            // GIF umí jen setiny sekundy; zaokrouhlení se střídá, aby délka seděla.
            let start = (Double(index) * 100 / gifRate).rounded(), end = (Double(index + 1) * 100 / gifRate).rounded()
            let delay = (end - start) / 100
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: delay, kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
            progress(Double(index + 1) / Double(count))
        }
        guard CGImageDestinationFinalize(destination) else { throw LibraryError.cannotEncode }
    }
}
