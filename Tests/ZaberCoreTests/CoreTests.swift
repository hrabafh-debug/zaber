import CoreGraphics
import Foundation
import Testing
@testable import ZaberCore

/// Vertical black and white stripes; the top left quarter is red to check orientation.
func makeImage(_ width: Int, _ height: Int, stripes: Bool = false) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if stripes {
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        for x in stride(from: 0, to: width, by: 4) { ctx.fill(CGRect(x: x, y: 0, width: 2, height: height)) }
    } else {
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
    }
    return ctx.makeImage()!
}

/// Color of a pixel, origin at the top left.
func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    var data = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(
        data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return data.map(Int.init)
}

let red = RGBA(1, 0, 0)

@Suite struct LayoutTests {
    @Test func noBackgroundKeepsSize() {
        let layout = Layout(imageSize: CGSize(width: 300, height: 200), document: EditDocument())
        #expect(layout.canvas == CGSize(width: 300, height: 200))
    }

    @Test(arguments: AspectRatio.allCases) func aspect(_ aspect: AspectRatio) {
        let style = FrameStyle(background: .solid(red), padding: 0.1, aspect: aspect)
        let layout = Layout(imageSize: CGSize(width: 1000, height: 500), document: EditDocument(style: style))
        #expect(CGRect(origin: .zero, size: layout.canvas).contains(layout.imageFrame))
        #expect(layout.imageFrame.minX >= 100 && layout.imageFrame.minY >= 100)
        if let ratio = aspect.value { #expect(abs(layout.canvas.width / layout.canvas.height - ratio) < 0.01) }
    }

    @Test func coordinatesRoundTripWithCrop() {
        let document = EditDocument(style: FrameStyle(background: .solid(red)), crop: CGRect(x: 50, y: 40, width: 100, height: 80))
        let layout = Layout(imageSize: CGSize(width: 300, height: 200), document: document)
        let point = CGPoint(x: 70, y: 60)
        #expect(layout.toImage(layout.toCanvas(point)) == point)
        #expect(layout.toCanvas(CGPoint(x: 50, y: 40)) == layout.imageFrame.origin)
    }

    @Test func invalidCropMeansWholeImage() {
        let size = CGSize(width: 100, height: 100)
        #expect(Layout.clampedCrop(CGRect(x: 500, y: 0, width: 10, height: 10), imageSize: size).size == size)
        #expect(Layout.clampedCrop(CGRect(x: 90, y: 90, width: 50, height: 50), imageSize: size) == CGRect(x: 90, y: 90, width: 10, height: 10))
    }
}

@Suite struct RendererTests {
    @Test func plainRenderKeepsOrientation() throws {
        let result = try #require(Renderer.render(image: makeImage(40, 20), document: EditDocument()))
        #expect(pixel(result, 2, 2) == [255, 0, 0, 255])
        #expect(pixel(result, 2, 17) == [255, 255, 255, 255])
        #expect(pixel(result, 37, 2) == [255, 255, 255, 255])
    }

    @Test func cropSelectsTopLeftOrigin() throws {
        let document = EditDocument(crop: CGRect(x: 0, y: 0, width: 20, height: 10))
        let result = try #require(Renderer.render(image: makeImage(40, 20), document: document))
        #expect(result.width == 20 && result.height == 10)
        #expect(pixel(result, 10, 5) == [255, 0, 0, 255])
    }

    @Test func blurDestroysOriginalPattern() throws {
        let item = Annotation(kind: .blur, start: .zero, end: CGPoint(x: 80, y: 40), color: red, width: 6)
        let result = try #require(Renderer.render(image: makeImage(160, 40, stripes: true), document: EditDocument(annotations: [item])))
        // Inside one cell (24 px) there must be a single color, next to it the stripes remain.
        #expect(Set((2..<20).map { pixel(result, $0, 10) }).count == 1)
        #expect(Set((100..<118).map { pixel(result, $0, 10) }).count > 1)
    }

    @Test func blurIgnoresMovedBounds() throws {
        let item = Annotation(kind: .blur, start: CGPoint(x: -50, y: -50), end: CGPoint(x: 500, y: 500), color: red, width: 6)
        let result = try #require(Renderer.render(image: makeImage(80, 40, stripes: true), document: EditDocument(annotations: [item])))
        #expect(Set((0..<20).map { pixel(result, $0, 0) }).count == 1)
    }

