import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The only place where the result is drawn. Used by the editor canvas and the export.
public enum Renderer {
    /// Draws the document into a context with the origin at the top left, 1 unit = 1 pixel of the result.
    /// - Parameter hidden: an annotation currently being edited elsewhere (a text field).
    public static func draw(
        image: CGImage, document: EditDocument, in ctx: CGContext, hidden: UUID? = nil
    ) {
        let imageSize = CGSize(width: image.width, height: image.height)
        let layout = Layout(imageSize: imageSize, document: document)
        let style = document.style
        let hasFrame = style.background != .none
        let frame = layout.imageFrame

        ctx.saveGState()
        defer { ctx.restoreGState() }

        drawBackground(style.background, size: layout.canvas, in: ctx)

        let radius = hasFrame ? min(frame.width, frame.height) * style.cornerRadius : 0
        let outline = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        if hasFrame, style.shadow > 0 {
            // The shadow is computed in device coordinates, so it is multiplied by the context scale.
            let deviceScale = abs(ctx.userSpaceToDeviceSpaceTransform.a)
            let reach = max(frame.width, frame.height) * 0.03 * deviceScale
            ctx.setShadow(
                offset: CGSize(width: 0, height: -reach * 0.4), blur: reach,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.7 * style.shadow)
            )
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(outline)
        ctx.clip()
        ctx.translateBy(x: frame.minX - layout.crop.minX, y: frame.minY - layout.crop.minY)
        ctx.clip(to: layout.crop)
        drawImage(image, in: CGRect(origin: .zero, size: imageSize), ctx: ctx)

        // Blurs always go under other markup so they don't cover arrows and text.
        for item in document.annotations where item.kind == .blur && item.id != hidden {
            drawPixelated(item, image: image, in: ctx)
        }
        for item in document.annotations where item.kind != .blur && item.id != hidden {
            draw(item, in: ctx)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Renders the result at full resolution.
    public static func render(image: CGImage, document: EditDocument, maxSide: CGFloat? = nil) -> CGImage? {
        let canvas = Layout(
            imageSize: CGSize(width: image.width, height: image.height), document: document
        ).canvas
        let scale = maxSide.map { min(1, $0 / max(canvas.width, canvas.height)) } ?? 1
        let width = max(1, Int((canvas.width * scale).rounded()))
        let height = max(1, Int((canvas.height * scale).rounded()))
        // An 8-bit context doesn't support extended color spaces, P3 or sRGB is used instead.
        let spaces = [image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil },
                      image.colorSpace?.isWideGamutRGB == true ? CGColorSpace(name: CGColorSpace.displayP3) : nil,
                      CGColorSpace(name: CGColorSpace.sRGB)].compactMap(\.self)
        guard let ctx = spaces.lazy.compactMap({ space in
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }).first else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / canvas.width, y: -CGFloat(height) / canvas.height)
        draw(image: image, document: document, in: ctx)
        return ctx.makeImage()
    }

    public enum Format: Sendable { case png, jpeg }

