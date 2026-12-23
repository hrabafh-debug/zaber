import CoreGraphics
import Foundation

/// Úsek zdrojového záznamu v sekundách.
public struct TimeSpan: Codable, Hashable, Sendable {
    public var start, end: Double
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    public var length: Double { end - start }
}

/// Přiblížení na místo v obraze. `center` je v podílech šířky a výšky, počátek vlevo nahoře.
public struct Zoom: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var span: TimeSpan
    public var scale: Double
    public var center: CGPoint
    public init(id: UUID = UUID(), span: TimeSpan, scale: Double = 1.8, center: CGPoint) {
        self.id = id; self.span = span; self.scale = scale; self.center = center
    }
}

public struct Title: Codable, Hashable, Identifiable, Sendable {
    public enum Position: String, Codable, CaseIterable, Sendable { case top, center, bottom }
    public enum Animation: String, Codable, CaseIterable, Sendable { case fade, slide, typing }

    public var id: UUID
    public var text: String
    public var span: TimeSpan
    public var position: Position
    public var animation: Animation
    public init(id: UUID = UUID(), text: String, span: TimeSpan, position: Position = .bottom, animation: Animation = .slide) {
        self.id = id; self.text = text; self.span = span; self.position = position; self.animation = animation
    }
}

public struct CameraStyle: Codable, Hashable, Sendable {
    public enum Corner: String, Codable, CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }
    public var visible = true
    public var corner = Corner.bottomRight
    /// Průměr jako podíl kratší strany obrazu.
    public var size = 0.24
    public init() {}
}

/// Pohyb obrazu v prostoru během celého videa.
public enum Motion: String, Codable, CaseIterable, Sendable { case none, float, swing, rise }

