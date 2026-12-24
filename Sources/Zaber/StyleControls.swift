import SwiftUI
import ZaberCore

struct InspectorSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

struct LabeledSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    /// A value readable by VoiceOver and shown next to the slider.
    var text: String?
    let set: (Double) -> Void

    var body: some View {
        HStack {
            Text(title).frame(width: 74, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { set($0) }), in: range).accessibilityLabel(title)
            if let text { Text(text).font(.callout).monospacedDigit().foregroundStyle(.white.opacity(0.75)).frame(width: 40, alignment: .trailing) }
        }
    }
}

struct Swatch: View {
    let name: String
    let fill: AnyShapeStyle
    let selected: Bool
    var circle = false
    let action: () -> Void

    var body: some View {
        let shape = circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 7))
        Button(action: action) {
            shape.fill(fill)
                .overlay(shape.stroke(.white.opacity(0.3), lineWidth: 1))
                .overlay { if name == L("No background") { Image(systemName: "nosign").foregroundStyle(.white.opacity(0.75)) } }
                .frame(width: circle ? 24 : nil, height: circle ? 24 : 38)
                .padding(3)
                .overlay { if selected { (circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 10))).stroke(Palette.light, lineWidth: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Background and frame, the same for screenshots and video.
struct StyleControls: View {
    let style: FrameStyle
    /// A change with a key used to merge quick steps into one.
    let change: (String?, (inout FrameStyle) -> Void) -> Void

    var body: some View {
        InspectorSection(L("Background")) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(Palette.backgrounds, id: \.self) { item in
                    Swatch(name: item.name, fill: item.value.shapeStyle, selected: style.background == item.value) {
                        change(nil) { $0.background = item.value }
                    }
                }
            }
            ColorPicker("Custom color", selection: Binding {
                if case .solid(let color) = style.background { color.color } else { .white }
            } set: { color in
                change("background-color") { $0.background = .solid(RGBA(color)) }
            }, supportsOpacity: false)
        }
        if style.background != .none {
            InspectorSection(L("Frame")) {
                slider(L("Padding"), \.padding, 0...0.25)
                slider(L("Corners"), \.cornerRadius, 0...0.1)
                slider(L("Shadow"), \.shadow, 0...1)
                Picker("Aspect ratio", selection: Binding(get: { style.aspect }, set: { value in change(nil) { $0.aspect = value } })) {
                    Text("Match image").tag(AspectRatio.auto)
                    Text("1 : 1").tag(AspectRatio.square)
                    Text("4 : 3").tag(AspectRatio.fourThree)
                    Text("16 : 9").tag(AspectRatio.sixteenNine)
                    Text("9 : 16").tag(AspectRatio.nineSixteen)
                }
            }
        }
    }

    private func slider(_ title: String, _ path: WritableKeyPath<FrameStyle, Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledSlider(title: title, value: style[keyPath: path], range: range) { value in change(title) { $0[keyPath: path] = value } }
    }
}
