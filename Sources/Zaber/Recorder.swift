import AppKit
@preconcurrency import AVFoundation
import ScreenCaptureKit
import ZaberCore

/// Zapisuje jeden soubor po sekundových částech, aby po pádu zůstal čitelný. Volá se jen z jedné fronty.
nonisolated final class SampleWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let system: AVAssetWriterInput?
    private let microphone: AVAssetWriterInput?
    private(set) var start: CMTime?
    private var last = CMTime.invalid
    private var lastPicture: CVPixelBuffer?
    /// Snímky, které kodek nestihl přijmout.
    private(set) var dropped = 0

    init(url: URL, width: Int, height: Int, system hasSystem: Bool = false, microphone hasMicrophone: Bool = false) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(value: 1, timescale: 1)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: min(45_000_000, max(3_000_000, width * height * 6)), AVVideoExpectedSourceFrameRateKey: 60, AVVideoMaxKeyFrameIntervalDurationKey: 2],
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        func audio(_ channels: Int) -> AVAssetWriterInput {
            AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 96000 * channels])
        }
        // Pořadí stop je pevné, editor podle něj pozná zvuk Macu a mikrofon.
        system = hasSystem ? audio(2) : nil
        microphone = hasMicrophone ? audio(1) : nil
        for input in [video, system, microphone].compactMap(\.self) {
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw MovieError.exportFailed("formát záznamu není podporovaný") }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? MovieError.exportFailed("soubor nejde vytvořit") }
    }

    var error: (any Error)? { writer.status == .failed ? writer.error : nil }

    /// Začátek určí první snímek, nebo ho předepíše jiný zápis, aby byly časy společné.
    func begin(at time: CMTime) {
        guard start == nil else { return }
        start = time
        writer.startSession(atSourceTime: time)
    }

    func append(picture: CVPixelBuffer, at time: CMTime) {
        begin(at: time)
        guard let start, time >= start, writer.status == .writing else { return }
        lastPicture = picture
        // Změna může dorazit až po zopakovaném snímku s pozdějším časem; ztratit se nesmí, jen se posune těsně za něj.
        let time = last.isValid && time <= last ? last + CMTime(value: 1, timescale: 240) : time
        guard video.isReadyForMoreMediaData else { dropped += 1; return }
        if adaptor.append(picture, withPresentationTime: time) { last = time }
    }

    /// Obraz, který se nemění, systém neposílá. Bez opakování by čekal i zápis zvuku.
    func repeatPicture(at time: CMTime) {
        guard let lastPicture, last.isValid, (time - last).seconds > 0.4 else { return }
        append(picture: lastPicture, at: time)
    }

    enum Sound { case system, microphone }

    func append(_ sound: Sound, _ sample: CMSampleBuffer) {
        guard let start, let input = sound == .system ? system : microphone, writer.status == .writing,
              sample.presentationTimeStamp + sample.duration > start, input.isReadyForMoreMediaData else { return }
        input.append(sample)
    }

    func finish(at time: CMTime) async throws {
        guard let start, writer.status == .writing else {
            writer.cancelWriting()
            throw writer.error ?? MovieError.noVideo
        }
        repeatPicture(at: time)
        for input in [video, system, microphone] { input?.markAsFinished() }
        writer.endSession(atSourceTime: max(time, start))
        nonisolated(unsafe) let writer = writer
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? MovieError.exportFailed("soubor nejde dokončit") }
    }
}

