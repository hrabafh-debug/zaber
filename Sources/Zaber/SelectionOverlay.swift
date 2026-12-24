import AppKit
import ZaberCore

enum SelectionMode { case area, window }

enum SelectionResult {
    /// The crop, its scale and its position in points from the top left corner of the given screen.
    case area(CGImage, scale: Double, rect: CGRect, screen: CGDirectDisplayID)
    case window(WindowInfo)
    case cancelled
}

/// A frozen picture across all monitors on which an area or window is selected.
final class SelectionOverlay {
    private var panels: [NSPanel] = []
    private var views: [SelectionView] = []
    private var continuation: CheckedContinuation<SelectionResult, Never>?
    private(set) var mode: SelectionMode
    private let hasWindows: Bool

    init(shots: [DisplayShot], windows: [WindowInfo], mode: SelectionMode) {
        self.mode = mode; hasWindows = !windows.isEmpty
        for shot in shots {
            let panel = OverlayPanel(
                contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isReleasedWhenClosed = false
            panel.hasShadow = false
            panel.animationBehavior = .none
            let origin = shot.screen.topLeftFrame.origin
            let local = windows.map {
                WindowInfo(id: $0.id, title: $0.title, frame: $0.frame.offsetBy(dx: -origin.x, dy: -origin.y))
            }
            let view = SelectionView(image: shot.image, windows: local, size: shot.screen.frame.size, screen: shot.screen.displayID)
            view.overlay = self
            panel.contentView = view
            panels.append(panel)
            views.append(view)
        }
    }

    func run() async -> SelectionResult {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            panels.forEach { $0.orderFrontRegardless() }
            let active = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
            active?.makeKey()
            active?.makeFirstResponder(active?.contentView)
            views.forEach { $0.refresh() }
            NSCursor.crosshair.set()
        }
    }

    func toggleMode() {
        // A long page is selected only by area.
        guard mode == .window || hasWindows else { return }
        mode = mode == .area ? .window : .area
        views.forEach { $0.refresh() }
    }

    func finish(_ result: SelectionResult) {
        guard let continuation else { return }
        self.continuation = nil
        panels.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
        continuation.resume(returning: result)
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SelectionView: NSView {
    weak var overlay: SelectionOverlay?
    private let image: CGImage
    private let windows: [WindowInfo]
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let badge = CALayer()
    private let badgeText = CATextLayer()
    private var anchor: CGPoint?
    private var selection: CGRect?

    private let screen: CGDirectDisplayID

    init(image: CGImage, windows: [WindowInfo], size: CGSize, screen: CGDirectDisplayID = 0) {
        self.screen = screen
        self.image = image
        self.windows = windows
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        let picture = CALayer()
        picture.contents = image
        picture.frame = bounds
        dim.fillColor = CGColor(gray: 0, alpha: 0.42)
        dim.fillRule = .evenOdd
        border.fillColor = nil
        border.strokeColor = CGColor(gray: 1, alpha: 1)
        border.lineWidth = 1.5
        badge.backgroundColor = CGColor(gray: 0.08, alpha: 0.92)
        badge.cornerRadius = 5
        badgeText.fontSize = 12
        badgeText.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        badgeText.alignmentMode = .center
        badgeText.truncationMode = .end
        badgeText.contentsScale = CGFloat(image.width) / size.width
        badge.addSublayer(badgeText)
        for item in [picture, dim, border, badge] {
            item.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(item)
        }
        badgeText.actions = badge.actions?.merging(["string": NSNull()]) { a, _ in a }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self
        ))
        setAccessibilityLabel(L("Screen area selection. Space switches between area and window, Escape cancels."))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func location(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    private var windowUnderMouse: WindowInfo? {
        guard let window, window.frame.contains(NSEvent.mouseLocation) else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return windows.first { $0.frame.contains(point) }
    }

    func refresh() {
        let visible: CGRect?, label: String?
        if overlay?.mode == .window {
            let target = windowUnderMouse
            visible = target?.frame.intersection(bounds)
            label = target?.title
        } else {
            visible = selection
            label = selection.map {
                let pixels = Self.pixels($0, viewSize: bounds.size, image: image)
                return "\(Int(pixels.width)) × \(Int(pixels.height)) px"
            }
        }
        let path = CGMutablePath()
        path.addRect(bounds)
        if let visible { path.addRect(visible) }
        dim.path = path
        border.path = visible.map { CGPath(rect: $0, transform: nil) }
        badge.isHidden = visible == nil
        guard let visible, let label else { return }
        badgeText.string = label
        let width = min(320, badgeText.preferredFrameSize().width + 18)
        let y = visible.maxY + 32 < bounds.height ? visible.maxY + 8 : max(8, visible.maxY - 32)
        badge.frame = CGRect(x: min(max(8, visible.midX - width / 2), bounds.width - width - 8), y: y, width: width, height: 24)
        badgeText.frame = CGRect(x: 6, y: 4, width: width - 12, height: 17)
    }

    /// Converts a selection in points to whole pixels of the frozen picture.
    static func pixels(_ rect: CGRect, viewSize: CGSize, image: CGImage) -> CGRect {
        let sx = CGFloat(image.width) / viewSize.width, sy = CGFloat(image.height) / viewSize.height
        let minX = (rect.minX * sx).rounded(), minY = (rect.minY * sy).rounded()
        return CGRect(x: minX, y: minY, width: (rect.maxX * sx).rounded() - minX, height: (rect.maxY * sy).rounded() - minY)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    override func mouseEntered(with event: NSEvent) { NSCursor.crosshair.set(); refresh() }
    override func mouseExited(with event: NSEvent) { refresh() }
    override func mouseMoved(with event: NSEvent) { if overlay?.mode == .window { refresh() } }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        guard overlay?.mode == .area else { return }
        anchor = location(event)
        selection = nil
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let point = location(event)
        selection = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(anchor.x - point.x), height: abs(anchor.y - point.y))
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        if overlay?.mode == .window {
            if let target = windowUnderMouse { overlay?.finish(.window(target)) }
            return
        }
        defer { anchor = nil }
        // A click without dragging isn't a selection, keep waiting.
        guard let selection, selection.width >= 3, selection.height >= 3,
              let part = image.cropping(to: Self.pixels(selection, viewSize: bounds.size, image: image)) else {
            self.selection = nil
            refresh()
            return
        }
        overlay?.finish(.area(part, scale: Double(image.width) / bounds.width, rect: selection, screen: screen))
    }

    override func rightMouseDown(with event: NSEvent) { overlay?.finish(.cancelled) }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: overlay?.finish(.cancelled)
        case 49 where !event.isARepeat:
            anchor = nil
            selection = nil
            overlay?.toggleMode()
        default: break
        }
    }
}
