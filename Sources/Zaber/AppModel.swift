import AppKit
import Observation
import UniformTypeIdentifiers
import ZaberCore

@Observable
final class AppModel {
    let store: LibraryStore
    let sharing: Sharing
    private(set) var items: [ShotItem] = []
    private(set) var damaged: [String] = []
    private(set) var isLoaded = false
    /// Roste s každou úpravou, aby se náhled načetl znovu.
    private(set) var thumbnailVersions: [UUID: Int] = [:]
    private(set) var insights: [UUID: Insight] = [:]
    /// Snímky, u kterých čtení selhalo; samo se neopakuje.
    private(set) var failedAnalyses: Set<UUID> = []
    /// Hledání vždy ukáže knihovnu.
    var query = "" { didSet { if !query.isEmpty { section = .all } } }
    var filter = LibraryFilter.all
    /// Co se vyfotí tlačítkem na úvodní obrazovce.
    var homeKind = CaptureKind.area
    var recordKind = CaptureKind.screen
    var recordsSystemAudio: Bool { didSet { defaults.set(recordsSystemAudio, forKey: "recordsSystemAudio") } }
    var recordsMicrophone: Bool { didSet { defaults.set(recordsMicrophone, forKey: "recordsMicrophone") } }
    var recordsCamera: Bool { didSet { defaults.set(recordsCamera, forKey: "recordsCamera") } }
    /// Kdy začalo běžící nahrávání.
    var recordingSince: Date?
    var webAddress = "" { didSet { if webAddress != oldValue { webMessage = nil } } }
    var webOptions = WebOptions()
    private(set) var webMessage: String?
    private(set) var isLoadingWeb = false
    @ObservationIgnored private var webTask: Task<Void, Never>?
    var section = LibrarySection.all
    var selection: UUID?
    var hasPermission = true
    /// Jednorázová zpráva nad knihovnou.
    var notice: String?
    /// Naposledy smazaný snímek, který jde ještě vrátit.
    private(set) var trashed: (item: ShotItem, url: URL)?

    @ObservationIgnored var openEditor: (ShotItem) -> Void = { _ in }
    /// Otevře snímek v editoru videa.
    @ObservationIgnored var animate: (ShotItem) -> Void = { _ in }
    @ObservationIgnored var closeEditor: (UUID) -> Void = { _ in }
    @ObservationIgnored var renamed: (ShotItem) -> Void = { _ in }
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var importImages: () -> Void = {}
    @ObservationIgnored var capture: (CaptureKind) -> Void = { _ in }
    @ObservationIgnored var reportError: (String, any Error) -> Void = { _, _ in }
    @ObservationIgnored var registerHotKey: (CaptureKind, Shortcut) -> Bool = { _, _ in true }
    /// Nabídne zahození nahrávky, kterou nejde obnovit.
    @ObservationIgnored var asksToDiscard: (any Error) -> Bool = { _ in false }
    @ObservationIgnored var suspendHotKeys: (Bool) -> Void = { _ in }
    @ObservationIgnored var shortcutsChanged: () -> Void = {}
    @ObservationIgnored var readText: @Sendable (CGImage) async throws -> [Insight.Line] = Analyzer.readText
    @ObservationIgnored var suggest: @Sendable (String) async -> Analyzer.Suggestion? = Analyzer.suggest
    @ObservationIgnored private var analysis: Task<Void, Never>?
    @ObservationIgnored private var lastNumber = 0
    private var searchIndex = SearchIndex()
    private var shortcuts: [String: Shortcut]
    var readsText: Bool { didSet { defaults.set(readsText, forKey: "readsText"); analyzePending() } }
    var namesAutomatically: Bool { didSet { defaults.set(namesAutomatically, forKey: "namesAutomatically") } }
    var usesLanguageModel: Bool { didSet { defaults.set(usesLanguageModel, forKey: "usesLanguageModel") } }
    var showsDetail: Bool { didSet { defaults.set(showsDetail, forKey: "showsDetail") } }
    @ObservationIgnored private let defaults: UserDefaults

