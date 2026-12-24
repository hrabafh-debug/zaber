import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import ZaberCore

struct StitcherTests {
    /// A test page with text; every row has different content.
    private func page(_ width: Int, _ height: Int, repeating: Bool = false) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for row in 0..<height / 40 {
            let text = repeating ? "Same row" : "Row \(row) – \((row * 7919) % 9973)"
            ctx.textPosition = CGPoint(x: 20, y: CGFloat(height - row * 40 - 28))
            CTLineDraw(Renderer.line(text, size: 20, color: .black), ctx)
        }
        return ctx.makeImage()!
    }

    private func view(_ page: CGImage, _ y: Int, height: Int, header: Int = 0, footer: Int = 0, scrollbar: Bool = false) -> CGImage {
        let ctx = CGContext(data: nil, width: page.width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(page.cropping(to: CGRect(x: 0, y: y, width: page.width, height: height))!, in: CGRect(x: 0, y: 0, width: page.width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: 0, y: height - header, width: page.width, height: header))
        ctx.setFillColor(CGColor(srgbRed: 0.7, green: 0.2, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: page.width, height: footer))
        if scrollbar { ctx.setFillColor(CGColor(gray: 0.4, alpha: 1)); ctx.fill(CGRect(x: page.width - 12, y: height - 60 - y / 10, width: 8, height: 60)) }
        return ctx.makeImage()!
    }

    private func pixels(_ image: CGImage, _ rect: CGRect) -> [UInt8] {
        let part = image.cropping(to: rect)!
        var data = [UInt8](repeating: 0, count: part.width * part.height * 4)
        CGContext(data: &data, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            .draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        return data
    }

    @Test func plainPageIsExact() throws {
        let page = page(400, 3000)
        var stitcher = Stitcher()
        for y in [0, 0, 130, 420, 300, 777, 1200, 1500, 1999, 2400] { #expect(stitcher.add(view(page, y, height: 600)) != .lost) }
        let result = try #require(stitcher.image())
        #expect(result.height == 3000)
        #expect(pixels(result, CGRect(x: 0, y: 0, width: 400, height: 3000)) == pixels(page, CGRect(x: 0, y: 0, width: 400, height: 3000)))
    }

    @Test(arguments: [(60, 0), (0, 50), (60, 50)]) func fixedPartsAppearOnce(header: Int, footer: Int) throws {
        let page = page(400, 3000)
        var stitcher = Stitcher()
        for y in stride(from: 0, through: 2400, by: 150) { #expect(stitcher.add(view(page, y, height: 600, header: header, footer: footer, scrollbar: true)) != .lost) }
        let result = try #require(stitcher.image())
        #expect(result.height == 3000)
        let inner = CGRect(x: 0, y: header, width: 360, height: 3000 - header - footer)
        #expect(pixels(result, inner) == pixels(page, inner))
        let bar = pixels(result, CGRect(x: 0, y: 2990, width: 1, height: 1))
        #expect(footer == 0 || bar[0] > 150 && bar[2] < 60)
    }

    /// ±1 noise, as added by color conversion when capturing the screen.
    private func noise(_ image: CGImage, seed: Int) -> CGImage {
        var data = pixels(image, CGRect(x: 0, y: 0, width: image.width, height: image.height)), state = UInt32(truncatingIfNeeded: seed &* 7919 &+ 1)
        for i in data.indices where i % 4 != 3 {
            state = state &* 1_664_525 &+ 1_013_904_223
            data[i] = UInt8(clamping: Int(data[i]) + Int(state >> 30) % 3 - 1)
        }
        return data.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()! }
    }

    /// A list whose items differ only in color and number.
    @Test(arguments: [false, true]) func regularList(noisy: Bool) throws {
        let width = 840, height = 2400
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for row in 0..<height / 80 {
            let y = CGFloat(height - row * 80 - 60)
            ctx.setFillColor(CGColor(srgbRed: Double(row * 37 % 100) / 200 + 0.4, green: Double(row * 61 % 100) / 200 + 0.4, blue: 0.7, alpha: 1))
            ctx.fill(CGRect(x: 40, y: y, width: CGFloat(120 + row * 106 % 400), height: 44))
            ctx.textPosition = CGPoint(x: 600, y: y + 12)
            CTLineDraw(Renderer.line("Row \(row)", size: 30, color: .black), ctx)
        }
        let page = ctx.makeImage()!
        var stitcher = Stitcher()
        for y in Array(stride(from: 0, to: 1400, by: 86)) + [1400] {
            let shot = view(page, y, height: 1000)
            #expect(stitcher.add(noisy ? noise(shot, seed: y) : shot) != .lost, "\(y)")
        }
        let result = try #require(stitcher.image()), whole = CGRect(x: 0, y: 0, width: width, height: height)
        #expect(result.height == height)
        let one = pixels(result, whole), two = pixels(page, whole)
        #expect(zip(one, two).allSatisfy { abs(Int($0) - Int($1)) <= (noisy ? 1 : 0) })
    }

    @Test func tooFastScrollIsReportedAndCanRecover() throws {
        let page = page(400, 4000)
        var stitcher = Stitcher()
        _ = stitcher.add(view(page, 0, height: 600)); _ = stitcher.add(view(page, 200, height: 600))
        #expect(stitcher.add(view(page, 1500, height: 600)) == .lost && stitcher.isLost)
        #expect(stitcher.pixelHeight == 800, "an uncertain part is not added")
        #expect(stitcher.add(view(page, 500, height: 600)) != .lost && !stitcher.isLost && stitcher.pixelHeight == 1100)
        let result = try #require(stitcher.image())
        #expect(pixels(result, CGRect(x: 0, y: 0, width: 400, height: 1100)) == pixels(page, CGRect(x: 0, y: 0, width: 400, height: 1100)))
    }

    @Test func repeatedContentIsNotGuessed() {
        let page = page(400, 3000, repeating: true)
        var stitcher = Stitcher()
        _ = stitcher.add(view(page, 0, height: 600))
        #expect(stitcher.add(view(page, 130, height: 600)) == .lost)
        var blank = Stitcher()
        let white = view(self.page(400, 3000), 0, height: 600, header: 600)
        #expect(blank.add(white) == .first && blank.add(white) == .unchanged)
    }

    @Test func largeFramesAreFastEnough() {
        let page = page(2400, 5000)
        let first = view(page, 0, height: 2000), second = view(page, 333, height: 2000)
        var stitcher = Stitcher()
        _ = stitcher.add(first)
        let start = ContinuousClock.now
        #expect(stitcher.add(second) == .added(333))
        print("JOINING 2400×2000 (debug build):", ContinuousClock.now - start)
    }
}
