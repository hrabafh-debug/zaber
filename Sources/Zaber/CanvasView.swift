import AppKit
import SwiftUI
import ZaberCore

/// The editor canvas. The image is drawn by the same `Renderer` as the export, with only selection marks added.
final class CanvasView: NSView, NSTextFieldDelegate {
    let model: EditorModel

    private enum Drag {
        case create(UUID)
        case move(UUID, last: CGPoint)
        case handle(UUID, isStart: Bool)
        case crop(from: CGPoint, to: CGPoint)
        /// Panning a zoomed screenshot; the last mouse location in canvas coordinates.
        case pan(last: CGPoint)
    }

    private var drag: Drag?
    private var field: NSTextField?
    /// The width of the field that the typed text really takes up.
    private var writtenWidth: CGFloat = 0
    /// Text being typed; it is only written to the document once confirmed.
    private var editing: (item: Annotation, isNew: Bool)?
    static let margin: CGFloat = 36
    /// There is room at the bottom for the zoom controls.
    static let bottomMargin: CGFloat = 60
    static let maxZoom: CGFloat = 8
    /// Manually chosen zoom and position. Without it the whole screenshot is visible.
    private var viewport: (zoom: CGFloat, origin: CGPoint)?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        // A zoomed screenshot must not spill over the side panels.
        clipsToBounds = true
        model.onChange = { [weak self] in self?.needsDisplay = true; self?.window?.invalidateCursorRects(for: self!) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Canvas with the screenshot \(model.item.name)"))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Coordinates

    /// How many window points there are per pixel of the result.
    var zoom: CGFloat { max(fitZoom, viewport?.zoom ?? 0) }

    /// The zoom at which the whole screenshot is visible.
    private var fitZoom: CGFloat {
        let canvas = model.layout.canvas
        let fit = min((bounds.width - 2 * Self.margin) / canvas.width, (bounds.height - Self.margin - Self.bottomMargin) / canvas.height)
        return min(1, max(0.01, fit))
    }

    var origin: CGPoint {
        let canvas = model.layout.canvas, zoom = zoom
        return CGPoint(
            x: Self.position(viewport?.origin.x, content: canvas.width * zoom, view: bounds.width, before: Self.margin, after: Self.margin),
            y: Self.position(viewport?.origin.y, content: canvas.height * zoom, view: bounds.height, before: Self.margin, after: Self.bottomMargin)
        )
    }

    /// What fits is centered; what doesn't can only be panned as far as the edges.
    private static func position(_ wanted: CGFloat?, content: CGFloat, view: CGFloat, before: CGFloat, after: CGFloat) -> CGFloat {
        let free = view - before - after - content
        guard free < 0, let wanted else { return (before + free / 2).rounded() }
        return min(before, max(before + free, wanted))
    }

    // MARK: Zooming and panning

    var isZoomed: Bool { viewport != nil }

    /// Changes the zoom so that the spot under the anchor stays in place. Without an anchor the canvas center is used.
    func setZoom(_ value: CGFloat, anchor: CGPoint? = nil) {
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let old = (zoom: zoom, origin: origin)
        let next = min(Self.maxZoom, value)
        if next <= fitZoom {
            viewport = nil
        } else {
            let ratio = next / old.zoom
            viewport = (next, CGPoint(x: anchor.x - (anchor.x - old.origin.x) * ratio, y: anchor.y - (anchor.y - old.origin.y) * ratio))
            let limited = origin
            viewport?.origin = limited
        }
        viewportChanged()
    }

    func zoomIn() { setZoom(zoom * 1.5) }
    func zoomOut() { setZoom(zoom / 1.5) }
    func zoomToFit() { viewport = nil; viewportChanged() }
    /// Actual size: the screenshot is as large as it was on screen.
    func zoomToActualSize() { setZoom(1 / model.item.scale) }

    /// Zoom to the canvas width, mainly for long pages. Starts at the top when coming from the whole screenshot.
    func zoomToWidth(anchor: CGPoint? = nil) {
        let top = CGPoint(x: bounds.midX, y: origin.y)
        setZoom(min(1, (bounds.width - 2 * Self.margin) / model.layout.canvas.width), anchor: anchor ?? (isZoomed ? nil : top))
    }

    func pan(by delta: CGSize) {
        guard isZoomed else { return }
        let from = origin
        viewport?.origin = CGPoint(x: from.x + delta.width, y: from.y + delta.height)
        // Store only the clamped position, otherwise an invisible offset would pile up past the edge.
        let limited = origin
        viewport?.origin = limited
        viewportChanged()
    }

    private func viewportChanged() {
        layoutField()
        needsDisplay = true
        reportZoom()
    }

    private func reportZoom() {
        let value = zoom * model.item.scale
        if model.magnification != value { model.magnification = value }
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * max(0.1, 1 + event.magnification), anchor: convert(event.locationInWindow, from: nil))
    }

