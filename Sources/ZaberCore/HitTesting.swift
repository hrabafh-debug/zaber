import CoreGraphics

extension Annotation {
    /// Bounds of the visible form in pixels of the original.
    public var bounds: CGRect {
        switch kind {
        case .text:
            CGRect(origin: start, size: Renderer.textSize(of: self))
        case .step:
            CGRect(x: start.x - stepRadius, y: start.y - stepRadius,
                   width: stepRadius * 2, height: stepRadius * 2)
        case .arrow, .rectangle, .ellipse:
            rect.insetBy(dx: -width / 2, dy: -width / 2)
        case .highlight, .blur:
            rect
        }
    }

    public func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let reach = width / 2 + tolerance
        switch kind {
        case .arrow:
            return distance(from: point, toSegment: start, end) <= reach + width
        case .rectangle:
            let inner = rect.insetBy(dx: reach, dy: reach)
            return rect.insetBy(dx: -reach, dy: -reach).contains(point)
                && (inner.isNull || !inner.contains(point))
        case .ellipse:
            let rx = rect.width / 2, ry = rect.height / 2
            guard rx > reach, ry > reach else {
                return rect.insetBy(dx: -reach, dy: -reach).contains(point)
            }
            func level(_ dx: CGFloat) -> CGFloat {
                let x = (point.x - rect.midX) / (rx + dx), y = (point.y - rect.midY) / (ry + dx)
                return x * x + y * y
            }
            return level(reach) <= 1 && level(-reach) >= 1
        case .text, .step, .highlight, .blur:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    private func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}

extension EditDocument {
    /// The topmost annotation under a point in pixels of the original.
    public func annotation(at point: CGPoint, tolerance: CGFloat) -> Annotation? {
        annotations.last { $0.contains(point, tolerance: tolerance) }
    }
}
