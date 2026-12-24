import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZaberCore

extension NSWindow {
    /// The user decides the window size, the content must not change it.
    static func hosting(_ view: some View) -> NSViewController {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        return controller
    }

    /// The colored background reaches under the title bar and the window is always dark.
    func immerse() {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named: .darkAqua)
    }
}

final class LibraryWindow: NSWindow {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1080, height: 680),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = "Záběr"
        titleVisibility = .hidden
        immerse()
        isReleasedWhenClosed = false
        contentMinSize = CGSize(width: 780, height: 520)
        contentViewController = Self.hosting(LibraryView(model: model))
        setContentSize(CGSize(width: 1080, height: 680))
        center()
        // The name stays the same so that the saved window position is kept.
        setFrameAutosaveName("Knihovna")
    }

    private var selected: ShotItem? { model.visibleItems.first { $0.id == model.selection } }

    @objc func copy(_ sender: Any?) { if let selected { Task { _ = await model.copy(selected) } } }
    @objc func paste(_ sender: Any?) { Task { await model.pasteFromClipboard() } }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:)) ? selected != nil && selected?.duration == nil : super.validateMenuItem(item)
    }
}

final class EditorWindow: NSWindow {
    let model: EditorModel
    let canvas: CanvasView
    private let app: AppModel

    init(model: EditorModel, app: AppModel) {
        self.model = model
        self.app = app
        canvas = CanvasView(model: model)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1120, height: 740),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = model.item.name
        immerse()
        isReleasedWhenClosed = false
        contentMinSize = CGSize(width: 680, height: 480)
        contentViewController = Self.hosting(EditorView(
            model: model, canvas: canvas,
            isDefaultStyle: { app.defaultStyle == $0 && $0.background != .none },
            setDefaultStyle: { app.defaultStyle = $0 },
            saveAs: { [weak self] in self?.saveDocumentAs(nil) },
            animate: { Task { await model.flush(); app.animate(model.item) } }
        ))
        setContentSize(CGSize(width: 1120, height: 740))
        center()
        initialFirstResponder = canvas
    }

    func renamed(_ item: ShotItem) {
        model.renamed(item)
        title = item.name
    }

    /// Keys nobody handled (focus in the right panel) belong to the canvas.
    override func keyDown(with event: NSEvent) {
        if firstResponder === canvas || !canvas.handleKey(event) { super.keyDown(with: event) }
    }

    private var textEditor: NSTextView? { firstResponder as? NSTextView }

    @objc func undo(_ sender: Any?) {
        if let textEditor { textEditor.undoManager?.undo() } else { model.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if let textEditor { textEditor.undoManager?.redo() } else { model.redo() }
    }

    @objc func copy(_ sender: Any?) { Task { await model.copy() } }

    @objc func delete(_ sender: Any?) { model.deleteSelected() }

    @objc func zoomIn(_ sender: Any?) { canvas.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { canvas.zoomOut() }
    @objc func zoomToFit(_ sender: Any?) { canvas.zoomToFit() }
    @objc func zoomToWidth(_ sender: Any?) { canvas.zoomToWidth() }
    @objc func zoomToActualSize(_ sender: Any?) { canvas.zoomToActualSize() }

    @objc func saveDocumentAs(_ sender: Any?) {
        canvas.commitText()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.showsContentTypes = true
        panel.nameFieldStringValue = app.exportName(model.item, document: model.document)
        panel.beginSheetModal(for: self) { [model] response in
            guard response == .OK, let url = panel.url else { return }
            let isJPEG = UTType(filenameExtension: url.pathExtension)?.conforms(to: .jpeg) == true
            Task {
                do {
                    let data = try await Exporter.data(image: model.image, document: model.document, format: isJPEG ? .jpeg : .png, scale: model.item.scale)
                    try data.write(to: url, options: .atomic)
                } catch {
                    model.reportError(L("The image couldn't be saved"), error)
                }
            }
        }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): textEditor?.undoManager?.canUndo ?? model.canUndo
        case #selector(redo(_:)): textEditor?.undoManager?.canRedo ?? model.canRedo
        case #selector(delete(_:)): model.selection != nil
        default: super.validateMenuItem(item)
        }
    }
}
