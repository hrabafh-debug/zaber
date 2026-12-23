import AppKit
import Observation
import ZaberCore

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, rectangle, ellipse, text, highlight, blur, step, crop

    var id: Self { self }

    var title: String {
        switch self {
        case .select: "Výběr"
        case .arrow: "Šipka"
        case .rectangle: "Obdélník"
        case .ellipse: "Elipsa"
        case .text: "Text"
        case .highlight: "Zvýraznění"
        case .blur: "Rozostření"
        case .step: "Číslo kroku"
        case .crop: "Ořez"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .highlight: "highlighter"
        case .blur: "checkerboard.rectangle"
        case .step: "1.circle.fill"
        case .crop: "crop"
        }
    }

    var key: String {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "o"
        case .text: "t"
        case .highlight: "h"
        case .blur: "b"
        case .step: "n"
        case .crop: "c"
        }
    }

    var kind: Annotation.Kind? { Annotation.Kind(rawValue: rawValue) }
}

@Observable
final class EditorModel {
    private(set) var item: ShotItem
    let image: CGImage
    private(set) var document: EditDocument
    var tool: Tool = .select { didSet { if tool != oldValue { if tool != .select { selection = nil }; onChange() } } }
    var selection: UUID? { didSet { if selection != oldValue { onChange() } } }
    private var inkColor = Palette.inks[0].value
    /// Zvýrazňovač má vlastní barvu, žlutá nechá text čitelný.
    private var highlightColor = Palette.inks[1].value
    var color: RGBA { tool == .highlight ? highlightColor : inkColor }
    private(set) var thickness = 1
    private(set) var justCopied = false
    /// Přiblížení plátna pro popisek, 1 = skutečná velikost. Nastavuje ho plátno.
    var magnification: CGFloat = 1

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var reportError: (String, any Error) -> Void = { _, _ in }
    @ObservationIgnored var onSaved: () -> Void = {}
    @ObservationIgnored private let store: LibraryStore

    private var undoStack: [EditDocument] = []
    private var redoStack: [EditDocument] = []
    @ObservationIgnored private var dragStart: EditDocument?
    @ObservationIgnored private var lastCoalescing: (key: String, time: Date)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var savedDocument: EditDocument
    @ObservationIgnored private var isDiscarded = false
    @ObservationIgnored private var writing: Task<Void, Never>?

    init(item: ShotItem, image: CGImage, document: EditDocument, store: LibraryStore) {
        self.item = item; self.image = image; self.document = document; self.store = store
        savedDocument = document
    }

    var imageSize: CGSize { CGSize(width: image.width, height: image.height) }
    var layout: Layout { Layout(imageSize: imageSize, document: document) }
    var selected: Annotation? { document.annotations.first { $0.id == selection } }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Tloušťky odvozené z velikosti snímku, aby značky seděly na výřez i celou obrazovku.
    var widths: [CGFloat] {
        let base = min(28, max(3, max(imageSize.width, imageSize.height) / 200))
        return [base * 0.6, base, base * 1.8].map { ($0 * 2).rounded() / 2 }
    }
    var width: CGFloat { widths[thickness] }

    // MARK: Změny a historie

    /// Jedna vratná změna. Rychlé změny se stejným klíčem (posuvník) splynou do jednoho kroku.
    func change(coalescing key: String? = nil, _ body: (inout EditDocument) -> Void) {
        var next = document
        body(&next)
        guard next != document else { return }
        let now = Date()
        if let key, let last = lastCoalescing, last.key == key, now.timeIntervalSince(last.time) < 1 {
            // Pokračování téhož kroku, předchozí stav už je v historii.
        } else {
            undoStack.append(document)
        }
        lastCoalescing = key.map { ($0, now) }
        redoStack = []
        apply(next)
    }

    /// Tažení myší: průběžné změny se do historie zapíšou až při puštění.
    func beginDrag() { dragStart = document }

    func drag(_ body: (inout EditDocument) -> Void) {
        body(&document)
        onChange()
    }

    func endDrag() {
        defer { dragStart = nil }
        guard let dragStart, dragStart != document else { return }
        undoStack.append(dragStart)
        redoStack = []
        lastCoalescing = nil
        apply(document)
    }

    func cancelDrag() {
        guard let dragStart else { return }
        document = dragStart
        self.dragStart = nil
        onChange()
    }

    func undo() {
        cancelDrag()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        restore(next)
    }

    private func restore(_ next: EditDocument) {
        lastCoalescing = nil
        if !next.annotations.contains(where: { $0.id == selection }) { selection = nil }
        apply(next)
    }

    private func apply(_ next: EditDocument) {
        document = next
        onChange()
        scheduleSave()
    }

    // MARK: Úpravy

    func setColor(_ color: RGBA) {
        if tool == .highlight || selected?.kind == .highlight { highlightColor = color } else { inkColor = color }
        updateSelected { $0.color = color }
    }

    func setThickness(_ index: Int) {
        thickness = index
        let width = width
        updateSelected { $0.width = width }
    }

    func updateSelected(_ body: (inout Annotation) -> Void) {
        guard let selection else { return }
        change { document in
            guard let index = document.annotations.firstIndex(where: { $0.id == selection }) else { return }
            body(&document.annotations[index])
        }
    }

    func deleteSelected() {
        guard let selection else { return }
        change { $0.annotations.removeAll { $0.id == selection } }
        self.selection = nil
    }

    // MARK: Ukládání a export

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await self?.save() }
        }
    }

    /// Snímek dostal v knihovně nový název.
    func renamed(_ item: ShotItem) { self.item = item }

    /// Uloží rozpracované změny hned, například před zavřením. Vrátí se až po dokončení zápisu.
    func flush() async {
        saveTask?.cancel()
        await save()
    }

    private func save() async {
        // Běžící zápis musí doběhnout, jinak by ukončení aplikace mohlo přijít uprostřed něj.
        while let writing { await writing.value }
        let current = document
        guard !isDiscarded, current != savedDocument else { return }
        let previous = savedDocument
        savedDocument = current
        let task = Task {
            defer { writing = nil }
            do {
                try await store.save(current, image: image, for: item.id)
                onSaved()
            } catch {
                // Další změna nebo zavření okna uložení zopakuje.
                savedDocument = previous
                reportError("Úpravy se nepodařilo uložit", error)
            }
        }
        writing = task
        await task.value
    }

    /// Snímek míří do Koše, už se nic neukládá.
    func discard() {
        saveTask?.cancel()
        isDiscarded = true
    }

    func copy() async {
        do {
            Exporter.copy(try await Exporter.data(image: image, document: document, format: .png, scale: item.scale))
            justCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            justCopied = false
        } catch {
            reportError("Obrázek se nepodařilo zkopírovat", error)
        }
    }
}
