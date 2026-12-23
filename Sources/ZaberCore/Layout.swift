import CoreGraphics

/// Rozměry výsledného obrázku a převod mezi ním a originálem. Vše s počátkem vlevo nahoře.
public struct Layout: Hashable, Sendable {
    /// Velikost celého výsledku v pixelech.
    public let canvas: CGSize
    /// Kde ve výsledku leží (oříznutý) snímek.
    public let imageFrame: CGRect
    /// Viditelná část originálu.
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

    /// Ořez zarovnaný na celé pixely uvnitř obrázku; neplatný ořez znamená celý obrázek.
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