    /// - Parameter pointScale: how many pixels there are per point; stored as DPI.
    public static func encode(_ image: CGImage, as format: Format, pointScale: Double = 1) -> Data? {
        let data = NSMutableData()
        let type: UTType = format == .png ? .png : .jpeg
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return nil }
        let source = format == .jpeg ? flattened(image) ?? image : image
        let dpi = 72 * pointScale
        CGImageDestinationAddImage(destination, source, [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: - Text

    static func line(_ text: String, size: CGFloat, color: CGColor) -> CTLine {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let traits = [kCTFontWeightTrait: 0.3] as CFDictionary
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base), [kCTFontTraitsAttribute: traits] as CFDictionary
        )
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        // CFAttributedStringCreate returns nil only when out of memory.
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes)!)
    }

    static let lineHeight: CGFloat = 1.25

    static func textSize(of item: Annotation) -> CGSize {
        let lines = item.text.components(separatedBy: "\n")
        let color = item.color.cgColor
        let widths = lines.map {
            CGFloat(CTLineGetTypographicBounds(line($0, size: item.fontSize, color: color), nil, nil, nil))
        }
        return CGSize(
            width: max(widths.max() ?? 0, item.fontSize * 0.5),
            height: CGFloat(lines.count) * item.fontSize * lineHeight
        )
    }

    // MARK: - Drawing the parts

    static func drawBackground(_ background: Background, size: CGSize, in ctx: CGContext) {
        let rect = CGRect(origin: .zero, size: size)
        switch background {
        case .none:
            break
        case .solid(let color):
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
        case .gradient(let colors):
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: colors.map(\.cgColor) as CFArray, locations: nil
            ) else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.drawLinearGradient(
                gradient, start: .zero, end: CGPoint(x: size.width, y: size.height),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            ctx.restoreGState()
        }
    }

    /// CGContext draws images upside down when its origin is at the top.
    private static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// Replaces an area with a coarse mosaic. The mosaic is made of only a few averages,
    /// so the original text can't be recovered from the result.
    private static func drawPixelated(_ item: Annotation, image: CGImage, in ctx: CGContext) {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = item.rect.integral.intersection(full)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1, let part = image.cropping(to: rect) else { return }
        let block = max(12, item.width * 4)
        let columns = max(1, Int((rect.width / block).rounded(.up)))
        let rows = max(1, Int((rect.height / block).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let small = CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return fillOpaque(rect, in: ctx) }
        small.setFillColor(CGColor(gray: 1, alpha: 1))
        small.fill(CGRect(x: 0, y: 0, width: columns, height: rows))
        small.interpolationQuality = .medium
        small.draw(part, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let mosaic = small.makeImage() else { return fillOpaque(rect, in: ctx) }
        ctx.saveGState()
        // No smoothed edges, so the original doesn't show through at the border.
        ctx.setShouldAntialias(false)
        ctx.interpolationQuality = .none
        drawImage(mosaic, in: rect, ctx: ctx)
        ctx.restoreGState()
    }

    /// If the mosaic can't be created, the content is covered rather than left readable.
    private static func fillOpaque(_ rect: CGRect, in ctx: CGContext) {
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(rect)
    }

    private static func draw(_ item: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color = item.color.cgColor
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(item.width)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)

        switch item.kind {
        case .arrow:
            drawArrow(item, in: ctx)
        case .rectangle:
            let radius = min(item.width * 1.5, item.rect.width / 2, item.rect.height / 2)
            ctx.addPath(CGPath(roundedRect: item.rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()
        case .ellipse:
            ctx.strokeEllipse(in: item.rect)
        case .highlight:
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(item.color.withAlpha(0.45).cgColor)
            ctx.fill(item.rect)
        case .text:
            var top = item.start.y
            for text in item.text.components(separatedBy: "\n") {
                draw(line(text, size: item.fontSize, color: color),
                     at: CGPoint(x: item.start.x, y: top + item.fontSize), in: ctx)
                top += item.fontSize * lineHeight
            }
        case .step:
            ctx.fillEllipse(in: item.bounds)
            let ink = item.color.isLight ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1)
            let size = item.stepRadius * (item.text.count > 2 ? 0.8 : 1.15)
            let label = line(item.text, size: size, color: ink)
            let width = CGFloat(CTLineGetTypographicBounds(label, nil, nil, nil))
            draw(label, at: CGPoint(x: item.start.x - width / 2, y: item.start.y + size * 0.355), in: ctx)
        case .blur:
            break
        }
    }

    private static func draw(_ line: CTLine, at baseline: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: baseline.x, y: baseline.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawArrow(_ item: Annotation, in ctx: CGContext) {
        let dx = item.end.x - item.start.x, dy = item.end.y - item.start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let ux = dx / length, uy = dy / length
        let head = min(item.width * 4.5, length * 0.7)
        let half = head * 0.55
        let base = CGPoint(x: item.end.x - ux * head, y: item.end.y - uy * head)
        ctx.move(to: item.start)
        ctx.addLine(to: CGPoint(x: base.x + ux * head * 0.2, y: base.y + uy * head * 0.2))
        ctx.strokePath()
        ctx.move(to: item.end)
        ctx.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
        ctx.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
        ctx.closePath()
        ctx.setLineWidth(item.width * 0.5)
        ctx.drawPath(using: .fillStroke)
    }

    /// JPEG has no transparency; without a backing, transparent areas would turn black.
    private static func flattened(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }
}
