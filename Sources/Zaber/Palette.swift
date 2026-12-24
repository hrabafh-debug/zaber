import AppKit
import SwiftUI
import ZaberCore

enum Palette {
    /// Light for selection and subtle highlights.
    static let light = Color(.sRGB, red: 1.0, green: 0.80, blue: 0.97)
    /// Main action; white text has a contrast of at least 4.5:1.
    static let action = Color(.sRGB, red: 0.753, green: 0.149, blue: 0.827)
    /// Backing under previews.
    static let well = Color.black.opacity(0.28)
    static let edge = Color.white.opacity(0.18)

    struct Named<Value: Hashable>: Hashable { let name: String; let value: Value }

    static let inks: [Named<RGBA>] = [
        .init(name: L("Red"), value: RGBA(hex: 0xE8452B)),
        .init(name: L("Yellow"), value: RGBA(hex: 0xF6C32C)),
        .init(name: L("Green"), value: RGBA(hex: 0x23925A)),
        .init(name: L("Blue"), value: RGBA(hex: 0x2563C9)),
        .init(name: L("Black"), value: RGBA(hex: 0x17191C)),
        .init(name: L("White"), value: RGBA(hex: 0xFFFFFF)),
    ]

    static let backgrounds: [Named<Background>] = [
        .init(name: L("No background"), value: .none),
        .init(name: L("Paper"), value: .solid(RGBA(hex: 0xE9E7E1))),
        .init(name: L("Graphite"), value: .solid(RGBA(hex: 0x2A2D32))),
        .init(name: L("Brick"), value: .gradient([RGBA(hex: 0xE98A5B), RGBA(hex: 0xB5402F)])),
        .init(name: L("Moss"), value: .gradient([RGBA(hex: 0xB9C98F), RGBA(hex: 0x4D7A58)])),
        .init(name: L("Pond"), value: .gradient([RGBA(hex: 0x9CCFCB), RGBA(hex: 0x2B6C86)])),
        .init(name: L("Plum"), value: .gradient([RGBA(hex: 0xC79AB4), RGBA(hex: 0x5B3A63)])),
        .init(name: L("Wheat"), value: .gradient([RGBA(hex: 0xF7E3A8), RGBA(hex: 0xDFA24A)])),
    ]
}

extension RGBA {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    init(_ color: Color) {
        let value = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(value.redComponent, value.greenComponent, value.blueComponent, value.alphaComponent)
    }
}

extension Background {
    var shapeStyle: AnyShapeStyle {
        switch self {
        case .none: AnyShapeStyle(.clear)
        case .solid(let color): AnyShapeStyle(color.color)
        case .gradient(let colors):
            AnyShapeStyle(LinearGradient(colors: colors.map(\.color), startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }
}
