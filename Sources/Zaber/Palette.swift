import AppKit
import SwiftUI
import ZaberCore

enum Palette {
    /// Světlo pro výběr a drobné zvýraznění.
    static let light = Color(.sRGB, red: 1.0, green: 0.80, blue: 0.97)
    /// Hlavní akce; bílý text má kontrast alespoň 4,5 : 1.
    static let action = Color(.sRGB, red: 0.753, green: 0.149, blue: 0.827)
    /// Podklad pod náhledy.
    static let well = Color.black.opacity(0.28)
    static let edge = Color.white.opacity(0.18)

    struct Named<Value: Hashable>: Hashable { let name: String; let value: Value }

    static let inks: [Named<RGBA>] = [
        .init(name: "Červená", value: RGBA(hex: 0xE8452B)),
        .init(name: "Žlutá", value: RGBA(hex: 0xF6C32C)),
        .init(name: "Zelená", value: RGBA(hex: 0x23925A)),
        .init(name: "Modrá", value: RGBA(hex: 0x2563C9)),
        .init(name: "Černá", value: RGBA(hex: 0x17191C)),
        .init(name: "Bílá", value: RGBA(hex: 0xFFFFFF)),
    ]

    static let backgrounds: [Named<Background>] = [
        .init(name: "Bez pozadí", value: .none),
        .init(name: "Papír", value: .solid(RGBA(hex: 0xE9E7E1))),
        .init(name: "Grafit", value: .solid(RGBA(hex: 0x2A2D32))),
        .init(name: "Cihla", value: .gradient([RGBA(hex: 0xE98A5B), RGBA(hex: 0xB5402F)])),
        .init(name: "Mech", value: .gradient([RGBA(hex: 0xB9C98F), RGBA(hex: 0x4D7A58)])),
        .init(name: "Rybník", value: .gradient([RGBA(hex: 0x9CCFCB), RGBA(hex: 0x2B6C86)])),
        .init(name: "Švestka", value: .gradient([RGBA(hex: 0xC79AB4), RGBA(hex: 0x5B3A63)])),
        .init(name: "Obilí", value: .gradient([RGBA(hex: 0xF7E3A8), RGBA(hex: 0xDFA24A)])),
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
