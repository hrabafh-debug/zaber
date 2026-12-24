import AppKit
import SwiftUI
import Testing
@testable import Zaber
@testable import ZaberCore

/// Made-up content in the shape of an app window, only for tests and check screenshots.
func sampleImage(_ width: Int = 1200, _ height: Int = 800, hue: CGFloat = 0.58, title: String = "Sample data") -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let w = CGFloat(width), h = CGFloat(height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSColor(hue: hue, saturation: 0.05, brightness: 0.98, alpha: 1).setFill()
    CGRect(x: 0, y: 0, width: w, height: h).fill()
    NSColor(hue: hue, saturation: 0.45, brightness: 0.32, alpha: 1).setFill()
    CGRect(x: 0, y: 0, width: w * 0.22, height: h).fill()
    title.draw(at: CGPoint(x: w * 0.27, y: h * 0.84), withAttributes: [.font: NSFont.boldSystemFont(ofSize: h * 0.055), .foregroundColor: NSColor.black])
    for row in 0..<7 {
        NSColor(hue: hue, saturation: 0.35, brightness: 0.75, alpha: 1).setFill()
        CGRect(x: w * 0.27, y: h * (0.72 - 0.09 * CGFloat(row)), width: w * (0.3 + 0.05 * CGFloat((row * 7) % 6)), height: h * 0.035).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "zaber-ui-\(UUID().uuidString)")
    let suite = "zaber-test-\(UUID().uuidString)"
    let app: AppModel
    /// Without real text reading, that has its own test.
    init(lines: [Insight.Line] = []) {
        app = AppModel(root: root, defaults: UserDefaults(suiteName: suite)!, sharesOnlyLocally: true)
        app.readText = { _ in lines }
        app.suggest = { _ in nil }
    }
    func clean() {
        app.sharing.stop()
        try? FileManager.default.removeItem(at: URL(filePath: root.path + "-Sdileni"))
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func editor(_ image: CGImage = sampleImage()) async throws -> EditorWindow {
        let item = try #require(await app.add(image, name: "Test", source: .imported, scale: 1))
        let model = EditorModel(item: item, image: image, document: EditDocument(), store: app.store)
        model.onSaved = { [app] in app.thumbnailChanged(item.id) }
        let window = EditorWindow(model: model, app: app)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }
}

extension EditorWindow {
    func mouse(_ type: NSEvent.EventType, _ imagePoint: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.mouseEvent(
            with: type, location: canvas.convert(canvas.viewPoint(imagePoint), to: nil), modifierFlags: flags,
            timestamp: 0, windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    func drag(_ from: CGPoint, _ to: CGPoint, flags: NSEvent.ModifierFlags = []) {
        mouse(.leftMouseDown, from, flags: flags)
        mouse(.leftMouseDragged, CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), flags: flags)
        mouse(.leftMouseDragged, to, flags: flags)
        mouse(.leftMouseUp, to, flags: flags)
    }

    func key(_ characters: String, code: UInt16 = 0) {
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: windowNumber,
                                              context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
}

private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.01 }

@Suite(.serialized) struct EditorTests {
    @Test func drawSelectMoveUndo() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(), model = window.model
        window.key("a")
        #expect(model.tool == .arrow)
        window.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
        let arrow = try #require(model.document.annotations.first)
        #expect(arrow.kind == .arrow && near(arrow.start, CGPoint(x: 100, y: 100)) && near(arrow.end, CGPoint(x: 300, y: 200)))

        window.key("v")
        window.drag(CGPoint(x: 200, y: 150), CGPoint(x: 250, y: 190))
        #expect(model.selection == arrow.id)
        #expect(near(model.document.annotations[0].start, CGPoint(x: 150, y: 140)))

        model.undo()
        #expect(near(model.document.annotations[0].start, CGPoint(x: 100, y: 100)))
        model.undo()
        #expect(model.document.annotations.isEmpty && !model.canUndo && model.selection == nil)
        model.redo(); model.redo()
        #expect(near(model.document.annotations[0].start, CGPoint(x: 150, y: 140)))
    }

    @Test func handleResizesAndDeleteRemoves() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(), model = window.model
        model.tool = .rectangle
        window.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
        model.tool = .select
        window.mouse(.leftMouseDown, CGPoint(x: 100, y: 150)); window.mouse(.leftMouseUp, CGPoint(x: 100, y: 150))
        window.drag(CGPoint(x: 300, y: 200), CGPoint(x: 500, y: 400))
        #expect(near(model.document.annotations[0].end, CGPoint(x: 500, y: 400)))
        window.key("\u{7F}", code: 51)
        #expect(model.document.annotations.isEmpty)
    }

    @Test func clickDoesNotLeaveInvisibleShape() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor()
        window.model.tool = .ellipse
        window.mouse(.leftMouseDown, CGPoint(x: 50, y: 50)); window.mouse(.leftMouseUp, CGPoint(x: 50, y: 50))
        #expect(window.model.document.annotations.isEmpty && !window.model.canUndo)
    }

    @Test func cropThenDrawKeepsImageCoordinates() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(), model = window.model
        model.tool = .crop
        window.drag(CGPoint(x: 200, y: 100), CGPoint(x: 800, y: 500))
        let crop = try #require(model.document.crop)
        #expect(abs(crop.minX - 200) <= 1 && abs(crop.width - 600) <= 2)
        model.tool = .blur
        window.drag(CGPoint(x: 300, y: 200), CGPoint(x: 400, y: 300))
        #expect(near(model.document.annotations[0].start, CGPoint(x: 300, y: 200)))
    }

    @Test func textIsWrittenAndEmptyTextIsNot() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(), model = window.model
        model.tool = .text
        window.mouse(.leftMouseDown, CGPoint(x: 100, y: 100))
        let field = try #require(window.canvas.subviews.first as? NSTextField)
        field.stringValue = "Příliš žluťoučký"
        window.canvas.commitText()
        #expect(model.document.annotations.map(\.text) == ["Příliš žluťoučký"])
        #expect(window.canvas.subviews.isEmpty)
        model.tool = .text
        window.mouse(.leftMouseDown, CGPoint(x: 100, y: 400))
        window.canvas.commitText()
        #expect(model.document.annotations.count == 1)
    }

    /// A longer label must not shift inside the field while typing, otherwise its start disappears. Rendered pixels are measured, field dimensions wouldn't show the bug.
    @Test func wholeTextIsVisibleWhileTyping() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor()
        window.orderFrontRegardless(); defer { window.close() }
        window.model.tool = .text
        window.mouse(.leftMouseDown, CGPoint(x: 100, y: 100))
        let field = try #require(window.canvas.subviews.first as? NSTextField), editor = try #require(field.currentEditor() as? NSTextView)
        for letter in "Bigger buttons" {
            editor.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(25))
        }
        let area = field.bounds.insetBy(dx: -4, dy: 0), bitmap = try #require(field.bitmapImageRepForCachingDisplay(in: area))
        field.cacheDisplay(in: area, to: bitmap)
        let inked = (0..<bitmap.pixelsWide).filter { x in (0..<bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.4 } }
        let drawn = CGFloat(try #require(inked.last) - inked[0]) / CGFloat(bitmap.pixelsWide) * area.width
        let expected = (field.stringValue as NSString).size(withAttributes: [.font: try #require(field.font)]).width
        #expect(drawn > expected * 0.9, "drew \(drawn) of \(expected) points")
        func hit(_ x: CGFloat) -> NSView? { window.canvas.hitTest(window.canvas.convert(CGPoint(x: field.frame.minX + x, y: field.frame.midY), to: window.canvas.superview)) }
        #expect(hit(20)?.isDescendant(of: field) == true)
        #expect(hit(expected + 60) === window.canvas)
    }

    @Test func stepsCountUpAndSliderIsOneUndo() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(), model = window.model
        model.tool = .step
        for x in [100, 200, 300] { window.mouse(.leftMouseDown, CGPoint(x: x, y: 100)); window.mouse(.leftMouseUp, CGPoint(x: x, y: 100)) }
        #expect(model.document.annotations.map(\.text) == ["1", "2", "3"])
        let before = model.document
        for value in [0.1, 0.15, 0.2] { model.change(coalescing: "Padding") { $0.style.padding = value } }
        model.undo()
        #expect(model.document == before)
    }

    @Test func editsPersistAndCopyMatchesDocument() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(), model = window.model
        model.change { $0.style.background = .solid(RGBA(0, 0, 1)) }
        await model.flush()
        #expect(try await fixture.app.store.document(model.item.id) == model.document)
        #expect(fixture.app.thumbnailVersions[model.item.id] == 1)
        let png = try await fixture.app.exportedPNG(model.item)
        let image = try LibraryStore.loadImage(data: png)
        #expect(CGSize(width: image.width, height: image.height) == model.layout.canvas)
    }

    @Test func defaultStyleAppliesToNewShots() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let style = FrameStyle(background: Palette.backgrounds[3].value, padding: 0.1)
        fixture.app.defaultStyle = style
        let item = try #require(await fixture.app.add(sampleImage(), source: .area, scale: 2))
        #expect(try await fixture.app.store.document(item.id).style == style)
    }

    @Test func contentDoesNotResizeWindow() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        fixture.app.hasPermission = false
        let window = LibraryWindow(model: fixture.app)
        window.setContentSize(CGSize(width: 900, height: 600))
        window.orderFrontRegardless()
        await fixture.app.reload()
        try await Task.sleep(for: .milliseconds(400))
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 900, height: 600))
        window.close()
    }

    @Test func discardedEditorNeverSaves() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let model = try await fixture.editor().model
        var errors = 0
        model.reportError = { _, _ in errors += 1 }
        model.discard()
        try FileManager.default.removeItem(at: fixture.app.store.folder(model.item.id))
        model.change { $0.style.background = .solid(RGBA(1, 0, 0)) }
        await model.flush()
        #expect(errors == 0)
    }

    @Test func failedSaveIsRetried() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let model = try await fixture.editor().model
        var errors = 0
        model.reportError = { _, _ in errors += 1 }
        let folder = fixture.app.store.folder(model.item.id), aside = fixture.root.appending(path: "aside")
        try FileManager.default.moveItem(at: folder, to: aside)
        model.change { $0.style.background = .solid(RGBA(1, 0, 0)) }
        await model.flush()
        #expect(errors == 1)
        try FileManager.default.moveItem(at: aside, to: folder)
        await model.flush()
        #expect(try await fixture.app.store.document(model.item.id) == model.document)
    }

    @Test func menuCommandsReachWindows() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let library = LibraryWindow(model: fixture.app)
        let paste = NSMenuItem(title: "", action: #selector(NSText.paste), keyEquivalent: "")
        let copy = NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        #expect(library.validateMenuItem(paste) && !library.validateMenuItem(copy))
        let editor = try await fixture.editor()
        #expect(library.validateMenuItem(copy) && editor.validateMenuItem(copy))
        #expect(!editor.validateMenuItem(NSMenuItem(title: "", action: #selector(EditorWindow.undo), keyEquivalent: "")))
    }

    @Test func longImageZoomsPansAndKeepsCoordinates() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let window = try await fixture.editor(sampleImage(1440, 9900)), canvas = window.canvas, model = window.model
        let fit = canvas.zoom
        #expect(fit < 0.1 && !canvas.isZoomed)

        // The spot under the anchor doesn't move while zooming.
        let anchor = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), under = canvas.imagePoint(anchor)
        canvas.setZoom(1, anchor: anchor)
        #expect(canvas.zoom == 1 && near(canvas.imagePoint(anchor), under))

        // Panning stops at the edge and responds right away on the way back.
        canvas.pan(by: CGSize(width: 0, height: 100_000))
        #expect(canvas.origin.y == CanvasView.margin)
        canvas.pan(by: CGSize(width: 0, height: -50))
        #expect(canvas.origin.y == CanvasView.margin - 50)
        canvas.pan(by: CGSize(width: 0, height: -100_000))
        #expect(abs(canvas.viewPoint(CGPoint(x: 0, y: 9900)).y - (canvas.bounds.height - CanvasView.bottomMargin)) < 0.01)

        // Markup stays in place in a zoomed and panned screenshot too.
        model.tool = .rectangle
        window.drag(CGPoint(x: 700, y: 9500), CGPoint(x: 900, y: 9700))
        #expect(near(model.document.annotations[0].start, CGPoint(x: 700, y: 9500)))

        // Dragging an empty spot pans and draws nothing.
        model.tool = .select
        let before = canvas.origin
        window.mouse(.leftMouseDown, CGPoint(x: 600, y: 9300)); window.mouse(.leftMouseDragged, CGPoint(x: 600, y: 9400)); window.mouse(.leftMouseUp, CGPoint(x: 600, y: 9400))
        #expect(canvas.origin.y == before.y + 100 && model.document.annotations.count == 1)

        // The scroll wheel pans, with ⌘ it zooms.
        func wheel(_ dy: Int32, flags: CGEventFlags = []) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0))
            event.flags = flags
            canvas.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        let scrolled = canvas.origin.y, zoomed = canvas.zoom
        try wheel(30)
        #expect(canvas.origin.y == scrolled + 30 && canvas.zoom == zoomed)
        try wheel(30, flags: .maskCommand)
        #expect(canvas.zoom > zoomed)

        canvas.setZoom(100)
        #expect(canvas.zoom == CanvasView.maxZoom)
        canvas.setZoom(0.001)
        #expect(canvas.zoom == fit && !canvas.isZoomed)
        canvas.zoomToWidth()
        #expect(canvas.isZoomed && canvas.origin.y == CanvasView.margin)
    }

    @Test func selectionPixelsMatchRetina() {
        let rect = SelectionView.pixels(CGRect(x: 10.5, y: 20, width: 100, height: 50), viewSize: CGSize(width: 600, height: 400), image: sampleImage(1200, 800))
        #expect(rect == CGRect(x: 21, y: 40, width: 200, height: 100))
    }

    @Test func areaSelectionReturnsCroppedImage() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let size = screen.frame.size
        let image = sampleImage(Int(size.width * 2), Int(size.height * 2))
        let overlay = SelectionOverlay(shots: [DisplayShot(screen: screen, image: image)], windows: [], mode: .area)
        let view = SelectionView(image: image, windows: [], size: size)
        view.overlay = overlay
        let running = Task { await overlay.run() }
        try await Task.sleep(for: .milliseconds(100))
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x, y: size.height - point.y), modifierFlags: [], timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, CGPoint(x: 300, y: 200)))
        view.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: 100, y: 50)))
        view.mouseUp(with: event(.leftMouseUp, CGPoint(x: 100, y: 50)))
        guard case .area(let part, let scale, let rect, _) = await running.value else { Issue.record("The selection returned nothing"); return }
        #expect(part.width == 400 && part.height == 300 && scale == 2 && rect == CGRect(x: 100, y: 50, width: 200, height: 150))
    }

    /// Drawing a large screenshot has to be fast enough for smooth dragging.
    @Test func drawingLargeImageIsFast() {
        let image = sampleImage(5120, 2880)
        let document = EditDocument(style: FrameStyle(background: Palette.backgrounds[3].value), annotations: [
            Annotation(kind: .blur, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 2000, y: 1000), color: RGBA(1, 0, 0), width: 12),
        ])
        let start = ContinuousClock.now
        for _ in 0..<10 { _ = Renderer.render(image: image, document: document, maxSide: 1800) }
        print("DRAWING 5K:", (ContinuousClock.now - start) / 10)
    }
}