    /// A double tap with two fingers toggles between the whole screenshot and a zoom.
    override func smartMagnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        if isZoomed { return zoomToFit() }
        zoomToWidth(anchor: anchor)
        if !isZoomed { setZoom(zoom * 2, anchor: anchor) }
    }

    override func scrollWheel(with event: NSEvent) {
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        if event.modifierFlags.contains(.command) {
            // Momentum after a flick would keep zooming even after the fingers are lifted.
            guard event.momentumPhase.isEmpty else { return }
            setZoom(zoom * exp(event.scrollingDeltaY * unit * 0.01), anchor: convert(event.locationInWindow, from: nil))
        } else {
            pan(by: CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
        }
    }

    func imagePoint(_ point: CGPoint) -> CGPoint {
        model.layout.toImage(CGPoint(x: (point.x - origin.x) / zoom, y: (point.y - origin.y) / zoom))
    }

    func viewPoint(_ point: CGPoint) -> CGPoint {
        let canvas = model.layout.toCanvas(point)
        return CGPoint(x: canvas.x * zoom + origin.x, y: canvas.y * zoom + origin.y)
    }

    private func viewRect(_ rect: CGRect) -> CGRect {
        let point = viewPoint(rect.origin)
        return CGRect(x: point.x, y: point.y, width: rect.width * zoom, height: rect.height * zoom)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.interpolationQuality = .high
        Renderer.draw(image: model.image, document: model.document, in: ctx, hidden: editing?.item.id)
        ctx.restoreGState()

        if case .crop(let from, let to) = drag {
            let area = viewRect(Self.rect(from, to))
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
            ctx.addRect(viewRect(model.layout.crop))
            ctx.addRect(area)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.stroke(area, width: 1.5)
        }
        if let item = model.selected, editing == nil { drawSelection(item, in: ctx) }
    }

    private func drawSelection(_ item: Annotation, in ctx: CGContext) {
        let area = viewRect(item.bounds).insetBy(dx: -5, dy: -5)
        // For an arrow, handles at the ends are enough, a frame would only get in the way.
        if item.kind != .arrow {
            // White under the color, so the outline is visible on light and dark screenshots alike.
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            ctx.stroke(area, width: 3)
            ctx.setStrokeColor(NSColor(Palette.action).cgColor)
            ctx.stroke(area, width: 1.5)
        }
        ctx.setStrokeColor(NSColor(Palette.action).cgColor)
        ctx.setLineWidth(1.5)
        for point in handles(of: item) {
            let dot = CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: dot)
            ctx.strokeEllipse(in: dot)
        }
    }

    private func handles(of item: Annotation) -> [CGPoint] {
        item.kind == .text || item.kind == .step ? [] : [viewPoint(item.start), viewPoint(item.end)]
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: model.tool == .select ? .arrow : model.tool == .text ? .iBeam : .crosshair)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutField()
        // The size changes in the middle of a SwiftUI layout, so the label is refreshed only after it.
        Task { [weak self] in self?.reportZoom() }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let wasEditing = editing != nil
        commitText()
        window?.makeFirstResponder(self)
        let point = imagePoint(location)
        switch model.tool {
        case .select:
            if event.clickCount == 2, let item = model.selected, item.kind == .text {
                startEditing(item, isNew: false)
                return
            }
            if let item = model.selected,
               let index = handles(of: item).lastIndex(where: { hypot($0.x - location.x, $0.y - location.y) <= 9 }) {
                model.beginDrag()
                drag = .handle(item.id, isStart: index == 0)
                return
            }
            let hit = model.document.annotation(at: point, tolerance: 5 / zoom)
            model.selection = hit?.id
            if let hit {
                model.beginDrag()
                drag = .move(hit.id, last: point)
            } else if isZoomed {
                drag = .pan(last: location)
                NSCursor.closedHand.set()
            }
        case .text:
            // A click outside the text being typed only confirms it.
            guard !wasEditing else { return }
            startEditing(Annotation(kind: .text, start: point, end: point, color: model.color, width: model.width), isNew: true)
        case .step:
            let item = Annotation(kind: .step, start: point, end: point, color: model.color, width: model.width,
                                  text: String(model.document.nextStep))
            model.change { $0.annotations.append(item) }
        case .crop:
            drag = .crop(from: point, to: point)
        case .arrow, .rectangle, .ellipse, .highlight, .blur:
            guard let kind = model.tool.kind else { return }
            let item = Annotation(kind: kind, start: point, end: point, color: model.color, width: model.width)
            model.beginDrag()
            model.drag { $0.annotations.append(item) }
            drag = .create(item.id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = imagePoint(convert(event.locationInWindow, from: nil))
        switch drag {
        case .create(let id):
            update(id) { $0.end = Self.constrained(point, from: $0.start, kind: $0.kind, enabled: event.modifierFlags.contains(.shift)) }
        case .handle(let id, let isStart):
            update(id) { if isStart { $0.start = point } else { $0.end = point } }
        case .move(let id, let last):
            update(id) { $0.move(by: CGSize(width: point.x - last.x, height: point.y - last.y)) }
            drag = .move(id, last: point)
        case .crop(let from, _):
            drag = .crop(from: from, to: point)
            needsDisplay = true
        case .pan(let last):
            let location = convert(event.locationInWindow, from: nil)
            pan(by: CGSize(width: location.x - last.x, height: location.y - last.y))
            drag = .pan(last: location)
        case nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil; needsDisplay = true }
        switch drag {
        case .create(let id):
            // A mere click should not leave an invisible element behind.
            guard let item = model.document.annotations.first(where: { $0.id == id }),
                  hypot(item.rect.width, item.rect.height) * zoom >= 4 else { return model.cancelDrag() }
            model.endDrag()
        case .move, .handle:
            model.endDrag()
        case .crop(let from, let to):
            let area = Self.rect(from, to).intersection(model.layout.crop)
            guard !area.isNull, area.width * zoom >= 8, area.height * zoom >= 8 else { return }
            model.change { $0.crop = area.integral }
            model.tool = .select
            zoomToFit()
        case .pan:
            NSCursor.arrow.set()
        case nil:
            break
        }
    }

    private func update(_ id: UUID, _ body: (inout Annotation) -> Void) {
        model.drag { document in
            guard let index = document.annotations.firstIndex(where: { $0.id == id }) else { return }
            body(&document.annotations[index])
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// With Shift: a square, a circle or an arrow in 45-degree steps.
    static func constrained(_ point: CGPoint, from start: CGPoint, kind: Annotation.Kind, enabled: Bool) -> CGPoint {
        guard enabled else { return point }
        let dx = point.x - start.x, dy = point.y - start.y
        if kind == .arrow {
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4), length = hypot(dx, dy)
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117:
            guard model.selection != nil else { return false }
            model.deleteSelected()
        case 53:
            if drag != nil { drag = nil; model.cancelDrag(); needsDisplay = true }
            else if model.tool != .select { model.tool = .select }
            else { model.selection = nil }
        case 123: return nudge(-step, 0)
        case 124: return nudge(step, 0)
        case 125: return nudge(0, step)
        case 126: return nudge(0, -step)
        default:
            guard let tool = Tool.allCases.first(where: { $0.key == event.charactersIgnoringModifiers?.lowercased() }) else { return false }
            model.tool = tool
        }
        return true
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
        guard let id = model.selection else {
            // With nothing selected, the arrow keys pan the zoomed screenshot.
            guard isZoomed else { return false }
            pan(by: CGSize(width: -dx * 40, height: -dy * 40))
            return true
        }
        model.change(coalescing: "move-\(id)") { document in
            guard let index = document.annotations.firstIndex(where: { $0.id == id }) else { return }
            document.annotations[index].move(by: CGSize(width: dx, height: dy))
        }
        return true
    }

    // MARK: Typing text

    private func startEditing(_ item: Annotation, isNew: Bool) {
        editing = (item, isNew)
        let field = NSTextField(string: item.text)
        field.delegate = self
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = item.color.nsColor
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.usesSingleLineMode = false
        field.setAccessibilityLabel(L("Label text"))
        addSubview(field)
        self.field = field
        layoutField()
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func layoutField() {
        guard let field, let editing else { return }
        field.font = .systemFont(ofSize: editing.item.fontSize * zoom, weight: .semibold)
        let size = field.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: 10_000, height: 10_000)) ?? .zero
        let point = viewPoint(editing.item.start)
        // NSTextField has an inner margin of 2 points.
        writtenWidth = max(40, size.width + editing.item.fontSize * zoom)
        // The field reaches to the canvas edge: if it only grew while typing, the system would keep drawing the original width and the start of the text would disappear.
        field.frame = CGRect(x: point.x - 2, y: point.y, width: max(writtenWidth, bounds.maxX - point.x), height: size.height)
    }

    /// A click in the empty part of the field belongs to the canvas.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let field, let hit, hit !== self, convert(point, from: superview).x > field.frame.minX + writtenWidth else { return hit }
        return self
    }

    func controlTextDidChange(_ notification: Notification) { layoutField() }

    func controlTextDidEndEditing(_ notification: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation) else { return false }
        endEditing()
        window?.makeFirstResponder(self)
        return true
    }

    func commitText() {
        guard let editing, let field else { return }
        let text = field.stringValue
        endEditing()
        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        model.change { document in
            if editing.isNew {
                guard !isEmpty else { return }
                var item = editing.item
                item.text = text
                document.annotations.append(item)
            } else if let index = document.annotations.firstIndex(where: { $0.id == editing.item.id }) {
                if isEmpty { document.annotations.remove(at: index) } else { document.annotations[index].text = text }
            }
        }
        if editing.isNew, !isEmpty { model.tool = .select; model.selection = editing.item.id }
    }

    private func endEditing() {
        // Clear the state first: removing the field ends editing by itself.
        editing = nil
        let old = field
        field = nil
        old?.delegate = nil
        old?.removeFromSuperview()
        needsDisplay = true
    }
}

struct CanvasHost: NSViewRepresentable {
    let canvas: CanvasView
    func makeNSView(context: Context) -> CanvasView { canvas }
    func updateNSView(_ view: CanvasView, context: Context) {}
}
