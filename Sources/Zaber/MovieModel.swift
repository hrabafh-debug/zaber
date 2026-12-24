import AVFoundation
import AppKit
import Observation
import ZaberCore

@Observable
final class MovieModel {
    enum Selection: Hashable { case segment(Int), zoom(UUID), title(UUID) }

    private(set) var item: ShotItem
    private(set) var source: MovieSource
    private(set) var project: MovieProject
    var selection: Selection?
    private(set) var time = 0.0
    private(set) var isPlaying = false
    private(set) var frames: [CGImage] = []
    /// Fraction of the export completed; `nil` when nothing is being exported.
    private(set) var exportProgress: Double?
    private(set) var canvas = CGSize(width: 16, height: 9)

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored var reportError: (String, any Error) -> Void = { _, _ in }
    @ObservationIgnored var onSaved: () -> Void = {}
    @ObservationIgnored private let store: LibraryStore

    private var undoStack: [MovieProject] = []
    private var redoStack: [MovieProject] = []
    @ObservationIgnored private var lastCoalescing: (key: String, time: Date)?
    @ObservationIgnored private var savedProject: MovieProject
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var isDiscarded = false
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var needsBuild = false
    @ObservationIgnored private var builtStructure: Structure?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var exporting: Task<Void, Never>?
    @ObservationIgnored private var seeking: Double?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var isDragging = false
    /// The player is still seeking to where it should play from; its time isn't valid yet.
    @ObservationIgnored private var isStarting = false

    /// What changes the tracks themselves; other edits only redraw the frame.
    private struct Structure: Equatable {
        let segments: [TimeSpan], system: Double, microphone: Double, click: Double?, camera: Bool
        init(_ project: MovieProject) { segments = project.segments; system = project.systemVolume; microphone = project.microphoneVolume; click = project.clickVolume; camera = project.camera.visible }
    }

