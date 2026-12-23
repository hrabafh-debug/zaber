import AppKit
import SwiftUI
import ZaberCore

/// Plátno editoru. Obrázek kreslí stejný `Renderer` jako export, navíc jen značky výběru.
final class CanvasView: NSView, NSTextFieldDelegate {
    let model: EditorModel

    private enum Drag {
        case create(UUID)
        case move(UUID, last: CGPoint)
        case handle(UUID, isStart: Bool)
        case crop(from: CGPoint, to: CGPoint)
        /// Posouvání přiblíženého snímku; poslední místo myši v souřadnicích plátna.
        case pan(last: CGPoint)
    }

    private var drag: Drag?
    private var field: NSTextField?
    /// Šířka pole, kterou opravdu zabírá psaný text.
    private var writtenWidth: CGFloat = 0
    /// Text, který se právě píše; do dokumentu se zapíše až po potvrzení.
    private var editing: (item: Annotation, isNew: Bool)?
    static let margin: CGFloat = 36
    /// Dole je místo pro ovládání přiblížení.
    static let bottomMargin: CGFloat = 60
    static let maxZoom: CGFloat = 8
    /// Ručně zvolené přiblížení a poloha. Bez něj je vidět celý snímek.
    private var viewport: (zoom: CGFloat, origin: CGPoint)?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        // Přiblížený snímek nesmí přetéct přes panely po stranách.
        clipsToBounds = true
        model.onChange = { [weak self] in self?.needsDisplay = true; self?.window?.invalidateCursorRects(for: self!) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Plátno se snímkem \(model.item.name)")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Souřadnice

    /// Kolik bodů okna připadá na pixel výsledku.
    var zoom: CGFloat { max(fitZoom, viewport?.zoom ?? 0) }

    /// Přiblížení, při kterém je vidět celý snímek.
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

    /// Co se vejde, je uprostřed; co se nevejde, jde posouvat jen po okraje.
    private static func position(_ wanted: CGFloat?, content: CGFloat, view: CGFloat, before: CGFloat, after: CGFloat) -> CGFloat {
        let free = view - before - after - content
        guard free < 0, let wanted else { return (before + free / 2).rounded() }
        return min(before, max(before + free, wanted))
    }

    // MARK: Přiblížení a posun

    var isZoomed: Bool { viewport != nil }

    /// Změní přiblížení tak, aby místo pod kotvou zůstalo na místě. Bez kotvy platí střed plátna.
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
    /// Skutečná velikost: snímek je stejně velký, jako byl na obrazovce.
    func zoomToActualSize() { setZoom(1 / model.item.scale) }

    /// Přiblížení na šířku plátna, hlavně pro dlouhé stránky. Z celého snímku začne nahoře.
    func zoomToWidth(anchor: CGPoint? = nil) {
        let top = CGPoint(x: bounds.midX, y: origin.y)
        setZoom(min(1, (bounds.width - 2 * Self.margin) / model.layout.canvas.width), anchor: anchor ?? (isZoomed ? nil : top))
    }

    func pan(by delta: CGSize) {
        guard isZoomed else { return }
        let from = origin
        viewport?.origin = CGPoint(x: from.x + delta.width, y: from.y + delta.height)
        // Uložit až omezenou polohu, jinak by se za okrajem hromadil neviditelný posun.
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

    /// Dvojité klepnutí dvěma prsty přepíná celý snímek a přiblížení.
    override func smartMagnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        if isZoomed { return zoomToFit() }
        zoomToWidth(anchor: anchor)
        if !isZoomed { setZoom(zoom * 2, anchor: anchor) }
    }

    override func scrollWheel(with event: NSEvent) {
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        if event.modifierFlags.contains(.command) {
            // Dojezd po švihnutí by přibližoval dál i po zvednutí prstů.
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

    // MARK: Kreslení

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
        // U šipky stačí úchyty na koncích, rámeček by jen překážel.
        if item.kind != .arrow {
            // Bílá pod barvou, aby byl obrys vidět na světlém i tmavém snímku.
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
        // Velikost se mění uprostřed rozvržení SwiftUI, popisek se proto obnoví až po něm.
        Task { [weak self] in self?.reportZoom() }
    }

    // MARK: Myš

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
            // Klik mimo rozepsaný text ho jen potvrdí.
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
            // Pouhý klik nemá nechat neviditelný prvek.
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

    /// Se Shiftem čtverec, kruh nebo šipka po 45 stupních.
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

    // MARK: Klávesnice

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
            // Bez výběru šipky posouvají přiblížený snímek.
            guard isZoomed else { return false }
            pan(by: CGSize(width: -dx * 40, height: -dy * 40))
            return true
        }
        model.change(coalescing: "posun-\(id)") { document in
            guard let index = document.annotations.firstIndex(where: { $0.id == id }) else { return }
            document.annotations[index].move(by: CGSize(width: dx, height: dy))
        }
        return true
    }

    // MARK: Psaní textu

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
        field.setAccessibilityLabel("Text popisku")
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
        // NSTextField má vnitřní okraj 2 body.
        writtenWidth = max(40, size.width + editing.item.fontSize * zoom)
        // Pole sahá až k okraji plátna: když při psaní teprve roste, systém dál kreslí jen původní šířku a začátek textu zmizí.
        field.frame = CGRect(x: point.x - 2, y: point.y, width: max(writtenWidth, bounds.maxX - point.x), height: size.height)
    }

    /// Klik do prázdné části pole patří plátnu.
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
        // Nejdřív zrušit stav: odebrání pole samo vyvolá konec úprav.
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
