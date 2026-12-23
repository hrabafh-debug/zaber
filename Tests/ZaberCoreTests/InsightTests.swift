import CoreGraphics
import Foundation
import Testing
@testable import ZaberCore

private func line(_ text: String, y: CGFloat = 0, height: CGFloat = 20) -> Insight.Line {
    Insight.Line(text: text, rect: CGRect(x: 0, y: y, width: 200, height: height))
}

@Suite struct InsightTests {
    let size = CGSize(width: 1000, height: 1000)

    @Test func nameIsMostProminentLine() {
        let lines = [line("Soubor Úpravy Zobrazit"), line("12 500 Kč", y: 300, height: 90), line("• Přehled objednávek:", y: 100, height: 50), line("drobný text", y: 500)]
        #expect(Heuristics.name(for: lines, imageSize: size) == "Přehled objednávek")
        #expect(Heuristics.name(for: [line("12:45"), line("—")], imageSize: size) == nil)
    }

    @Test func longNameIsCutAtWord() throws {
        let name = try #require(Heuristics.name(for: [line(String(repeating: "slovo ", count: 30))], imageSize: size))
        #expect(name.count <= 61 && name.hasSuffix("slovo…"))
    }

    @Test func tags() {
        #expect(Heuristics.tags(for: [line("FAKTURA č. 1"), line("info@example.com")]) == ["Faktura", "E-mail"])
        #expect(Heuristics.tags(for: [line("Došlo k chybě, chybí soubor")]).isEmpty)
        #expect(Heuristics.tags(for: [line("func a() {"), line("let x = 1;"), line("return x;")]) == ["Kód"])
        #expect(Heuristics.tags(for: [line("https://example.com")]) == ["Web"])
    }

    @Test func hiddenTextIsNotVisible() {
        let insight = Insight(lines: [line("nahoře", y: 0), line("tajné", y: 100), line("dole", y: 900)])
        let blur = Annotation(kind: .blur, start: CGPoint(x: 150, y: 110), end: CGPoint(x: 90, y: 90), color: RGBA(0, 0, 0), width: 4)
        let document = EditDocument(crop: CGRect(x: 0, y: 0, width: 1000, height: 500), annotations: [blur])
        #expect(insight.visibleText(in: document) == "nahoře")
        #expect(insight.visibleText(in: EditDocument()) == "nahoře\ntajné\ndole")
    }

    @Test func partlyCroppedLineIsHidden() {
        let wide = Insight.Line(text: "Heslo k účtu abc123", rect: CGRect(x: 0, y: 0, width: 1000, height: 30))
        let edge = Insight.Line(text: "Přesně po okraj", rect: CGRect(x: -2, y: 50, width: 602, height: 30))
        let document = EditDocument(crop: CGRect(x: 0, y: 0, width: 600, height: 500))
        #expect(Insight(lines: [wide, edge]).visibleText(in: document) == "Přesně po okraj")
    }

    @Test func nameRevealsHiddenText() {
        let insight = Insight(lines: [line("Jan Vzorový – výpis", y: 0), line("Zůstatek na účtu", y: 300)])
        let blur = Annotation(kind: .blur, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 900, y: 60), color: RGBA(0, 0, 0), width: 4)
        let hidden = EditDocument(annotations: [blur])
        #expect(insight.isRevealed(by: "Jan Vzorový – vý…", in: hidden))
        #expect(!insight.isRevealed(by: "Zůstatek na účtu", in: hidden))
        #expect(!insight.isRevealed(by: "Jan Vzorový", in: EditDocument()))
    }

    @Test func webAddressIsNeverLoaded() {
        #expect(throws: LibraryError.notAFile) { try LibraryStore.loadImage(at: URL(string: "http://127.0.0.1:9/a.png")!) }
    }

    @Test(arguments: [CGColorSpace.extendedSRGB as String, CGColorSpace.extendedLinearSRGB as String])
    func extendedColorSpaceIsRendered(_ name: String) throws {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let ctx = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 16, bytesPerRow: 0,
                                         space: CGColorSpace(name: name as CFString)!, bitmapInfo: info))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let result = try #require(Renderer.render(image: ctx.makeImage()!, document: EditDocument()))
        #expect(result.width == 40 && Renderer.encode(result, as: .png) != nil)
    }

    @Test func searchCoversNameTagsAndText() {
        let a = ShotItem(number: 1, name: "Žluťoučký kůň", createdAt: .now, source: .area, pixelWidth: 1, pixelHeight: 1, scale: 1)
        let b = ShotItem(number: 2, name: "Snímek", createdAt: .now, source: .area, pixelWidth: 1, pixelHeight: 1, scale: 1)
        var index = SearchIndex()
        index.update(a, nil)
        index.update(b, Insight(lines: [line("Splatnost příští týden")], tags: ["Faktura"]))
        #expect(index.filter([a, b], query: "kun ZLUT") == [a])
        #expect(index.filter([a, b], query: "faktura pristi") == [b])
        #expect(index.filter([a, b], query: "kůň faktura").isEmpty)
        #expect(index.filter([a, b], query: " ") == [a, b])
    }

    @Test func automaticRenameNeverOverwritesUser() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "zaber-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let item = ShotItem(number: 1, name: "Výchozí", createdAt: .now, source: .area, pixelWidth: 4, pixelHeight: 4, scale: 1)
        try await store.add(makeImage(4, 4), item: item)
        _ = try await store.rename(item, to: "Můj název")
        #expect(try await store.rename(item.id, from: "Výchozí", to: "Automatický") == nil)
        #expect(try await store.list().items[0].name == "Můj název")
        let insight = Insight(lines: [line("a")], tags: ["B"])
        try await store.save(insight, for: item.id)
        #expect(try await store.list().insights[item.id] == insight)
    }
}