/// Nahrává obraz, zvuk, kameru a polohu myši do rozdělané položky knihovny.
nonisolated final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Options: Sendable {
        var width: Int, height: Int
        /// Část obrazovky v bodech; `nil` znamená celý zdroj.
        var area: CGRect?
        var systemAudio = false, microphone = false
        var camera: String?
        var tracksWindow: CGWindowID?
        /// Oblast záběru v globálních souřadnicích s počátkem vlevo nahoře.
        var region: CGRect
    }

    // Veškerý stav patří této frontě.
    private let queue = DispatchQueue(label: "cz.local.zaber.nahravani", qos: .userInitiated)
    private let writer: SampleWriter
    private var cameraWriter: SampleWriter?
    private let stream: SCStream
    private(set) var session: AVCaptureSession?
    private let pointerFile: FileHandle
    private var pointer: (any DispatchSourceTimer)?
    private var heartbeat: (any DispatchSourceTimer)?
    private var region: CGRect
    private let trackedWindow: CGWindowID?
    private var ticks = 0
    private var clicks = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
    private var lastSample: CursorTrack.Sample?, lastWritten: CursorTrack.Sample?
    private var stopped = false
    /// Kdy zdroj sám skončil; za tímto okamžikem by byl jen zamrzlý obraz.
    private var endedAt: CMTime?
    private let onFailure: @Sendable (any Error) -> Void

    init(draft: LibraryStore.Draft, filter: SCContentFilter, options: Options, onFailure: @escaping @Sendable (any Error) -> Void) throws {
        self.onFailure = onFailure
        region = options.region; trackedWindow = options.tracksWindow
        let settings = SCStreamConfiguration()
        settings.width = options.width; settings.height = options.height
        if let area = options.area { settings.sourceRect = area }
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        settings.queueDepth = 8
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.colorSpaceName = CGColorSpace.itur_709
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        settings.scalesToFit = true
        settings.capturesAudio = options.systemAudio
        settings.excludesCurrentProcessAudio = true
        settings.sampleRate = 48000; settings.channelCount = 2
        settings.captureMicrophone = options.microphone
        writer = try SampleWriter(url: draft.screen, width: options.width, height: options.height, system: options.systemAudio, microphone: options.microphone)
        FileManager.default.createFile(atPath: draft.cursor.path, contents: nil)
        pointerFile = try FileHandle(forWritingTo: draft.cursor)
        let relay = Relay()
        stream = SCStream(filter: filter, configuration: settings, delegate: relay)
        super.init()
        relay.target = self; self.relay = relay
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if options.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if options.microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        if let camera = options.camera { try prepareCamera(camera, url: draft.camera) }
    }

    private var relay: Relay?
    /// SCStream chce delegáta už při vzniku, kdy nahrávání ještě není hotové.
    private final class Relay: NSObject, SCStreamDelegate, @unchecked Sendable {
        weak var target: ScreenRecorder?
        func stream(_ stream: SCStream, didStopWithError error: any Error) { target?.fail(error) }
    }

    private func prepareCamera(_ id: String, url: URL) throws {
        guard let device = AVCaptureDevice(uniqueID: id) else { return }
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureVideoDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecordingError.camera }
        session.addInput(input); session.addOutput(output)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let wide = session.sessionPreset == .hd1280x720
        cameraWriter = try SampleWriter(url: url, width: wide ? 1280 : Int(size.width), height: wide ? 720 : Int(size.height))
        self.session = session
    }

    static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    func start() async throws {
        // Kamera se rozbíhá nejdéle, začíná proto první.
        if let session { await withCheckedContinuation { done in queue.async { session.startRunning(); done.resume() } } }
        do { try await stream.startCapture() } catch { session?.stopRunning(); throw error }
        queue.async { [self] in
            guard !stopped else { return }
            pointer = timer(every: 1.0 / 60) { [weak self] in self?.samplePointer() }
            heartbeat = timer(every: 0.25) { [weak self] in
                guard let self else { return }
                writer.repeatPicture(at: Self.now)
                if let error = writer.error { fail(error) }
            }
        }
    }

    private func timer(every seconds: Double, _ action: @escaping @Sendable () -> Void) -> any DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: seconds, leeway: .milliseconds(2))
        timer.setEventHandler(handler: action)
        timer.resume()
        return timer
    }

    /// Ukončí nahrávání a počká, až jsou soubory celé.
    func stop() async throws {
        let end = queue.sync { endedAt } ?? Self.now
        try? await stream.stopCapture()   // Zdroj už mohl skončit sám, soubor se dokončí i tak.
        session?.stopRunning()
        await withCheckedContinuation { done in
            queue.async { [self] in
                stopped = true
                pointer?.cancel(); heartbeat?.cancel()
                if let lastSample, lastSample != lastWritten { write(lastSample) }
                try? pointerFile.close()
                done.resume()
            }
        }
        // Bez kamery nahrávka pořád dává smysl.
        try? await cameraWriter?.finish(at: end)
        try await writer.finish(at: end)
    }

    var droppedFrames: Int { queue.sync { writer.dropped } }
    /// Okamžik, od kterého se počítá čas záznamu.
    var startTime: CMTime? { queue.sync { writer.start } }

    private func fail(_ error: any Error) {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            endedAt = Self.now
            pointer?.cancel(); heartbeat?.cancel()
            onFailure(error)
        }
    }

    // MARK: Obraz a zvuk

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid else { return }
        switch type {
        case .screen:
            guard let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, let picture = sample.imageBuffer else { return }
            writer.append(picture: picture, at: sample.presentationTimeStamp)
        case .audio: writer.append(.system, sample)
        case .microphone: writer.append(.microphone, sample)
        @unknown default: break
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let start = writer.start, let cameraWriter, let picture = sample.imageBuffer else { return }
        let clock = session?.synchronizationClock ?? CMClockGetHostTimeClock()
        cameraWriter.begin(at: start)
        cameraWriter.append(picture: picture, at: CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock()))
    }

    // MARK: Myš

    private func samplePointer() {
        guard !stopped, let start = writer.start, let location = CGEvent(source: nil)?.location else { return }
        ticks += 1
        if let trackedWindow, ticks % 6 == 0, let frame = Self.frame(of: trackedWindow) { region = frame }
        guard region.width > 0, region.height > 0 else { return }
        let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown), click = count != clicks
        clicks = count
        let sample = CursorTrack.Sample(time: (Self.now - start).seconds, x: (location.x - region.minX) / region.width, y: (location.y - region.minY) / region.height, click: click)
        if let last = lastWritten, last.x == sample.x, last.y == sample.y, !click { lastSample = sample; return }
        // Po klidu se zapíše i jeho konec, jinak by se kurzor sunul celou přestávku.
        if let lastSample, lastSample != lastWritten { write(lastSample) }
        write(sample)
        lastSample = sample
    }

    private func write(_ sample: CursorTrack.Sample) {
        try? pointerFile.write(contentsOf: Data(sample.line.utf8))
        lastWritten = sample
    }

    private static func frame(of window: CGWindowID) -> CGRect? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]]
        return (list?.first?[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }
}

enum RecordingError: LocalizedError {
    case camera, cameraMissing, microphoneDenied, cameraDenied, interrupted(String)

    var errorDescription: String? {
        switch self {
        case .camera: "Kameru se nepodařilo spustit. Zkontrolujte, jestli ji nepoužívá jiná aplikace."
        case .cameraMissing: "Není připojená žádná kamera. Připojte ji, nebo kameru před nahráváním vypněte."
        case .microphoneDenied: "Záběr nemá povolený mikrofon. Povolte ho v Nastavení systému › Soukromí a zabezpečení › Mikrofon, nebo ho před nahráváním vypněte."
        case .cameraDenied: "Záběr nemá povolenou kameru. Povolte ji v Nastavení systému › Soukromí a zabezpečení › Kamera, nebo ji před nahráváním vypněte."
        case .interrupted(let reason): "Nahrávání se zastavilo (\(reason)). Všechno do té chvíle je v knihovně."
        }
    }
}
