import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Metal

/// Composes one frame of the video. Used by both the preview and the export, so the result is the same.
public final class MovieRenderer: Sendable {
    public let project: MovieProject
    public let size: CGSize
    private let cursor: CursorTrack
    private let still: CIImage?
    /// Frame of the recording in the result, origin at the bottom left.
    private let frame: CGRect
    private let background: CIImage
    private let shadow: CIImage?
    private let mask: CIImage?
    private let pointer: CIImage
    private let ring: CIImage
    private let titles: [UUID: [CIImage]]
    private let unit: CGFloat

    /// Blended in sRGB like when drawing images, so shadows and transparency come out the same.
    public static let context = CIContext(mtlDevice: MTLCreateSystemDefaultDevice()!, options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, .cacheIntermediates: false, .name: "Zaber",
    ])

    public init(project: MovieProject, sourceSize: CGSize, cursor: CursorTrack = CursorTrack(samples: []), still: CGImage? = nil, maxSide: CGFloat = 3840) {
        self.project = project; self.cursor = cursor
        let layout = Layout(imageSize: sourceSize, document: EditDocument(style: project.style))
        let scale = min(1, maxSide / max(layout.canvas.width, layout.canvas.height))
        // Codecs want even dimensions.
        let size = CGSize(width: max(2, (layout.canvas.width * scale / 2).rounded() * 2), height: max(2, (layout.canvas.height * scale / 2).rounded() * 2))
        self.size = size
        let sx = size.width / layout.canvas.width, sy = size.height / layout.canvas.height
        let rect = layout.imageFrame
        let frame = CGRect(x: rect.minX * sx, y: size.height - rect.maxY * sy, width: rect.width * sx, height: rect.height * sy)
        self.frame = frame
        unit = min(size.width, size.height) / 1080

        let hasFrame = project.style.background != .none
        background = hasFrame ? Self.draw(size) { ctx in
            ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
            Renderer.drawBackground(project.style.background, size: size, in: ctx)
        } : CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let radius = hasFrame ? min(frame.width, frame.height) * project.style.cornerRadius : 0
        mask = radius > 0 ? Self.draw(size) { ctx in
            ctx.setFillColor(.white)
            ctx.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.fillPath()
        } : nil
        if hasFrame, project.style.shadow > 0 {
            let reach = max(frame.width, frame.height) * 0.03, outer = CGRect(origin: .zero, size: size)
            shadow = Self.draw(size) { ctx in
                // Only the shadow is drawn, the shape itself lies outside the canvas.
                ctx.setShadow(offset: CGSize(width: outer.width * 2, height: -reach * 0.4), blur: reach, color: CGColor(gray: 0, alpha: 0.7 * project.style.shadow))
                ctx.setFillColor(.black)
                ctx.addPath(CGPath(roundedRect: frame.offsetBy(dx: -outer.width * 2, dy: 0), cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.fillPath()
            }
        } else { shadow = nil }
        self.still = still.map { CIImage(cgImage: $0) }
        pointer = Self.pointer(height: 34 * unit * project.cursorSize)
        ring = Self.draw(CGSize(width: 128, height: 128)) { ctx in
            // A dark outline so the circle is visible on a white page too.
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.55)); ctx.setLineWidth(11); ctx.strokeEllipse(in: CGRect(x: 6, y: 6, width: 116, height: 116))
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.35)); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95)); ctx.setLineWidth(5)
            ctx.addEllipse(in: CGRect(x: 6, y: 6, width: 116, height: 116)); ctx.drawPath(using: .fillStroke)
        }
        let fontSize = 54 * unit
        titles = Dictionary(uniqueKeysWithValues: project.titles.map { title in
            // For typing letter by letter, all intermediate steps are prepared.
            let steps = title.animation == .typing ? title.text.indices.map { String(title.text[...$0]) } : [title.text]
            return (title.id, steps.map { Self.label($0, full: title.text, size: fontSize, maxWidth: size.width * 0.86) })
        })
    }

    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> CIImage {
        guard let ctx = CGContext(data: nil, width: max(1, Int(size.width.rounded(.up))), height: max(1, Int(size.height.rounded(.up))), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        body(ctx)
        return ctx.makeImage().map { CIImage(cgImage: $0) } ?? CIImage.empty()
    }

    /// A custom arrow, its tip is at the top left.
    private static func pointer(height: CGFloat) -> CIImage {
        let margin = height * 0.2, size = CGSize(width: height * 0.72 + 2 * margin, height: height + 2 * margin)
        return draw(size) { ctx in
            let points: [(CGFloat, CGFloat)] = [(0, 0), (0, 0.82), (0.2, 0.64), (0.33, 0.95), (0.47, 0.89), (0.34, 0.59), (0.6, 0.57)]
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: margin + $0.0 * height, y: size.height - margin - $0.1 * height) }); path.closeSubpath()
            ctx.setLineJoin(.round); ctx.setLineWidth(height * 0.09)
            ctx.setShadow(offset: CGSize(width: 0, height: -height * 0.04), blur: height * 0.12, color: CGColor(gray: 0, alpha: 0.45))
            ctx.setStrokeColor(.white); ctx.addPath(path); ctx.strokePath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(CGColor(gray: 0.08, alpha: 1)); ctx.addPath(path); ctx.fillPath()
        }
    }

    /// White text on a dark backing; the backing width matches the full text so it doesn't move while typing.
    private static func label(_ text: String, full: String, size: CGFloat, maxWidth: CGFloat) -> CIImage {
        func width(_ size: CGFloat) -> CGFloat {
            full.components(separatedBy: "\n").map { CGFloat(CTLineGetTypographicBounds(Renderer.line($0, size: size, color: .white), nil, nil, nil)) }.max() ?? 0
        }
        var size = size
        let natural = width(size)
        if natural > maxWidth - size * 1.4 { size *= (maxWidth - size * 1.4) / natural }
        let lines = text.components(separatedBy: "\n"), count = full.components(separatedBy: "\n").count
        let box = CGSize(width: width(size) + size * 1.4, height: CGFloat(count) * size * 1.25 + size * 0.7)
        return draw(box) { ctx in
            ctx.setFillColor(CGColor(gray: 0.04, alpha: 0.72))
            let radius = min(size * 0.45, box.height / 2, box.width / 2)
            ctx.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.fillPath()
            for (index, line) in lines.enumerated() {
                ctx.textPosition = CGPoint(x: size * 0.7, y: box.height - size * 0.35 - CGFloat(index) * size * 1.25 - size * 0.97)
                CTLineDraw(Renderer.line(line, size: size, color: .white), ctx)
            }
        }
    }

    // MARK: One frame

    /// - Parameters:
    ///   - time: time in the resulting video
    ///   - screen: picture of the recording; not used for an animated screenshot
    public func image(at time: Double, screen: CIImage?, camera: CIImage? = nil) -> CIImage {
        let source = project.sourceTime(time), canvas = CGRect(origin: .zero, size: size)
        var layer = CIImage.empty()
        if let picture = still ?? screen, picture.extent.width > 0, picture.extent.height > 0 {
            let fit = CGAffineTransform(translationX: -picture.extent.minX, y: -picture.extent.minY)
                .concatenating(CGAffineTransform(scaleX: frame.width / picture.extent.width, y: frame.height / picture.extent.height))
                .concatenating(CGAffineTransform(translationX: frame.minX, y: frame.minY))
            layer = picture.transformed(by: fit, highQualityDownsample: true).cropped(to: frame)
            layer = drawCursor(over: layer, at: source).cropped(to: frame)
            if let mask {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = layer; blend.backgroundImage = CIImage.empty(); blend.maskImage = mask
                layer = blend.outputImage?.cropped(to: frame) ?? layer
            }
            if let shadow { layer = layer.composited(over: shadow) }
        }
        let view = project.view(at: source)
        if view.scale != 1 {
            let focus = CGPoint(x: frame.minX + view.center.x * frame.width, y: frame.maxY - view.center.y * frame.height)
            layer = layer.transformed(by: CGAffineTransform(translationX: -focus.x, y: -focus.y)
                .concatenating(CGAffineTransform(scaleX: view.scale, y: view.scale))
                .concatenating(CGAffineTransform(translationX: frame.midX, y: frame.midY)))
        }
        layer = tilt(layer, at: time)
        var result = layer.composited(over: background)
        if let camera, project.camera.visible { result = drawCamera(camera, over: result) }
        return drawTitles(over: result, at: source).cropped(to: canvas)
    }

    private func drawCursor(over image: CIImage, at source: Double) -> CIImage {
        guard project.showsCursor else { return image }
        func place(_ point: CGPoint) -> CGPoint { CGPoint(x: frame.minX + point.x * frame.width, y: frame.maxY - point.y * frame.height) }
        var result = image
        if project.highlightsClicks, let ripple = cursor.ripple(at: source) {
            let diameter = (24 + 70 * MovieProject.ease(ripple.progress)) * unit * project.cursorSize, center = place(ripple.point)
            let circle = ring.transformed(by: CGAffineTransform(scaleX: diameter / 128, y: diameter / 128)
                .concatenating(CGAffineTransform(translationX: center.x - diameter / 2, y: center.y - diameter / 2)))
            result = fade(circle, 1 - ripple.progress).composited(over: result)
        }
        if let position = cursor.position(at: source), (-0.02...1.02).contains(position.x), (-0.02...1.02).contains(position.y) {
            let tip = place(position), margin = 34 * unit * project.cursorSize * 0.2
            result = pointer.transformed(by: CGAffineTransform(translationX: tip.x - margin, y: tip.y - pointer.extent.height + margin)).composited(over: result)
        }
        return result
    }

    private func fade(_ image: CIImage, _ amount: Double) -> CIImage {
        guard amount < 0.999 else { return image }
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: max(0, amount))
        return filter.outputImage ?? image
    }

    private func tilt(_ image: CIImage, at time: Double) -> CIImage {
        let pose = self.project.pose(at: time)
        guard pose.yaw != 0 || pose.pitch != 0 || pose.scale != 1, !image.extent.isInfinite, !image.extent.isEmpty else { return image }
        let yaw = pose.yaw * .pi / 180, pitch = pose.pitch * .pi / 180, distance = 2.4 * max(size.width, size.height)
        // A zoomed picture extends past the canvas; distant edges would end up behind the camera.
        let area = image.extent.intersection(CGRect(origin: .zero, size: size).insetBy(dx: -size.width, dy: -size.height))
        func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let px = (x - size.width / 2) * pose.scale, py = (y - size.height / 2) * pose.scale
            let x1 = px * cos(yaw), z1 = px * sin(yaw), y2 = py * cos(pitch) - z1 * sin(pitch), z2 = py * sin(pitch) + z1 * cos(pitch)
            let factor = distance / max(distance * 0.2, distance + z2)
            return CGPoint(x: size.width / 2 + x1 * factor, y: size.height / 2 + y2 * factor)
        }
        let filter = CIFilter.perspectiveTransform()
        filter.inputImage = image.cropped(to: area)
        filter.topLeft = corner(area.minX, area.maxY); filter.topRight = corner(area.maxX, area.maxY)
        filter.bottomLeft = corner(area.minX, area.minY); filter.bottomRight = corner(area.maxX, area.minY)
        return filter.outputImage ?? image
    }

    private func drawCamera(_ camera: CIImage, over image: CIImage) -> CIImage {
        let source = camera.extent, side = min(source.width, source.height)
        guard side > 0 else { return image }
        let diameter = min(size.width, size.height) * project.camera.size, margin = 40 * unit
        let left = project.camera.corner == .topLeft || project.camera.corner == .bottomLeft
        let bottom = project.camera.corner == .bottomLeft || project.camera.corner == .bottomRight
        let origin = CGPoint(x: left ? margin : size.width - margin - diameter, y: bottom ? margin : size.height - margin - diameter)
        // Mirrored, the way people are used to seeing themselves.
        let square = camera.cropped(to: CGRect(x: source.midX - side / 2, y: source.midY - side / 2, width: side, height: side))
            .transformed(by: CGAffineTransform(translationX: -source.midX, y: -source.midY)
                .concatenating(CGAffineTransform(scaleX: -diameter / side, y: diameter / side))
                .concatenating(CGAffineTransform(translationX: origin.x + diameter / 2, y: origin.y + diameter / 2)))
        let gradient = CIFilter.radialGradient()
        gradient.center = CGPoint(x: origin.x + diameter / 2, y: origin.y + diameter / 2)
        gradient.radius0 = Float(diameter / 2 - 1.5); gradient.radius1 = Float(diameter / 2 - 0.5)
        gradient.color0 = .white; gradient.color1 = .clear
        let blend = CIFilter.blendWithMask()
        blend.inputImage = square; blend.backgroundImage = image; blend.maskImage = gradient.outputImage?.cropped(to: CGRect(origin: origin, size: CGSize(width: diameter, height: diameter)))
        return blend.outputImage ?? image
    }

    private func drawTitles(over image: CIImage, at source: Double) -> CIImage {
        var result = image
        for title in project.titles where source >= title.span.start && source < title.span.end {
            guard let steps = titles[title.id], let last = steps.last else { continue }
            let age = source - title.span.start, ramp = min(0.4, title.span.length / 2)
            let shown = MovieProject.ease(min(age / ramp, (title.span.end - source) / ramp))
            let picture = title.animation == .typing ? steps[min(steps.count - 1, Int(age / 0.045))] : last
            let margin = 70 * unit
            var y = switch title.position {
            case .top: size.height - margin - last.extent.height
            case .center: (size.height - last.extent.height) / 2
            case .bottom: margin
            }
            if title.animation == .slide { y -= (1 - shown) * 50 * unit }
            result = fade(picture, shown).transformed(by: CGAffineTransform(translationX: ((size.width - last.extent.width) / 2).rounded(), y: y.rounded())).composited(over: result)
        }
        return result
    }
}