public struct MovieProject: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public static let minimumLength = 0.1
    public static let defaultClickVolume = 0.5

    public var version = Self.currentVersion
    /// Ponechané části záznamu v pořadí přehrávání.
    public var segments: [TimeSpan]
    /// Přiblížení a texty jsou v čase záznamu, střih je proto neposune mimo dění.
    public var zooms: [Zoom] = []
    public var titles: [Title] = []
    public var style: FrameStyle
    public var showsCursor = true
    public var cursorSize = 1.0
    public var highlightsClicks = true
    public var camera = CameraStyle()
    public var systemVolume = 1.0
    public var microphoneVolume = 1.0
    /// Hlasitost doplněného zvuku kliknutí. Starší úpravy hodnotu nemají a zůstanou beze zvuku.
    public var clickVolume: Double?
    public var hasSystemAudio: Bool
    public var hasMicrophone: Bool
    /// Naklonění ve stupních.
    public var yaw = 0.0
    public var pitch = 0.0
    public var motion = Motion.none

    public init(duration: Double, style: FrameStyle = FrameStyle(), hasSystemAudio: Bool = false, hasMicrophone: Bool = false) {
        segments = [TimeSpan(0, duration)]
        self.style = style; self.hasSystemAudio = hasSystemAudio; self.hasMicrophone = hasMicrophone
        // Mikrofon skutečné kliknutí většinou zachytí, podruhé by rušilo.
        clickVolume = hasMicrophone ? 0 : Self.defaultClickVolume
    }

    public var duration: Double { segments.reduce(0) { $0 + $1.length } }

    /// Čas ve výsledném videu → čas v záznamu.
    public func sourceTime(_ time: Double) -> Double {
        var rest = max(0, time)
        for segment in segments {
            if rest < segment.length { return segment.start + rest }
            rest -= segment.length
        }
        return segments.last?.end ?? 0
    }

    /// Čas v záznamu → čas ve videu; `nil`, když je místo vystřižené.
    public func outputTime(_ source: Double) -> Double? {
        var before = 0.0
        for segment in segments {
            if source >= segment.start, source <= segment.end { return before + source - segment.start }
            before += segment.length
        }
        return nil
    }

    /// Kde ve videu úsek začíná.
    public func outputStart(_ index: Int) -> Double { segments.prefix(index).reduce(0) { $0 + $1.length } }

    public func segmentIndex(at time: Double) -> Int? {
        segments.indices.first { time < outputStart($0) + segments[$0].length } ?? segments.indices.last
    }

    /// - Returns: `false`, když je řez moc blízko kraje úseku.
    @discardableResult
    public mutating func split(at time: Double) -> Bool {
        guard let index = segmentIndex(at: time) else { return false }
        let segment = segments[index], cut = segment.start + time - outputStart(index)
        guard cut - segment.start >= Self.minimumLength, segment.end - cut >= Self.minimumLength else { return false }
        segments.replaceSubrange(index...index, with: [TimeSpan(segment.start, cut), TimeSpan(cut, segment.end)])
        return true
    }

    /// Poslední úsek smazat nejde, video by bylo prázdné.
    @discardableResult
    public mutating func removeSegment(_ index: Int) -> Bool {
        guard segments.count > 1, segments.indices.contains(index) else { return false }
        segments.remove(at: index)
        return true
    }

    /// Posune kraj úseku; nepřekryje sousedy a nevyjede ze záznamu.
    public mutating func trim(_ index: Int, start: Double? = nil, end: Double? = nil, sourceDuration: Double) {
        guard segments.indices.contains(index) else { return }
        let lower = index > 0 ? segments[index - 1].end : 0
        let upper = index + 1 < segments.count ? segments[index + 1].start : sourceDuration
        if let start { segments[index].start = min(max(start, lower), segments[index].end - Self.minimumLength) }
        if let end { segments[index].end = max(min(end, upper), segments[index].start + Self.minimumLength) }
    }

    // MARK: Přiblížení

    static let ramp = 0.8
    /// Obraz se ustálí těsně před kliknutím.
    static let lead = 0.9

    /// Měřítko a střed záběru v daném čase záznamu. Přechody jsou plynulé a okraj obrazu se neodkryje.
    /// Z přiblížení, na které hned navazuje další, obraz rovnou přejede a mezi nimi se neoddálí.
    public func view(at source: Double) -> (scale: Double, center: CGPoint) {
        let whole = (scale: 1.0, center: CGPoint(x: 0.5, y: 0.5))
        guard let zoom = zooms.first(where: { source >= $0.span.start && source < $0.span.end }) else { return whole }
        func framed(_ scale: Double, _ center: CGPoint) -> (scale: Double, center: CGPoint) {
            let half = 0.5 / scale
            return (scale, CGPoint(x: min(max(center.x, half), 1 - half), y: min(max(center.y, half), 1 - half)))
        }
        let ramp = min(Self.ramp, zoom.span.length / 2), entering = Self.ease((source - zoom.span.start) / ramp)
        let joinsNext = zooms.contains { $0.id != zoom.id && abs($0.span.start - zoom.span.end) < 0.02 }
        if let previous = zooms.first(where: { $0.id != zoom.id && abs($0.span.end - zoom.span.start) < 0.02 }), entering < 1 {
            let from = framed(previous.scale, previous.center), to = framed(zoom.scale, zoom.center)
            return framed(from.scale + (to.scale - from.scale) * entering,
                          CGPoint(x: from.center.x + (to.center.x - from.center.x) * entering, y: from.center.y + (to.center.y - from.center.y) * entering))
        }
        let progress = joinsNext ? entering : min(entering, Self.ease((zoom.span.end - source) / ramp))
        return framed(1 + (zoom.scale - 1) * progress, zoom.center)
    }

    static func ease(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// Volné místo pro nové přiblížení nebo `nil`, když tam už jedno je.
    public func freeSpan(at source: Double, length: Double, sourceDuration: Double) -> TimeSpan? {
        guard !zooms.contains(where: { source >= $0.span.start && source < $0.span.end }) else { return nil }
        let lower = zooms.map(\.span.end).filter { $0 <= source }.max() ?? 0
        let upper = zooms.map(\.span.start).filter { $0 > source }.min() ?? sourceDuration
        let span = TimeSpan(max(lower, min(source, upper - length)), min(upper, source + length))
        return span.length >= 0.4 ? span : nil
    }

    public mutating func setZoom(_ id: UUID, span: TimeSpan, sourceDuration: Double) {
        guard let index = zooms.firstIndex(where: { $0.id == id }) else { return }
        let others = zooms.filter { $0.id != id }.map(\.span), old = zooms[index].span
        let lower = others.map(\.end).filter { $0 <= old.start + 0.001 }.max() ?? 0
        let upper = others.map(\.start).filter { $0 >= old.end - 0.001 }.min() ?? sourceDuration
        let start = max(span.start, lower), end = min(span.end, upper)
        if end - start >= 0.4 { zooms[index].span = TimeSpan(start, end) }
    }

    /// Navrhne přiblížení z kliknutí: blízká kliknutí spojí, daleká oddělí.
    public static func automaticZooms(clicks: [CursorTrack.Sample], duration: Double, scale: Double = 1.8) -> [Zoom] {
        var groups: [[CursorTrack.Sample]] = []
        for click in clicks where click.time <= duration && (0...1).contains(click.x) && (0...1).contains(click.y) {
            if let last = groups.last, let previous = last.last, click.time - previous.time < 3,
               last.allSatisfy({ abs($0.x - click.x) < 0.8 / scale && abs($0.y - click.y) < 0.8 / scale }) {
                groups[groups.count - 1].append(click)
            } else {
                groups.append([click])
            }
        }
        var zooms: [Zoom] = []
        for group in groups {
            // Další místo má přednost: předchozí přiblížení kvůli němu skončí dřív, ale nezmizí.
            let wanted = group[0].time - lead
            if let last = zooms.last {
                // Oddálit se jen na okamžik by trhalo, blízká přiblížení proto na sebe navážou.
                let isClose = wanted - last.span.end < 2 * ramp
                zooms[zooms.count - 1].span.end = max(last.span.start + 1.2, isClose ? wanted : last.span.end)
            }
            let start = max(zooms.last?.span.end ?? 0, wanted), end = min(duration, group[group.count - 1].time + 1.8)
            guard end - start >= 1.2 else { continue }
            let xs = group.map(\.x), ys = group.map(\.y)
            zooms.append(Zoom(span: TimeSpan(start, end), scale: scale, center: CGPoint(x: (xs.min()! + xs.max()!) / 2, y: (ys.min()! + ys.max()!) / 2)))
        }
        return zooms
    }

    // MARK: Pohyb v prostoru

    /// Naklonění ve stupních a zmenšení v daném čase výsledného videa.
    public func pose(at time: Double) -> (yaw: Double, pitch: Double, scale: Double) {
        switch motion {
        case .none: return (yaw, pitch, 1)
        case .float: return (yaw + 5 * sin(2 * .pi * time / 7), pitch + 3 * cos(2 * .pi * time / 5.5), 0.94)
        case .swing:
            let progress = Self.ease(time / max(duration, 0.1))
            return (yaw + 14 - 28 * progress, pitch + 4, 0.92)
        case .rise:
            let progress = Self.ease(time / min(1.6, max(duration, 0.1)))
            return (yaw, pitch + 38 * (1 - progress), 0.8 + 0.2 * progress)
        }
    }
}