    init(root: URL, defaults: UserDefaults = .standard, sharesOnlyLocally: Bool = false) {
        store = LibraryStore(root: root)
        // Vedle knihovny, aby se sdílená kopie nikdy nepletla s originálem.
        sharing = Sharing(root: root.deletingLastPathComponent().appending(path: root.lastPathComponent + "-Sdileni"), loopbackOnly: sharesOnlyLocally)
        self.defaults = defaults
        func flag(_ key: String, _ standard: Bool = true) -> Bool { defaults.object(forKey: key) as? Bool ?? standard }
        recordsSystemAudio = flag("recordsSystemAudio")
        recordsMicrophone = flag("recordsMicrophone", false)
        recordsCamera = flag("recordsCamera", false)
        readsText = flag("readsText")
        namesAutomatically = flag("namesAutomatically")
        usesLanguageModel = flag("usesLanguageModel")
        showsDetail = flag("showsDetail", false)
        shortcuts = defaults.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode([String: Shortcut].self, from: $0) } ?? [:]
        sharing.onChange = { [weak self] in self?.leaveEmptyFilter() }
    }

    var visibleItems: [ShotItem] { searchIndex.filter(items, query: query).filter(isIncluded) }

    private func isIncluded(_ item: ShotItem) -> Bool { filter == .shared ? sharing.share(for: item.id) != nil : filter.includes(item.source) }

    /// Filtry, které mají co ukázat.
    var usedFilters: [LibraryFilter] { LibraryFilter.allCases.filter { filter in items.contains { filter == .shared ? sharing.share(for: $0.id) != nil : filter.includes($0.source) } } }

    /// Filtr bez položek v nabídce není, knihovna by vypadala prázdná.
    private func leaveEmptyFilter() { if !usedFilters.contains(filter) { filter = .all } }

    /// Všechny štítky s počtem snímků, nejčastější první.
    var tagCounts: [(tag: String, count: Int)] {
        Dictionary(grouping: items.flatMap { insights[$0.id]?.tags ?? [] }, by: \.self)
            .map { ($0.key, $0.value.count) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.localizedCompare($1.0) == .orderedAscending }
    }

    // MARK: Zkratky

    func shortcut(_ kind: CaptureKind) -> Shortcut { shortcuts[kind.rawValue] ?? kind.defaultShortcut }

    /// - Returns: hláška pro uživatele, když zkratku nejde použít. Původní pak zůstává.
    func setShortcut(_ shortcut: Shortcut, for kind: CaptureKind) -> String? {
        let old = self.shortcut(kind)
        guard shortcut != old else { return nil }
        if let other = CaptureKind.allCases.first(where: { $0 != kind && self.shortcut($0).label == shortcut.label }) {
            return "Zkratku \(shortcut.label) už má akce „\(other.title)“."
        }
        guard registerHotKey(kind, shortcut) else {
            _ = registerHotKey(kind, old)
            return "Zkratku \(shortcut.label) už používá macOS nebo ji nejde použít. Zvolte jinou."
        }
        shortcuts[kind.rawValue] = shortcut
        saveShortcuts()
        return nil
    }

    func resetShortcuts() -> String? {
        // Nejdřív uvolnit všechny: výchozí zkratku jedné akce může držet jiná.
        suspendHotKeys(true)
        shortcuts = [:]
        saveShortcuts()
        let taken = CaptureKind.allCases.filter { !registerHotKey($0, $0.defaultShortcut) }
        return taken.isEmpty ? nil : "Některé výchozí zkratky nejde použít, má je macOS nebo jiná aplikace: " + taken.map(\.defaultShortcut.label).joined(separator: ", ")
    }

    private func saveShortcuts() {
        defaults.set(try? JSONEncoder().encode(shortcuts), forKey: "shortcuts")
        shortcutsChanged()
    }

    // MARK: Popis snímků

    /// Přečte postupně všechny snímky, které popis ještě nemají, od nejnovějšího.
    func analyzePending() {
        guard analysis == nil else { return }
        analysis = Task {
            defer { analysis = nil }
            while readsText, let item = items.first(where: { insights[$0.id] == nil && !failedAnalyses.contains($0.id) }) {
                await analyze(item)
            }
        }
    }

    func waitForAnalysis() async { await analysis?.value }

    func analyzeAgain(_ item: ShotItem) {
        failedAnalyses.remove(item.id)
        analyzePending()
    }

    private func analyze(_ item: ShotItem) async {
        do {
            let lines = try await readText(try await store.image(item.id))
            var insight = Insight(lines: lines, tags: Heuristics.tags(for: lines))
            var name = Heuristics.name(for: lines, imageSize: CGSize(width: item.pixelWidth, height: item.pixelHeight))
            if usesLanguageModel, let suggestion = await suggest(insight.text) {
                name = suggestion.name
                insight.summary = suggestion.summary
                let known = Set(insight.tags.map(\.folded))
                insight.tags += suggestion.tags.filter { !$0.isEmpty && !known.contains($0.folded) }
            }
            // Snímek mohl mezitím skončit v Koši.
            guard items.contains(where: { $0.id == item.id }) else { return }
            try await store.save(insight, for: item.id)
            insights[item.id] = insight
            let defaultName = Self.defaultName(item.createdAt, recording: item.duration != nil)
            if namesAutomatically, let name, let renamed = try await store.rename(item.id, from: defaultName, to: name) {
                replace(renamed)
            }
            reindex(item.id)
        } catch {
            // Výpadek popisu nebrání práci se snímkem; stav ukazuje panel s podrobnostmi.
            failedAnalyses.insert(item.id)
        }
    }

    func setTags(_ tags: [String], for item: ShotItem) async {
        guard var insight = insights[item.id] else { return }
        insight.tags = tags
        insight.tagsEdited = true
        do {
            try await store.save(insight, for: item.id)
            insights[item.id] = insight
            reindex(item.id)
        } catch {
            reportError("Štítky se nepodařilo uložit", error)
        }
    }

    /// Text viditelný v hotovém obrázku. Když nejdou přečíst úpravy, radši nevrátí nic.
    func visibleText(_ item: ShotItem) async -> String {
        guard let insight = insights[item.id], let document = try? await store.document(item.id) else { return "" }
        return insight.visibleText(in: document)
    }

    private func replace(_ item: ShotItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
        renamed(item)
    }

    private func reindex(_ id: UUID) {
        if let item = items.first(where: { $0.id == id }) { searchIndex.update(item, insights[id]) }
    }

    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Zaber/Library", directoryHint: .isDirectory)
    }

    /// Vzhled, který dostane každý nový snímek.
    var defaultStyle: FrameStyle {
        get {
            defaults.data(forKey: "defaultStyle").flatMap { try? JSONDecoder().decode(FrameStyle.self, from: $0) } ?? FrameStyle()
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "defaultStyle") }
    }

    func reload() async {
        do {
            let listing = try await store.list()
            items = listing.items
            damaged = listing.damaged
            insights = listing.insights
            items.forEach { searchIndex.update($0, insights[$0.id]) }
            lastNumber = max(lastNumber, items.map(\.number).max() ?? 0)
            isLoaded = true
            analyzePending()
        } catch {
            reportError("Knihovnu se nepodařilo načíst", error)
        }
    }

    @discardableResult
    func add(_ image: CGImage, name: String? = nil, source: ShotItem.Source, scale: Double) async -> ShotItem? {
        let now = Date()
        let item = ShotItem(
            number: nextNumber(), name: name ?? Self.defaultName(now), createdAt: now, source: source,
            pixelWidth: image.width, pixelHeight: image.height, scale: scale
        )
        do {
            try await store.add(image, item: item, document: EditDocument(style: defaultStyle))
            if !items.contains(where: { $0.id == item.id }) { items.insert(item, at: 0) }
            selection = item.id
            // Nový snímek musí být vidět, i když je otevřená jiná část.
            if !filter.includes(item.source) { filter = .all }
            reindex(item.id)
            analyzePending()
            return item
        } catch {
            reportError("Snímek se nepodařilo uložit", error)
            return nil
        }
    }

    /// Vyfotí zadanou adresu, nebo běžící focení zruší.
    func captureWeb() {
        if let webTask { return webTask.cancel() }
        let url: URL
        do { url = try WebCapture.url(from: webAddress) } catch { webMessage = error.localizedDescription; return }
        webMessage = nil
        isLoadingWeb = true
        webTask = Task {
            defer { webTask = nil; isLoadingWeb = false }
            do {
                let shot = try await WebCapture(options: webOptions).capture(url)
                try Task.checkCancellation()
                guard await add(shot.image, name: shot.title.isEmpty ? url.host() : String(shot.title.prefix(120)), source: .web, scale: shot.scale) != nil else { return }
                if shot.isCut { notice = "Stránka je velmi dlouhá, snímek obsahuje jen prvních \(Int(WebCapture.maximumHeight)) bodů." }
                filter = .all
                section = .all
            } catch {
                if !Task.isCancelled { webMessage = error.localizedDescription }
            }
        }
    }

    func nextNumber() -> Int {
        lastNumber += 1
        return lastNumber
    }

    /// Zařadí hotovou nahrávku, která už na disku je.
    func insert(_ item: ShotItem) {
        if !items.contains(where: { $0.id == item.id }) { items.insert(item, at: 0) }
        selection = item.id
        if !filter.includes(item.source) { filter = .all }
        reindex(item.id)
        analyzePending()
    }

    /// Dokončí nahrávky, které zůstaly po pádu aplikace.
    func recoverRecordings() async {
        var recovered = 0
        for draft in await store.unfinishedRecordings() {
            do {
                _ = try await store.finishRecording(draft)
                recovered += 1
            } catch MovieError.noVideo {
                // Spadlo to dřív, než se cokoli zapsalo.
                try? await store.discard(draft)
            } catch {
                if asksToDiscard(error) { try? await store.discard(draft) }
            }
        }
        if recovered > 0 { notice = "Po nečekaném ukončení se podařilo zachránit \(Czech.recordings(recovered)). Najdete je v\u{A0}knihovně." }
    }

    static func defaultName(_ date: Date, recording: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "cs_CZ")
        formatter.dateFormat = "d.\u{A0}M.\u{A0}yyyy H.mm.ss"
        return "\(recording ? "Nahrávka" : "Snímek") \(formatter.string(from: date))"
    }

    func importFiles(_ urls: [URL]) async {
        for url in urls {
            do {
                let image = try await Task.detached { try LibraryStore.loadImage(at: url) }.value
                await add(image, name: url.deletingPathExtension().lastPathComponent, source: .imported, scale: 1)
            } catch {
                reportError("Soubor „\(url.lastPathComponent)“ se nepodařilo importovat", error)
            }
        }
    }

    func pasteFromClipboard() async {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]) as? [URL], !urls.isEmpty {
            await importFiles(urls)
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            do { await add(try LibraryStore.loadImage(data: data), source: .imported, scale: 1) }
            catch { reportError("Obrázek ze schránky se nepodařilo vložit", error) }
        } else {
            NSSound.beep()
        }
    }

    func rename(_ item: ShotItem, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != item.name else { return }
        do {
            let renamed = try await store.rename(item, to: name)
            replace(renamed)
            reindex(item.id)
        } catch {
            reportError("Snímek se nepodařilo přejmenovat", error)
        }
    }

    // MARK: Sdílení

    /// Vytvoří odkaz na současnou podobu položky. Nic se nesdílí jinak než tímhle krokem.
    func share(_ item: ShotItem, lifetime: Sharing.Lifetime, allowsComments: Bool) async {
        do {
            let title = exportName(item, document: try? store.savedDocument(item.id))
            try await sharing.create(item: item.id, title: title, kind: item.duration == nil ? .png : .mp4, lifetime: lifetime, allowsComments: allowsComments) {
                let url = FileManager.default.temporaryDirectory.appending(path: "zaber-sdileni-\(UUID().uuidString)")
                if item.duration == nil {
                    try await exportedPNG(item).write(to: url)
                } else {
                    let source = try await store.movieSource(item)
                    let project = try await store.movie(item.id) ?? MovieProject(duration: source.duration)
                    try await MovieExport.write(project: project, source: source, format: .mp4, maxSide: 1920, to: url)
                }
                // Položka mohla mezitím skončit v Koši, pak se sdílet nesmí.
                guard items.contains(where: { $0.id == item.id }) else {
                    try? FileManager.default.removeItem(at: url)
                    throw CancellationError()
                }
                return url
            }
            // Totéž, když do Koše šla až během zápisu.
            if !items.contains(where: { $0.id == item.id }) { await stopSharing(item) }
        } catch is CancellationError {
        } catch {
            reportError("Odkaz se nepodařilo vytvořit", error)
        }
    }

    func stopSharing(_ item: ShotItem) async {
        for share in sharing.shares where share.itemID == item.id {
            do { try await sharing.revoke(share) } catch { reportError("Odkaz už neplatí, jeho soubor se ale nepodařilo přesunout do Koše", error) }
        }
    }

    func moveToTrash(_ item: ShotItem) async {
        closeEditor(item.id)
        // Smazaná položka nesmí zůstat dostupná přes odkaz.
        await stopSharing(item)
        do {
            let url = try await store.trash(item.id)
            let index = visibleItems.firstIndex { $0.id == item.id }
            items.removeAll { $0.id == item.id }
            leaveEmptyFilter()
            if selection == item.id {
                // Vybere se soused, kterého uživatel vidí.
                let left = visibleItems
                selection = index.flatMap { left.isEmpty ? nil : left[min($0, left.count - 1)].id }
            }
            trashed = url.map { (item, $0) }
            // Odkaz mohl vzniknout během přesunu.
            await stopSharing(item)
        } catch {
            reportError("Snímek se nepodařilo přesunout do Koše", error)
        }
    }

    func restoreTrashed() async {
        guard let last = trashed else { return }
        trashed = nil
        do {
            try await store.restore(last.item.id, from: last.url)
            await reload()
            selection = last.item.id
        } catch {
            reportError("Snímek se nepodařilo vrátit. Zkuste ho obnovit přímo z Koše", error)
        }
    }

    func forgetTrashed() { trashed = nil }

    func thumbnailChanged(_ id: UUID) { thumbnailVersions[id, default: 0] += 1 }

    /// Hotový obrázek s úpravami jako PNG.
    func exportedPNG(_ item: ShotItem) async throws -> Data {
        let image = try await store.image(item.id)
        let document = try await store.document(item.id)
        return try await Exporter.data(image: image, document: document, format: .png, scale: item.scale)
    }

    func copy(_ item: ShotItem) async -> Bool {
        // Video se do schránky nehodí, má vlastní export.
        guard item.duration == nil else { NSSound.beep(); return false }
        do {
            Exporter.copy(try await exportedPNG(item))
            return true
        } catch {
            reportError("Snímek se nepodařilo zkopírovat", error)
            return false
        }
    }

    /// Název souboru pro export. Když by prozradil text, který je v obrázku skrytý, použije se neutrální.
    func exportName(_ item: ShotItem, document: EditDocument?) -> String {
        guard let document, insights[item.id]?.isRevealed(by: item.name, in: document) != true else {
            return Exporter.fileName(Self.defaultName(item.createdAt, recording: item.duration != nil))
        }
        return Exporter.fileName(item.name)
    }

    /// Data pro přetažení do jiné aplikace; obrázek se vytvoří až při puštění.
    func dragProvider(_ item: ShotItem) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = exportName(item, document: try? store.savedDocument(item.id))
        let store = store
        if item.duration != nil {
            provider.registerFileRepresentation(for: .mpeg4Movie, visibility: .all) { completion in
                nonisolated(unsafe) let completion = completion
                Task.detached {
                    let url = FileManager.default.temporaryDirectory.appending(path: "zaber-pretazeni-\(UUID().uuidString).mp4")
                    do {
                        let source = try await store.movieSource(item)
                        let project = try await store.movie(item.id) ?? MovieProject(duration: source.duration)
                        try await MovieExport.write(project: project, source: source, format: .mp4, maxSide: 3840, to: url)
                        completion(url, false, nil)
                    } catch {
                        completion(nil, false, error)
                    }
                    // Systém si soubor při dokončení zkopíroval.
                    try? FileManager.default.removeItem(at: url)
                }
                return nil
            }
            return provider
        }
        provider.registerDataRepresentation(for: .png) { completion in
            // Systém dovoluje zavolat dokončení z libovolného vlákna, jen to nemá v typu.
            nonisolated(unsafe) let completion = completion
            Task.detached {
                do {
                    let image = try await store.image(item.id)
                    let document = try await store.document(item.id)
                    completion(try await Exporter.data(image: image, document: document, format: .png, scale: item.scale), nil)
                } catch {
                    completion(nil, error)
                }
            }
            return nil
        }
        return provider
    }
}

enum Exporter {
    nonisolated static func data(image: CGImage, document: EditDocument, format: Renderer.Format, scale: Double) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            guard let result = Renderer.render(image: image, document: document),
                  let data = Renderer.encode(result, as: format, pointScale: scale) else { throw LibraryError.cannotEncode }
            return data
        }.value
    }

    static func copy(text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    static func copy(_ png: Data) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
    }

    /// Název použitelný jako jméno souboru.
    static func fileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
        return cleaned.hasPrefix(".") ? "_" + cleaned : cleaned
    }
}
