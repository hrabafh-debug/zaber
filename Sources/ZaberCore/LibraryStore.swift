import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

public enum LibraryError: LocalizedError {
    case unreadableImage
    case cannotEncode
    case notAFile

    public var errorDescription: String? {
        switch self {
        case .unreadableImage: "Obrázek se nepodařilo přečíst. Soubor je poškozený nebo v nepodporovaném formátu."
        case .notAFile: "Odkaz z webu načíst nejde. Uložte obrázek do Macu a přetáhněte soubor."
        case .cannotEncode: "Obrázek se nepodařilo vytvořit. Zkuste zavřít jiné aplikace a akci opakovat."
        }
    }
}

/// Knihovna na disku. Každý snímek má vlastní složku, originál se po uložení nemění.
public actor LibraryStore {
    public struct Listing: Sendable {
        public let items: [ShotItem]
        /// Složky, které se nepodařilo přečíst.
        public let damaged: [String]
        public let insights: [UUID: Insight]
    }

    public nonisolated let root: URL

    public init(root: URL) { self.root = root }

    public nonisolated func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    public nonisolated func originalURL(_ id: UUID) -> URL { folder(id).appending(path: "original.png") }
    public nonisolated func thumbnailURL(_ id: UUID) -> URL { folder(id).appending(path: "thumb.png") }
    private nonisolated func itemURL(_ id: UUID) -> URL { folder(id).appending(path: "item.json") }
    private nonisolated func editURL(_ id: UUID) -> URL { folder(id).appending(path: "edit.json") }

    public nonisolated func movieURL(_ id: UUID) -> URL { folder(id).appending(path: "screen.mov") }
    private nonisolated func projectURL(_ id: UUID) -> URL { folder(id).appending(path: "movie.json") }
    private nonisolated func insightURL(_ id: UUID) -> URL { folder(id).appending(path: "insight.json") }

    public func list() throws -> Listing {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var items: [ShotItem] = [], damaged: [String] = [], insights: [UUID: Insight] = [:]
        for url in try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            if let item = try? decode(ShotItem.self, from: itemURL(id)), item.id == id,
               FileManager.default.fileExists(atPath: originalURL(id).path) {
                items.append(item)
                // Popis je odvozený; když chybí nebo nejde přečíst, analýza ho vytvoří znovu.
                insights[id] = try? decode(Insight.self, from: insightURL(id))
            } else {
                damaged.append(url.lastPathComponent)
            }
        }
        return Listing(items: items.sorted { $0.createdAt > $1.createdAt }, damaged: damaged, insights: insights)
    }

    /// Složka se připraví stranou a na místo se přesune až celá.
    public func add(_ image: CGImage, item: ShotItem, document: EditDocument = EditDocument()) throws {
        guard let png = Renderer.encode(image, as: .png, pointScale: item.scale) else { throw LibraryError.cannotEncode }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let temporary = root.appending(path: ".new-\(item.id.uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            try png.write(to: temporary.appending(path: "original.png"))
            try encoder.encode(item).write(to: temporary.appending(path: "item.json"))
            try encoder.encode(document).write(to: temporary.appending(path: "edit.json"))
            try thumbnail(image, document).write(to: temporary.appending(path: "thumb.png"))
            try FileManager.default.moveItem(at: temporary, to: folder(item.id))
        } catch {
            // Úklid rozdělané složky; hlásí se původní chyba.
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    // MARK: Nahrávky

    /// Rozdělaná nahrávka na disku. Soubory do ní zapisuje nahrávání, po pádu z ní jde obsah obnovit.
    public struct Draft: Sendable {
        public let folder: URL
        public let item: ShotItem
        public var screen: URL { folder.appending(path: "screen.mov") }
        public var camera: URL { folder.appending(path: "camera.mov") }
        public var cursor: URL { folder.appending(path: "cursor.txt") }
        fileprivate var project: URL { folder.appending(path: "movie.json") }
        fileprivate var owner: URL { folder.appending(path: "pid") }
    }

    public func beginRecording(_ item: ShotItem, project: MovieProject) throws -> Draft {
        let draft = Draft(folder: root.appending(path: ".rec-\(item.id.uuidString)", directoryHint: .isDirectory), item: item)
        try FileManager.default.createDirectory(at: draft.folder, withIntermediateDirectories: true)
        try encoder.encode(item).write(to: draft.folder.appending(path: "item.json"), options: .atomic)
        try encoder.encode(project).write(to: draft.project, options: .atomic)
        try Data("\(ProcessInfo.processInfo.processIdentifier)".utf8).write(to: draft.owner, options: .atomic)
        return draft
    }

    /// Nahrávky, které zůstaly po pádu. Ty, které právě píše jiný proces, vynechá.
    public func unfinishedRecordings() -> [Draft] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.lastPathComponent.hasPrefix(".rec-") }.compactMap { folder in
            guard let item = try? decode(ShotItem.self, from: folder.appending(path: "item.json")) else { return nil }
            let draft = Draft(folder: folder, item: item)
            if let text = try? String(contentsOf: draft.owner, encoding: .utf8), let pid = pid_t(text), Self.isSameProgram(pid) { return nil }
            return draft
        }
    }

    /// Číslo procesu může po pádu dostat jiný program, proto rozhoduje i název.
    private static func isSameProgram(_ pid: pid_t) -> Bool {
        func name(_ pid: pid_t) -> String? {
            var buffer = [CChar](repeating: 0, count: 256)
            return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
        }
        return name(pid).map { $0 == name(getpid()) } ?? false
    }

    /// Dokončí nahrávku: doplní délku a titulní snímek a přesune ji do knihovny.
    public func finishRecording(_ draft: Draft) async throws -> ShotItem {
        let asset = AVURLAsset(url: draft.screen, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { throw MovieError.noVideo }
        let range = try await track.load(.timeRange), size = try await track.load(.naturalSize), duration = range.end.seconds
        guard duration >= 2 * MovieProject.minimumLength else { throw MovieError.noVideo }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .positiveInfinity; generator.requestedTimeToleranceAfter = .positiveInfinity
        // První okamžik bývá před děním, vezme se kousek po začátku.
        let poster = try await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600)).image
        guard let png = Renderer.encode(poster, as: .png, pointScale: draft.item.scale) else { throw LibraryError.cannotEncode }
        var project = try decode(MovieProject.self, from: draft.project)
        project.segments = [TimeSpan(0, duration)]
        if project.zooms.isEmpty { project.zooms = MovieProject.automaticZooms(clicks: Self.cursor(at: draft.cursor).clicks, duration: duration) }
        let old = draft.item
        let item = ShotItem(id: old.id, number: old.number, name: old.name, createdAt: old.createdAt, source: .recording,
                            pixelWidth: Int(size.width), pixelHeight: Int(size.height), scale: old.scale, duration: duration)
        try png.write(to: draft.folder.appending(path: "original.png"), options: .atomic)
        try thumbnail(poster, EditDocument(style: project.style)).write(to: draft.folder.appending(path: "thumb.png"), options: .atomic)
        try encoder.encode(EditDocument(style: project.style)).write(to: draft.folder.appending(path: "edit.json"), options: .atomic)
        try encoder.encode(project).write(to: draft.project, options: .atomic)
        try encoder.encode(item).write(to: draft.folder.appending(path: "item.json"), options: .atomic)
        try? FileManager.default.removeItem(at: draft.owner)
        try FileManager.default.moveItem(at: draft.folder, to: folder(item.id))
        return item
    }

    /// Zruší nahrávku, ve které nic není. Cokoli s obsahem patří do Koše.
    public func discard(_ draft: Draft) throws {
        try FileManager.default.trashItem(at: draft.folder, resultingItemURL: nil)
    }

    private static func cursor(at url: URL) -> CursorTrack { CursorTrack(text: (try? String(contentsOf: url, encoding: .utf8)) ?? "") }

    /// Zdroje pro editor videa; u obyčejného snímku je zdrojem obrázek.
    public func movieSource(_ item: ShotItem) throws -> MovieSource {
        guard let duration = item.duration else {
            // Značky a hlavně rozostření už musí být v obrázku, originál by skrytý obsah prozradil.
            var document = try document(item.id)
            document.style = FrameStyle(background: .none)
            guard let image = Renderer.render(image: try image(item.id), document: document, maxSide: 3840) else { throw LibraryError.cannotEncode }
            return .still(image)
        }
        let camera = folder(item.id).appending(path: "camera.mov")
        guard FileManager.default.fileExists(atPath: movieURL(item.id).path) else { throw MovieError.cannotRead }
        return MovieSource(screen: movieURL(item.id), camera: FileManager.default.fileExists(atPath: camera.path) ? camera : nil,
                           cursor: Self.cursor(at: folder(item.id).appending(path: "cursor.txt")),
                           size: CGSize(width: item.pixelWidth, height: item.pixelHeight), duration: duration)
    }

    public func movie(_ id: UUID) throws -> MovieProject? {
        guard FileManager.default.fileExists(atPath: projectURL(id).path) else { return nil }
        return try decode(MovieProject.self, from: projectURL(id))
    }

    /// U nahrávky se podle vzhledu obnoví i náhled v knihovně.
    public func save(_ project: MovieProject, for item: ShotItem) throws {
        try encoder.encode(project).write(to: projectURL(item.id), options: .atomic)
        guard item.duration != nil else { return }
        let document = EditDocument(style: project.style)
        try thumbnail(image(item.id), document).write(to: thumbnailURL(item.id), options: .atomic)
        try encoder.encode(document).write(to: editURL(item.id), options: .atomic)
    }

    public func rename(_ item: ShotItem, to name: String) throws -> ShotItem {
        var renamed = item
        renamed.name = name
        try encoder.encode(renamed).write(to: itemURL(item.id), options: .atomic)
        return renamed
    }

    /// Přejmenuje snímek jen tehdy, když má pořád očekávaný název. Uživatelův název tak nejde přepsat.
    public func rename(_ id: UUID, from expected: String, to name: String) throws -> ShotItem? {
        let current = try decode(ShotItem.self, from: itemURL(id))
        return current.name == expected ? try rename(current, to: name) : nil
    }

    public func save(_ insight: Insight, for id: UUID) throws {
        try encoder.encode(insight).write(to: insightURL(id), options: .atomic)
    }

    public func image(_ id: UUID) throws -> CGImage { try Self.loadImage(at: originalURL(id)) }

    /// Chybějící úpravy znamenají neupravený snímek; poškozené se hlásí, aby se nepřepsaly.
    public func document(_ id: UUID) throws -> EditDocument { try savedDocument(id) }

    /// Totéž bez čekání; zápisy jsou atomické, takže nejde přečíst rozepsaný soubor.
    public nonisolated func savedDocument(_ id: UUID) throws -> EditDocument {
        guard FileManager.default.fileExists(atPath: editURL(id).path) else { return EditDocument() }
        return try decode(EditDocument.self, from: editURL(id))
    }

    public func save(_ document: EditDocument, image: CGImage, for id: UUID) throws {
        try encoder.encode(document).write(to: editURL(id), options: .atomic)
        try thumbnail(image, document).write(to: thumbnailURL(id), options: .atomic)
    }

    /// Přesune snímek do Koše a vrátí jeho nové umístění, aby šel vrátit zpět.
    public func trash(_ id: UUID) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: folder(id), resultingItemURL: &trashed)
        return trashed as URL?
    }

    public func restore(_ id: UUID, from trashed: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: folder(id))
    }

    /// Načte obrázek včetně otočení uloženého v metadatech fotografie.
    public static func loadImage(at url: URL) throws -> CGImage {
        // ImageIO by jinak webovou adresu samo stáhlo.
        guard url.isFileURL else { throw LibraryError.notAFile }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw LibraryError.unreadableImage }
        return try loadImage(from: source)
    }

    public static func loadImage(data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw LibraryError.unreadableImage }
        return try loadImage(from: source)
    }

    private static func loadImage(from source: CGImageSource) throws -> CGImage {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        } else {
            let side = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                           properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ] as CFDictionary)
        }
        guard let image else { throw LibraryError.unreadableImage }
        return image
    }

    private func thumbnail(_ image: CGImage, _ document: EditDocument) throws -> Data {
        guard let small = Renderer.render(image: image, document: document, maxSide: 640),
              let data = Renderer.encode(small, as: .png) else { throw LibraryError.cannotEncode }
        return data
    }

    private nonisolated func decode<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}

public enum Czech {
    /// 1 snímek, 2 snímky, 5 snímků.
    public static func snapshots(_ count: Int) -> String {
        let word = switch count {
        case 1: "snímek"
        case 2...4: "snímky"
        default: "snímků"
        }
        return "\(count)\u{00A0}\(word)"
    }

    /// Čtvrtý pád: zachránit 1 nahrávku, 2 nahrávky, 5 nahrávek.
    public static func recordings(_ count: Int) -> String {
        let word = switch count {
        case 1: "nahrávku"
        case 2...4: "nahrávky"
        default: "nahrávek"
        }
        return "\(count)\u{00A0}\(word)"
    }

    /// Čas nahrávky, například 1:05.
    public static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}
