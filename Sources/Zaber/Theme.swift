import SwiftUI
import ZaberCore

/// A task in the app; each has its own color and three-dimensional object.
enum LibrarySection: String, CaseIterable, Identifiable {
    case home, recording, web, all

    var id: Self { self }

    var title: String {
        switch self {
        case .home: L("New Capture")
        case .recording: L("Record")
        case .web: "Web"
        case .all: L("Library")
        }
    }

    var symbol: String {
        switch self {
        case .home: "camera.fill"
        case .recording: "record.circle.fill"
        case .web: "globe"
        case .all: "square.stack.fill"
        }
    }

    /// File in Support/Art.
    var art: String { rawValue }

    var mood: Mood {
        switch self {
        case .home: Mood(deep: 0x0B0342, base: 0x4B1A9E, glow: 0x9A2298, action: 0xC026D3)
        case .recording: Mood(deep: 0x42080E, base: 0x9A2810, glow: 0xD25C18, action: 0xDB4A1A)
        case .web: Mood(deep: 0x0A1656, base: 0x1A47A4, glow: 0x3D7FCB, action: 0x2F6FE4)
        case .all: Mood(deep: 0x052A3C, base: 0x0D5566, glow: 0x2A8A80, action: 0x0F8B8D)
        }
    }
}

/// What the library shows.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, shots, recordings, web, imported, shared

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("All")
        case .shots: L("Screenshots")
        case .recordings: L("Recordings")
        case .web: L("Websites")
        case .imported: L("Imported")
        case .shared: L("Shared")
        }
    }

    func includes(_ source: ShotItem.Source) -> Bool {
        switch self {
        case .all: true
        case .shots: [.area, .window, .screen, .scroll].contains(source)
        case .recordings: source == .recording
        case .web: source == .web
        case .imported: source == .imported
        // What matters is a valid link, not the origin.
        case .shared: false
        }
    }
}

struct Mood: Hashable {
    let deep, base, glow, action: UInt32
    static func color(_ hex: UInt32) -> Color { RGBA(hex: hex).color }
}

/// A rich color gradient across the whole window.
struct Atmosphere: View {
    var mood = LibrarySection.home.mood
    /// The editor needs darker surroundings so the screenshot stands out.
    var strength = 1.0

    var body: some View {
        GeometryReader { proxy in
            let reach = max(proxy.size.width, proxy.size.height)
            ZStack {
                Mood.color(mood.deep)
                RadialGradient(colors: [Mood.color(mood.base), Mood.color(mood.base).opacity(0)],
                               center: UnitPoint(x: 0.02, y: 0.35), startRadius: 0, endRadius: reach * 0.75)
                RadialGradient(colors: [Mood.color(mood.glow), Mood.color(mood.glow).opacity(0.45), Mood.color(mood.glow).opacity(0)],
                               center: UnitPoint(x: 0.68, y: -0.05), startRadius: 0, endRadius: reach * 0.62)
                Color.black.opacity(0.62 * (1 - strength))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// A three-dimensional object from the Art folder. Created by scripts/render-art.swift.
struct ArtView: View {
    let name: String

    var body: some View {
        if let image = Self.image(name) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit().accessibilityHidden(true)
        }
    }

    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let image = cache[name] { return image }
        let file = "Art/\(name).png"
        var places = [Bundle.main.resourceURL?.appending(path: file)]
        #if DEBUG
        // In tests the app has no bundle of its own, so files are read straight from the project. The path doesn't belong in the released app.
        places.append(URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Support/\(file)").standardized)
        #endif
        let image = places.compactMap(\.self).lazy.compactMap { NSImage(contentsOf: $0) }.first
        cache[name] = image
        return image
    }
}

extension View {
    /// A glass card with a light edge.
    func glass(_ radius: CGFloat, lit: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(LinearGradient(colors: [.white.opacity(lit ? 0.22 : 0.13), .white.opacity(lit ? 0.12 : 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(lit ? 0.38 : 0.2), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
    }
}

/// White button for the main action in a card.
struct GlossyButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(Mood.color(0x260B57))
            .padding(.horizontal, 13)
            .frame(minHeight: 30)
            .background(shape.fill(LinearGradient(colors: [.white, Color(white: 0.88)], startPoint: .top, endPoint: .bottom)).shadow(color: .black.opacity(0.25), radius: 4, y: 2))
            .brightness(configuration.isPressed ? -0.12 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
    }
}

/// Glow of the round button. Drawn by the window beneath it; made of gradients rather than blur, it looks the same on screen and in a screenshot.
struct ButtonGlow: View {
    let mood: Mood

    var body: some View {
        ZStack {
            glow(Mood.color(mood.action), strength: 0.8, x: 0, y: 0)
            glow(Mood.color(0xFFA36B), strength: 0.28, x: -12, y: -4)
            glow(Mood.color(0x86A8FF), strength: 0.28, x: 12, y: -4)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func glow(_ color: Color, strength: Double, x: CGFloat, y: CGFloat) -> some View {
        Circle().fill(RadialGradient(colors: [color.opacity(0.75 * strength), color.opacity(0.26 * strength), color.opacity(0)], center: .center, startRadius: 34, endRadius: 72))
            .frame(width: 144, height: 144).offset(x: x, y: y)
    }
}

/// Large round button made of the same jelly as the screen's object.
struct RoundButton: View {
    static let size: CGFloat = 84
    let title: String
    /// Name of the image in the Art folder.
    let art: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title) }.buttonStyle(Style(art: art))
    }

    private struct Style: ButtonStyle {
        let art: String
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                .padding(8)
                // The face of the tilted disc is slightly higher than the image center.
                .offset(y: -3)
                .frame(width: RoundButton.size, height: RoundButton.size)
                .background { ArtView(name: art).shadow(color: .black.opacity(0.38), radius: 8, y: 5) }
                .brightness(configuration.isPressed ? -0.1 : hovering ? 0.07 : 0)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .offset(y: configuration.isPressed ? 1.5 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovering)
                .contentShape(Circle())
                .onHover { hovering = $0 }
        }
    }
}

struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .glass(8)
            .brightness(configuration.isPressed ? 0.12 : 0)
            .contentShape(Rectangle())
    }
}
