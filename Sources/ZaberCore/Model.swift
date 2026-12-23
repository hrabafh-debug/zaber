import CoreGraphics
import Foundation

/// Barva v sRGB, nezávislá na AppKitu a uložitelná do JSON.
public struct RGBA: Codable, Hashable, Sendable {
    public var r, g, b, a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public init(hex: UInt32) {
        self.init(
            Double((hex >> 16) & 0xFF) / 255,
            Double((hex >> 8) & 0xFF) / 255,
            Double(hex & 0xFF) / 255
        )
    }

    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    /// Světlá barva potřebuje tmavý text a naopak.
    public var isLight: Bool { 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.6 }

    public func withAlpha(_ alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }
}

public struct Annotation: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case arrow, rectangle, ellipse, text, highlight, blur, step
    }

    public var id: UUID
    public var kind: Kind
    /// Počátek a konec tažení v pixelech originálu, počátek vlevo nahoře.
    /// U textu je `start` levý horní roh, u čísla kroku střed.
    public var start: CGPoint
    public var end: CGPoint
    public var color: RGBA
    /// Tloušťka čáry v pixelech originálu; odvozuje se z ní i velikost textu a čísla.
    public var width: CGFloat
    public var text: String

    public init(
        id: UUID = UUID(), kind: Kind, start: CGPoint, end: CGPoint,
        color: RGBA, width: CGFloat, text: String = ""
    ) {
        self.id = id; self.kind = kind; self.start = start; self.end = end
        self.color = color; self.width = width; self.text = text
    }

    /// Obdélník mezi oběma body bez ohledu na směr tažení.
    public var rect: CGRect {
        CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        )
    }

    public var fontSize: CGFloat { width * 5 }
    public var stepRadius: CGFloat { width * 4 }

    public mutating func move(by delta: CGSize) {
        start.x += delta.width; start.y += delta.height
        end.x += delta.width; end.y += delta.height
    }
}

public enum Background: Codable, Hashable, Sendable {
    case none
    case solid(RGBA)
    /// Lineární přechod shora vlevo dolů vpravo.
    case gradient([RGBA])
}

public enum AspectRatio: String, Codable, CaseIterable, Sendable {
    case auto, square, fourThree, sixteenNine, nineSixteen

    public var value: CGFloat? {
        switch self {
        case .auto: nil
        case .square: 1
        case .fourThree: 4.0 / 3
        case .sixteenNine: 16.0 / 9
        case .nineSixteen: 9.0 / 16
        }
    }
}

public struct FrameStyle: Codable, Hashable, Sendable {
    public var background: Background
    /// Podíl delší strany snímku, 0–0,25.
    public var padding: Double
    /// Podíl kratší strany snímku, 0–0,1.
    public var cornerRadius: Double
    /// Síla stínu 0–1.
    public var shadow: Double
    public var aspect: AspectRatio

    public init(
        background: Background = .none, padding: Double = 0.08,
        cornerRadius: Double = 0.02, shadow: Double = 0.5, aspect: AspectRatio = .auto
    ) {
        self.background = background; self.padding = padding
        self.cornerRadius = cornerRadius; self.shadow = shadow; self.aspect = aspect
    }
}

public struct EditDocument: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var style: FrameStyle
    public var crop: CGRect?
    public var annotations: [Annotation]

    public init(style: FrameStyle = FrameStyle(), crop: CGRect? = nil, annotations: [Annotation] = []) {
        version = Self.currentVersion
        self.style = style; self.crop = crop; self.annotations = annotations
    }

    /// Další volné číslo kroku.
    public var nextStep: Int {
        (annotations.filter { $0.kind == .step }.compactMap { Int($0.text) }.max() ?? 0) + 1
    }
}

public struct ShotItem: Codable, Identifiable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable { case area, window, screen, imported, scroll, web, recording }

    public let id: UUID
    /// Pořadové číslo políčka; mazáním ostatních snímků se nemění.
    public let number: Int
    public var name: String
    public let createdAt: Date
    public let source: Source
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Kolik pixelů připadá na jeden bod obrazovky.
    public let scale: Double
    /// Délka nahrávky v sekundách; obrázky ji nemají.
    public let duration: Double?

    public init(id: UUID = UUID(), number: Int, name: String, createdAt: Date, source: Source,
                pixelWidth: Int, pixelHeight: Int, scale: Double, duration: Double? = nil) {
        self.duration = duration
        self.id = id; self.number = number; self.name = name; self.createdAt = createdAt; self.source = source
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.scale = scale
    }
}
