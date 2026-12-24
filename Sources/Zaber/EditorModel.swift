import AppKit
import Observation
import ZaberCore

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, rectangle, ellipse, text, highlight, blur, step, crop

    var id: Self { self }

    var title: String {
        switch self {
        case .select: L("Select")
        case .arrow: L("Arrow")
        case .rectangle: L("Rectangle")
        case .ellipse: L("Ellipse")
        case .text: "Text"
        case .highlight: L("Highlight")
        case .blur: L("Blur")
        case .step: L("Step Number")
        case .crop: L("Crop")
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
    /// The highlighter has its own color, yellow keeps the text readable.
    private var highlightColor = Palette.inks[1].value
    var color: RGBA { tool == .highlight ? highlightColor : inkColor }
    private(set) var thickness = 1
    private(set) var justCopied = false
    /// Canvas zoom for the label, 1 = actual size. Set by the canvas.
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

    /// Thicknesses derived from the screenshot size, so markup suits both a crop and a full screen.
    var widths: [CGFloat] {
        let base = min(28, max(3, max(imageSize.width, imageSize.height) / 200))
        return [base * 0.6, base, base * 1.8].map { ($0 * 2).rounded() / 2 }
    }
    var width: CGFloat { widths[thickness] }

    // MARK: Changes and history

    /// One undoable change. Quick changes with the same key (a slider) merge into one step.
    func change(coalescing key: String? = nil, _ body: (inout EditDocument) -> Void) {
        var next = document
        body(&next)
        guard next != document else { return }
        let now = Date()
        if let key, let last = lastCoalescing, last.key == key, now.timeIntervalSince(last.time) < 1 {
            // Continuing the same step, the previous state is already in the history.
        } else {
            undoStack.append(document)
        }
        lastCoalescing = key.map { ($0, now) }
        redoStack = []
        apply(next)
    }

    /// Mouse dragging: intermediate changes are written to the history only on release.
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

    // MARK: Edits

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

    // MARK: Saving and export

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await self?.save() }
        }
    }

    /// The screenshot got a new name in the library.
    func renamed(_ item: ShotItem) { self.item = item }

    /// Saves pending changes right away, for example before closing. Returns only after the write is done.
    func flush() async {
        saveTask?.cancel()
        await save()
    }

    private func save() async {
        // A write in progress has to finish, otherwise the app could quit in the middle of it.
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
                // The next change or closing the window will save again.
                savedDocument = previous
                reportError(L("The edits couldn't be saved"), error)
            }
        }
        writing = task
        await task.value
    }

    /// The screenshot is on its way to the Trash, nothing gets saved anymore.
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
            reportError(L("The image couldn't be copied"), error)
        }
    }
}
