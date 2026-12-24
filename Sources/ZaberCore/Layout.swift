import CoreGraphics

/// Dimensions of the resulting image and conversion between it and the original. The origin is always at the top left.
public struct Layout: Hashable, Sendable {
    /// Size of the whole result in pixels.
    public let canvas: CGSize
    /// Where the (cropped) screenshot lies in the result.
    public let imageFrame: CGRect
    /// The visible part of the original.
    public let crop: CGRect

    public init(imageSize: CGSize, document: EditDocument) {
        crop = Self.clampedCrop(document.crop, imageSize: imageSize)
        guard document.style.background != .none else {
            canvas = crop.size
            imageFrame = CGRect(origin: .zero, size: crop.size)
            return
        }
        let padding = (max(crop.width, crop.height) * document.style.padding).rounded()
        var size = CGSize(width: crop.width + 2 * padding, height: crop.height + 2 * padding)
        if let ratio = document.style.aspect.value {
            if size.width / size.height < ratio {
                size.width = (size.height * ratio).rounded()
            } else {
                size.height = (size.width / ratio).rounded()
            }
        }
        canvas = size
        imageFrame = CGRect(
            x: ((size.width - crop.width) / 2).rounded(),
            y: ((size.height - crop.height) / 2).rounded(),
            width: crop.width, height: crop.height
        )
    }

    /// The crop aligned to whole pixels inside the image; an invalid crop means the whole image.
    public static func clampedCrop(_ crop: CGRect?, imageSize: CGSize) -> CGRect {
        let full = CGRect(origin: .zero, size: imageSize)
        guard let crop else { return full }
        let clamped = crop.standardized.integral.intersection(full)
        return clamped.isNull || clamped.width < 1 || clamped.height < 1 ? full : clamped
    }

    public func toImage(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - imageFrame.minX + crop.minX, y: point.y - imageFrame.minY + crop.minY)
    }

    public func toCanvas(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + imageFrame.minX - crop.minX, y: point.y + imageFrame.minY - crop.minY)
    }
}