    init(item: ShotItem, source: MovieSource, project: MovieProject, store: LibraryStore) {
        self.item = item; self.source = source; self.project = project; self.store = store
        savedProject = project
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.isStarting else { return }
                self.time = min(time.seconds, self.project.duration)
                if self.time >= self.project.duration - 0.02 { self.pause() }
            }
        }
        build()
        Task { await loadFrames() }
    }

    var isStill: Bool { source.still != nil }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var sourceTime: Double { project.sourceTime(time) }
    var selectedZoom: Zoom? { if case .zoom(let id) = selection { project.zooms.first { $0.id == id } } else { nil } }
    var selectedTitle: Title? { if case .title(let id) = selection { project.titles.first { $0.id == id } } else { nil } }

    // MARK: Changes

    func change(coalescing key: String? = nil, _ body: (inout MovieProject) -> Void) {
        var next = project
        body(&next)
        guard next != project else { return }
        let now = Date()
        if let key, let last = lastCoalescing, last.key == key, isDragging || now.timeIntervalSince(last.time) < 1 {} else { undoStack.append(project) }
        lastCoalescing = key.map { ($0, now) }
        redoStack = []
        apply(next)
    }

    /// Dragging on the timeline is one step no matter how long it takes.
    func beginDrag() { lastCoalescing = nil; isDragging = true }
    func endDrag() { lastCoalescing = nil; isDragging = false }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project); lastCoalescing = nil
        apply(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project); lastCoalescing = nil
        apply(next)
    }

    private func apply(_ next: MovieProject) {
        project = next
        time = min(time, next.duration)
        switch selection {
        case .segment(let index) where !next.segments.indices.contains(index): selection = nil
        case .zoom(let id) where !next.zooms.contains { $0.id == id }: selection = nil
        case .title(let id) where !next.titles.contains { $0.id == id }: selection = nil
        default: break
        }
        build()
        scheduleSave()
    }

    // MARK: Cutting and elements

    func split() { change { $0.split(at: time) } }

    func trim(_ index: Int, start: Double? = nil, end: Double? = nil) {
        pause()
        change(coalescing: "trim-\(index)") { $0.trim(index, start: start, end: end, sourceDuration: source.duration) }
    }

    func addZoom() {
        guard let span = project.freeSpan(at: sourceTime, length: 3, sourceDuration: source.duration) else { NSSound.beep(); return }
        let point = source.cursor.position(at: sourceTime).map { CGPoint(x: min(max($0.x, 0), 1), y: min(max($0.y, 0), 1)) }
        let zoom = Zoom(span: span, center: point ?? CGPoint(x: 0.5, y: 0.5))
        change { $0.zooms.append(zoom) }
        selection = .zoom(zoom.id)
    }

    func suggestZooms() {
        change { $0.zooms = MovieProject.automaticZooms(clicks: source.cursor.clicks, duration: source.duration) }
        selection = nil
    }

    func updateZoom(_ id: UUID, coalescing key: String, _ body: (inout Zoom) -> Void) {
        change(coalescing: "\(key)-\(id)") { project in
            guard let index = project.zooms.firstIndex(where: { $0.id == id }) else { return }
            body(&project.zooms[index])
        }
    }

    func moveZoom(_ id: UUID, to span: TimeSpan) {
        change(coalescing: "move-\(id)") { $0.setZoom(id, span: span, sourceDuration: source.duration) }
    }

    func addTitle() {
        let start = min(sourceTime, max(0, source.duration - 0.5))
        let title = Title(text: "Text", span: TimeSpan(start, min(source.duration, start + 3)))
        change { $0.titles.append(title) }
        selection = .title(title.id)
        // At the start it is still easing in, moving ahead shows it right away.
        if let shown = project.outputTime(min(start + 0.7, title.span.end)) { pause(); seek(shown) }
    }

    func updateTitle(_ id: UUID, coalescing key: String, _ body: (inout Title) -> Void) {
        change(coalescing: "\(key)-\(id)") { project in
            guard let index = project.titles.firstIndex(where: { $0.id == id }) else { return }
            body(&project.titles[index])
            let span = project.titles[index].span, start = min(max(0, span.start), source.duration - 0.3)
            project.titles[index].span = TimeSpan(start, min(source.duration, max(start + 0.3, span.end)))
        }
    }

    func deleteSelected() {
        switch selection {
        case .segment(let index): change { $0.removeSegment(index) }
        case .zoom(let id): change { $0.zooms.removeAll { $0.id == id } }
        case .title(let id): change { $0.titles.removeAll { $0.id == id } }
        case nil: return
        }
        selection = nil
    }

    var canDelete: Bool {
        if case .segment = selection { return project.segments.count > 1 }
        return selection != nil
    }

    // MARK: Playback

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        if time >= project.duration - 0.05 { time = 0 }
        isPlaying = true; isStarting = true
        player.seek(to: MovieAssembly.time(time), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.isStarting = false
                if self?.isPlaying == true { self?.player.play() }
            }
        }
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        player.pause()
    }

    func seek(_ target: Double) {
        time = min(max(0, target), project.duration)
        // Fast dragging must not pile up requests, only the last one ever waits.
        seeking = time
        runSeek()
    }

    private func runSeek() {
        guard !isSeeking, let target = seeking else { return }
        seeking = nil; isSeeking = true
        // There is no frame at the very end anymore.
        let last = max(0, project.duration - 1.0 / 60)
        player.seek(to: MovieAssembly.time(min(target, last)), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.isSeeking = false; self?.runSeek() }
        }
    }

    private func build() {
        needsBuild = true
        guard building == nil else { return }
        building = Task {
            defer { building = nil }
            while needsBuild {
                needsBuild = false
                let project = project
                do {
                    let assembly = try await MovieAssembly.make(project: project, source: source, maxSide: 2560)
                    canvas = assembly.size
                    let structure = Structure(project)
                    if structure == builtStructure, let current = player.currentItem {
                        current.videoComposition = assembly.videoComposition
                    } else {
                        let new = AVPlayerItem(asset: assembly.composition)
                        new.videoComposition = assembly.videoComposition
                        new.audioMix = assembly.audioMix
                        player.pause()
                        player.replaceCurrentItem(with: new)
                        builtStructure = structure
                        if isPlaying { play() }
                    }
                    if !isPlaying { seek(time) }
                } catch {
                    if !isDiscarded { reportError(L("The video couldn't be displayed"), error) }
                }
            }
        }
    }

    /// The screenshot has been edited in the meantime; the old blur would reveal hidden content in the video.
    func replace(_ source: MovieSource) {
        self.source = source
        build()
        Task { await loadFrames() }
    }

    func waitForBuild() async { await building?.value }

    /// Small previews under the segments on the timeline.
    private func loadFrames() async {
        if let still = source.still {
            if let small = Renderer.render(image: still, document: EditDocument(style: FrameStyle(background: .none)), maxSide: 160) { frames = [small] }
            return
        }
        guard let screen = source.screen else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: screen))
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = .positiveInfinity; generator.requestedTimeToleranceAfter = .positiveInfinity
        let count = min(48, max(6, Int(source.duration)))
        let times = (0..<count).map { MovieAssembly.time((Double($0) + 0.5) * source.duration / Double(count)) }
        var loaded: [CGImage] = []
        for await result in generator.images(for: times) { if let image = try? result.image { loaded.append(image) } }
        frames = loaded
    }

    // MARK: Export

    func export(_ format: MovieExport.Format, maxSide: CGFloat, to url: URL) {
        guard exporting == nil else { return }
        pause()
        exportProgress = 0
        exporting = Task {
            defer { exporting = nil; exportProgress = nil }
            do {
                try await MovieExport.write(project: project, source: source, format: format, maxSide: maxSide, to: url) { value in
                    Task { @MainActor in if self.exportProgress != nil { self.exportProgress = value } }
                }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                if !Task.isCancelled { reportError(L("The video couldn't be saved"), error) }
            }
        }
    }

    func cancelExport() { exporting?.cancel() }

    // MARK: Saving

    func renamed(_ item: ShotItem) { self.item = item }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await self?.save() }
        }
    }

    func flush() async { saveTask?.cancel(); await save() }

    private func save() async {
        while let writing { await writing.value }
        let current = project
        guard !isDiscarded, current != savedProject else { return }
        let previous = savedProject
        savedProject = current
        let task = Task {
            defer { writing = nil }
            do {
                try await store.save(current, for: item)
                onSaved()
            } catch {
                savedProject = previous
                reportError(L("The edits couldn't be saved"), error)
            }
        }
        writing = task
        await task.value
    }

    /// The window is closing: the player has to be released right away.
    func close() {
        pause()
        exporting?.cancel()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
    }

    func discard() { saveTask?.cancel(); isDiscarded = true }
}