/// Poloha myši zaznamenaná odděleně od obrazu, v podílech šířky a výšky záběru.
public struct CursorTrack: Sendable, Hashable {
    public struct Sample: Sendable, Hashable {
        public let time, x, y: Double
        public let click: Bool
        public init(time: Double, x: Double, y: Double, click: Bool = false) { self.time = time; self.x = x; self.y = y; self.click = click }

        /// Jeden řádek souboru; při pádu se ztratí nanejvýš poslední.
        public var line: String { String(format: "%.4f %.5f %.5f %d\n", locale: Locale(identifier: "en_US_POSIX"), time, x, y, click ? 1 : 0) }
    }

    public let samples: [Sample]
    public let clicks: [Sample]

    public init(samples: [Sample]) {
        self.samples = samples
        clicks = samples.filter(\.click)
    }

    /// Neúplné a nečitelné řádky se přeskočí.
    public init(text: String) {
        self.init(samples: text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ").compactMap { Double($0) }
            return parts.count == 4 && parts.allSatisfy(\.isFinite) ? Sample(time: parts[0], x: parts[1], y: parts[2], click: parts[3] == 1) : nil
        })
    }

    /// Lehce vyhlazená poloha.
    public func position(at time: Double) -> CGPoint? {
        guard !samples.isEmpty else { return nil }
        let points = [-0.05, 0, 0.05].map { raw(at: time + $0) }
        return CGPoint(x: points.reduce(0) { $0 + $1.x } / 3, y: points.reduce(0) { $0 + $1.y } / 3)
    }

    private func raw(at time: Double) -> CGPoint {
        var low = 0, high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        let after = samples[min(low, samples.count - 1)], before = samples[max(0, low - 1)]
        guard after.time > before.time else { return CGPoint(x: before.x, y: before.y) }
        let part = min(max((time - before.time) / (after.time - before.time), 0), 1)
        return CGPoint(x: before.x + (after.x - before.x) * part, y: before.y + (after.y - before.y) * part)
    }

    /// Kliknutí, jehož kruh je právě vidět, a jeho stáří 0–1.
    public func ripple(at time: Double, length: Double = 0.45) -> (point: CGPoint, progress: Double)? {
        guard let click = clicks.last(where: { $0.time <= time }), time - click.time < length else { return nil }
        return (CGPoint(x: click.x, y: click.y), (time - click.time) / length)
    }
}