    @Test func backgroundFillsCorners() throws {
        let document = EditDocument(style: FrameStyle(background: .solid(RGBA(0, 0, 1)), shadow: 0))
        let result = try #require(Renderer.render(image: makeImage(200, 100), document: document))
        #expect(pixel(result, 0, 0) == [0, 0, 255, 255])
        #expect(pixel(result, result.width / 2 + 20, result.height / 2) == [255, 255, 255, 255])
    }

    @Test func shadowFallsBelow() throws {
        let style = FrameStyle(background: .solid(RGBA(1, 1, 1)), padding: 0.1, cornerRadius: 0, shadow: 1)
        let result = try #require(Renderer.render(image: makeImage(400, 200), document: EditDocument(style: style)))
        #expect(pixel(result, 240, 244)[0] < pixel(result, 240, 35)[0])
    }

    @Test func jpegHasNoBlackTransparency() throws {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let data = try #require(Renderer.encode(ctx.makeImage()!, as: .jpeg))
        #expect(pixel(try LibraryStore.loadImage(data: data), 4, 4)[0] > 250)
    }
}

@Suite struct HitTests {
    @Test func shapes() {
        func item(_ kind: Annotation.Kind) -> Annotation {
            Annotation(kind: kind, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 20, y: 20), color: red, width: 4)
        }
        let centre = CGPoint(x: 60, y: 60)
        #expect(!item(.rectangle).contains(centre, tolerance: 3))
        #expect(item(.rectangle).contains(CGPoint(x: 20, y: 60), tolerance: 3))
        #expect(!item(.ellipse).contains(centre, tolerance: 3))
        #expect(item(.ellipse).contains(CGPoint(x: 20, y: 60), tolerance: 3))
        #expect(item(.arrow).contains(centre, tolerance: 3))
        #expect(!item(.arrow).contains(CGPoint(x: 95, y: 25), tolerance: 3))
        #expect(item(.blur).contains(centre, tolerance: 0))
    }
}

@Suite struct LibraryTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "zaber-\(UUID().uuidString)")

    func item(_ name: String, _ time: TimeInterval = 0) -> ShotItem {
        ShotItem(number: 1, name: name, createdAt: Date(timeIntervalSince1970: time), source: .imported, pixelWidth: 40, pixelHeight: 20, scale: 2)
    }

    @Test func roundTripKeepsOriginal() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let older = item("Older", 1), newer = item("Newer", 2)
        try await store.add(makeImage(40, 20), item: older)
        try await store.add(makeImage(40, 20), item: newer)
        #expect(try await store.list().items == [newer, older])

        let before = try Data(contentsOf: store.originalURL(older.id))
        let document = EditDocument(style: FrameStyle(background: .gradient([red, RGBA(0, 0, 1)])), crop: CGRect(x: 1, y: 2, width: 3, height: 4))
        try await store.save(document, image: store.image(older.id), for: older.id)
        #expect(try await store.document(older.id) == document)
        #expect(try Data(contentsOf: store.originalURL(older.id)) == before)
        _ = try await store.rename(older, to: "Faktura")
        #expect(try await store.list().items.last?.name == "Faktura")
    }

    @Test func damagedItemIsReportedNotFatal() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let good = item("Good")
        try await store.add(makeImage(4, 4), item: good)
        let bad = store.folder(UUID())
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: bad.appending(path: "item.json"))
        let listing = try await store.list()
        #expect(listing.items == [good])
        #expect(listing.damaged == [bad.lastPathComponent])
    }

    @Test func damagedEditsThrow() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let good = item("A")
        try await store.add(makeImage(4, 4), item: good)
        try Data("nothing".utf8).write(to: store.folder(good.id).appending(path: "edit.json"))
        await #expect(throws: (any Error).self) { try await store.document(good.id) }
    }

    @Test func plural() {
        #expect([0, 1, 2].map { Wording.snapshots($0, czech: false) } == ["0\u{A0}screenshots", "1\u{A0}screenshot", "2\u{A0}screenshots"])
        #expect([0, 1, 2, 5, 22].map { Wording.snapshots($0, czech: true) } == ["0\u{A0}snímků", "1\u{A0}snímek", "2\u{A0}snímky", "5\u{A0}snímků", "22\u{A0}snímků"])
    }
}
