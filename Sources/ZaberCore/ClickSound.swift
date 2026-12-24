import AVFoundation

/// Mouse button sound. It is computed, no third-party recording is used.
enum ClickSound {
    static let rate = 48_000.0
    static let length = 0.12

    /// A press and, a moment later, a quieter release.
    static let samples: [Float] = {
        var seed: UInt32 = 0x2545F491
        func noise() -> Double {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            return Double(seed) / Double(UInt32.max) * 2 - 1
        }
        var output = [Double](repeating: 0, count: Int(rate * length))
        for (start, strength, pitch) in [(0.0, 1.0, 2_300.0), (0.075, 0.45, 3_100.0)] {
            var low = 0.0
            for index in Int(start * rate)..<output.count {
                let t = Double(index) / rate - start
                low += 0.45 * (noise() - low)
                let attack = min(1, t / 0.0004)
                let snap = low * exp(-t / 0.0022), ring = sin(2 * .pi * pitch * t) * exp(-t / 0.0035) * 0.55
                let body = sin(2 * .pi * 210 * t) * exp(-t / 0.011) * 0.35
                output[index] += strength * attack * (snap + ring + body)
            }
        }
        let peak = output.map(abs).max() ?? 1
        // The end fades to silence so it doesn't pop.
        return output.enumerated().map { Float($1 / peak * 0.9 * min(1, Double(output.count - 1 - $0) / 480)) }
    }()

    /// - Returns: `nil` when the kept segments contain no click.
    static func insert(into composition: AVMutableComposition, project: MovieProject, clicks: [CursorTrack.Sample]) async throws -> AVMutableCompositionTrack? {
        let times = outputTimes(project: project, clicks: clicks)
        guard !times.isEmpty else { return nil }
        let asset = AVURLAsset(url: try await maker.url())
        guard let sound = try await asset.loadTracks(withMediaType: .audio).first,
              let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        for (index, start) in times.enumerated() {
            // The next click cuts off the previous sound, and the last one must not extend the video.
            let end = index + 1 < times.count ? times[index + 1] : project.duration
            let part = min(length, end - start)
            guard part > 0.001 else { continue }
            try target.insertTimeRange(CMTimeRange(start: .zero, duration: MovieAssembly.time(part)), of: sound, at: MovieAssembly.time(start))
        }
        withExtendedLifetime(asset) {}
        return target
    }

    static func outputTimes(project: MovieProject, clicks: [CursorTrack.Sample]) -> [Double] {
        project.segments.enumerated().flatMap { index, segment in
            let start = project.outputStart(index)
            return clicks.filter { $0.time >= segment.start && $0.time < segment.end }.map { start + $0.time - segment.start }.sorted()
        }
    }

    private static let maker = Maker()

    private actor Maker {
        private var file: URL?

        func url() throws -> URL {
            if let file, FileManager.default.fileExists(atPath: file.path) { return file }
            let url = FileManager.default.temporaryDirectory.appending(path: "zaber-click-\(UUID().uuidString).caf")
            let samples = ClickSound.samples
            guard let format = AVAudioFormat(standardFormatWithSampleRate: ClickSound.rate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData?[0]
            else { throw MovieError.exportFailed(L("the click sound can't be prepared")) }
            buffer.frameLength = buffer.frameCapacity
            for (index, value) in samples.enumerated() { channel[index] = value }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            file = url
            return url
        }
    }
}