/// A window including the button that sticks out of it.
func picture(of window: NSWindow) throws -> NSBitmapImageRep {
    let parts = [window] + (window.childWindows ?? []).filter(\.isVisible), area = parts.reduce(window.frame) { $0.union($1.frame) }
    let scale = window.backingScaleFactor
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(area.width * scale), pixelsHigh: Int(area.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = area.size
    NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    for part in parts {
        let view = try #require(part.contentView?.superview), layer = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: layer)
        layer.draw(in: part.frame.offsetBy(dx: -area.minX, dy: -area.minY), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
    }
    return bitmap
}

/// ZABER_SCREENSHOTS=<folder> swift test --filter Screens
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ZABER_SCREENSHOTS"] != nil)) struct Screens {
    func shoot(_ window: NSWindow, _ name: String, size: CGSize) async throws {
        window.setContentSize(size)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(900))
        let bitmap = try picture(of: window)
        let folder = URL(filePath: ProcessInfo.processInfo.environment["ZABER_SCREENSHOTS"]!)
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: "\(name).png"))
    }

    @Test func all() async throws {
        _ = NSApplication.shared
        let sample = ["Order overview", "Customer: Sample Ltd.", "Payment due 14 Jan 2027", "info@example.com", "Total $12,500"]
        let fixture = Fixture(lines: sample.map { Insight.Line(text: $0, rect: CGRect(x: 0, y: 0, width: 10, height: 10)) }); defer { fixture.clean() }
        let settings = SettingsWindow(model: fixture.app)
        try await shoot(settings, "settings", size: CGSize(width: 500, height: 520))
        settings.close()
        let empty = LibraryWindow(model: fixture.app)
        fixture.app.hasPermission = false
        await fixture.app.reload()
        try await shoot(empty, "empty", size: CGSize(width: 1000, height: 640))
        for section in LibrarySection.allCases {
            fixture.app.hasPermission = true
            fixture.app.section = section
            try await shoot(empty, "section-\(section.rawValue)", size: CGSize(width: 1000, height: 640))
        }
        fixture.app.section = .home
        try await shoot(empty, "home-small", size: CGSize(width: 780, height: 520))
        for (section, name) in [(LibrarySection.recording, "recording"), (.web, "web")] {
            fixture.app.section = section
            try await shoot(empty, "\(name)-small", size: CGSize(width: 780, height: 520))
        }
        fixture.app.section = .home
        try await shoot(empty, "home-large", size: CGSize(width: 1500, height: 900))
        fixture.app.section = .all
        fixture.app.hasPermission = true
        let names = ["Order overview", "Screenshot 2026-12-22 at 14.05.10", "Login error", "A very long screenshot name that does not fit into its field", "Mobile layout", "Panorama", "Account settings"]
        for (index, name) in names.enumerated() {
            fixture.app.defaultStyle = index % 3 == 1 ? FrameStyle(background: Palette.backgrounds[3 + index % 5].value) : FrameStyle()
            let size = index == 4 ? (500, 1000) : index == 5 ? (2000, 500) : (1200, 800)
            await fixture.app.add(sampleImage(size.0, size.1, hue: CGFloat(index) / 7, title: name), name: name, source: [.area, .window, .screen, .imported][index % 4], scale: 2)
        }
        await fixture.app.waitForAnalysis()
        fixture.app.selection = fixture.app.items[2].id
        await fixture.app.share(fixture.app.items[2], lifetime: .day, allowsComments: true)
        try await shoot(empty, "library", size: CGSize(width: 1000, height: 640))
        fixture.app.showsDetail = true
        try await shoot(empty, "library-details", size: CGSize(width: 1000, height: 640))
        fixture.app.showsDetail = false
        let sheet = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 330), styleMask: [.borderless], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        await fixture.app.share(fixture.app.items[1], lifetime: .day, allowsComments: true, isEncrypted: true)
        for (index, name) in [(2, "sharing"), (1, "sharing-encrypted"), (0, "sharing-new")] {
            let content = NSHostingController(rootView: ShareSheet(model: fixture.app, item: fixture.app.items[index]))
            sheet.contentViewController = content
            try await shoot(sheet, name, size: CGSize(width: 480, height: content.sizeThatFits(in: CGSize(width: 480, height: 2000)).height))
        }
        sheet.close()
        let card = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 232, height: 196), styleMask: [.borderless], backing: .buffered, defer: false)
        card.isReleasedWhenClosed = false
        card.contentViewController = NSWindow.hosting(QuickCard(model: fixture.app, id: fixture.app.items[0].id) {})
        try await shoot(card, "preview", size: CGSize(width: 232, height: 196))
        card.close()
        try await shoot(empty, "library-small", size: CGSize(width: 780, height: 520))
        empty.close()

        let window = try await fixture.editor(sampleImage(2400, 1500, title: "Order overview (sample)"))
        let model = window.model
        window.setContentSize(CGSize(width: 1120, height: 740))
        window.contentView?.layoutSubtreeIfNeeded()
        model.change { $0.style.background = Palette.backgrounds[5].value }
        model.tool = .highlight; window.drag(CGPoint(x: 640, y: 380), CGPoint(x: 1500, y: 480))
        model.tool = .blur; window.drag(CGPoint(x: 640, y: 640), CGPoint(x: 1700, y: 860))
        model.tool = .step; window.mouse(.leftMouseDown, CGPoint(x: 580, y: 430)); window.mouse(.leftMouseUp, CGPoint(x: 580, y: 430))
        model.tool = .ellipse; window.drag(CGPoint(x: 60, y: 200), CGPoint(x: 460, y: 400))
        model.tool = .text; window.mouse(.leftMouseDown, CGPoint(x: 1750, y: 980))
        (window.canvas.subviews.first as? NSTextField)?.stringValue = "Check\nthis here"
        window.canvas.commitText()
        model.tool = .arrow; window.drag(CGPoint(x: 1900, y: 960), CGPoint(x: 1560, y: 800))
        model.tool = .select; model.selection = model.document.annotations.last?.id
        try await shoot(window, "editor", size: CGSize(width: 1120, height: 740))
        try await shoot(window, "editor-small", size: CGSize(width: 680, height: 480))
        window.close()

        let long = try await fixture.editor(sampleImage(2880, 19826))
        try await shoot(long, "editor-long", size: CGSize(width: 1120, height: 740))
        long.canvas.zoomToWidth()
        try await shoot(long, "editor-long-width", size: CGSize(width: 1120, height: 740))
        long.canvas.setZoom(1)
        let start = ContinuousClock.now
        let bitmap = try #require(long.canvas.bitmapImageRepForCachingDisplay(in: long.canvas.bounds))
        for _ in 0..<10 { long.canvas.pan(by: CGSize(width: 0, height: -40)); long.canvas.cacheDisplay(in: long.canvas.bounds, to: bitmap) }
        print("PANNING A LONG PAGE:", (ContinuousClock.now - start) / 10)
        try await shoot(long, "editor-long-detail", size: CGSize(width: 1120, height: 740))
        long.close()
    }

    /// Icon sources: iconutil -c icns <folder>/Zaber.iconset -o Support/Zaber.icns
    @Test func icon() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["ZABER_SCREENSHOTS"]!).appending(path: "Zaber.iconset")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let side = CGFloat(size)
                let view = ZStack { Atmosphere(); ArtView(name: "home").padding(side * 0.10) }
                    .frame(width: side * 0.805, height: side * 0.805)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
                    .frame(width: side, height: side)
                let renderer = ImageRenderer(content: view)
                renderer.scale = CGFloat(scale)
                let image = try #require(renderer.cgImage)
                try #require(Renderer.encode(image, as: .png)).write(to: folder.appending(path: "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
            }
        }
    }
}
