import SwiftUI
import ZaberCore

/// Dimensions of the start pages. They grow with the window so the content doesn't stay cramped in the middle.
struct Roominess: Hashable {
    /// 0 in the smallest window, 1 in the default one, more in a large one.
    var value: CGFloat = 0

    init() {}
    init(_ size: CGSize) { value = min(max(min((size.width - 574) / 240, (size.height - 500) / 80), 0), 2.1) }

    func callAsFunction(_ small: CGFloat, _ regular: CGFloat) -> CGFloat { (small + (regular - small) * value).rounded() }
}

extension EnvironmentValues { @Entry var room = Roominess() }

/// Large object on the left, heading and options on the right. Shared by the start page of every task.
struct StageView<Content: View>: View {
    let art: String
    let title: String
    let detail: String
    /// A column with only short text is narrower, otherwise the layout wouldn't be centered.
    var isBrief = false
    /// Room for the round button.
    var hasButton = true
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            let room = Roominess(proxy.size), glow = room(520, 700)
            HStack(spacing: room(56, 84)) {
                ArtView(name: art)
                    .shadow(color: .black.opacity(0.32), radius: 30, y: 24)
                    .frame(width: room(172, 300))
                    .background {
                        // A glow that shines through the jelly and spreads around it.
                        if let mood = LibrarySection(rawValue: art)?.mood {
                            RadialGradient(colors: [Mood.color(mood.glow).opacity(0.75), Mood.color(mood.glow).opacity(0)], center: .center, startRadius: 0, endRadius: glow / 2)
                                .frame(width: glow, height: glow).accessibilityHidden(true)
                                // The glow reaches over the left menu and would otherwise take its clicks.
                                .allowsHitTesting(false)
                        }
                    }
                VStack(alignment: .leading, spacing: room(10, 14)) {
                    Text(title).font(.system(size: room(38, 46), weight: .light)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(detail).font(.system(size: room(14, 15))).foregroundStyle(.white.opacity(0.8)).lineSpacing(room(3, 4))
                        .fixedSize(horizontal: false, vertical: true)
                    content.padding(.top, room(14, 20))
                }
                .frame(width: isBrief ? room(278, 300) : room(290, 340), alignment: .leading)
            }
            .environment(\.room, room)
            .foregroundStyle(.white)
            .padding(.bottom, hasButton ? room(96, 72) : 28)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

/// Size of a switch in a group of three.
private struct SwitchSize: ViewModifier {
    @Environment(\.room) private var room
    func body(content: Content) -> some View { content.frame(maxWidth: .infinity).frame(height: room(54, 64)) }
}

/// A column whose spacing grows with the window.
struct RoomyStack<Content: View>: View {
    let small, regular: CGFloat
    let alignment: HorizontalAlignment
    let content: Content
    @Environment(\.room) private var room

    init(_ small: CGFloat, _ regular: CGFloat, alignment: HorizontalAlignment = .leading, @ViewBuilder content: () -> Content) {
        self.small = small; self.regular = regular; self.alignment = alignment; self.content = content()
    }

    var body: some View { VStack(alignment: alignment, spacing: room(small, regular)) { content } }
}

/// An option with a small object; the selected one is glass.
struct ChoiceRow: View {
    let art: String
    let title: String
    var hint: String?
    let selected: Bool
    let action: () -> Void
    @Environment(\.room) private var room

    var body: some View {
        Button(action: action) {
            HStack(spacing: room(13, 16)) {
                ArtView(name: art).frame(width: room(27, 32), height: room(27, 32))
                Text(title).font(.system(size: room(14, 15), weight: .medium)).foregroundStyle(.white.opacity(selected ? 1 : 0.85))
                Spacer()
                if let hint { Text(hint).font(.callout).monospacedDigit().foregroundStyle(.white.opacity(selected ? 0.8 : 0.6)) }
            }
            .padding(.horizontal, 10)
            .frame(height: room(46, 54))
            .background { if selected { Color.clear.glass(12) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct HomeView: View {
    @Bindable var model: AppModel

    var body: some View {
        StageView(art: "home", title: L("New Capture"), detail: L("Choose what to capture. The screenshot is saved straight to the library.")) {
            RoomyStack(4, 8, alignment: .center) {
                ForEach(CaptureKind.shots, id: \.self) { kind in
                    ChoiceRow(art: "\(kind.rawValue)-home", title: kind.noun, hint: model.shortcut(kind).label, selected: model.homeKind == kind) { model.homeKind = kind }
                }
            }
            .padding(.leading, -10)
        }
    }
}

struct RecordingView: View {
    @Bindable var model: AppModel

    var body: some View {
        StageView(art: "recording", title: L("Record"), detail: L("Mouse movement and clicks are saved separately, so you can still adjust the zooms later.")) {
            RoomyStack(16, 24) {
                RoomyStack(4, 8, alignment: .center) {
                    ForEach([CaptureKind.area, .window, .screen], id: \.self) { kind in
                        ChoiceRow(art: "\(kind.rawValue)-recording", title: kind.noun, selected: model.recordKind == kind) { model.recordKind = kind }
                    }
                }
                .padding(.leading, -10)
                HStack(spacing: 8) {
                    source(L("Mac audio"), "speaker.wave.2.fill", off: "speaker.slash.fill", $model.recordsSystemAudio)
                    source(L("Microphone"), "mic.fill", off: "mic.slash.fill", $model.recordsMicrophone)
                    source(L("Camera"), "video.fill", off: "video.slash.fill", $model.recordsCamera)
                }
            }
        }
    }

    private func source(_ title: String, _ symbol: String, off: String, _ isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            VStack(spacing: 6) {
                Image(systemName: isOn.wrappedValue ? symbol : off).font(.system(size: 16)).frame(height: 20)
                Text(title).font(.caption)
            }
            .foregroundStyle(.white.opacity(isOn.wrappedValue ? 1 : 0.7))
            .modifier(SwitchSize())
            .background { if isOn.wrappedValue { Color.clear.glass(12, lit: true) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn.wrappedValue ? L("on") : L("off"))
        .accessibilityAddTraits(.isToggle)
    }
}

struct WebView: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        StageView(art: "web", title: "Web", detail: L("Enter an address and the whole page is captured, no scrolling needed.")) {
            RoomyStack(14, 22) {
                TextField("Website address", text: $model.webAddress, prompt: Text("example.com").foregroundStyle(.white.opacity(0.65)))
                    .textFieldStyle(.plain).font(.system(size: 15)).focused($focused)
                    .padding(.horizontal, 14).frame(height: 42)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focused ? .white.opacity(0.7) : Palette.edge))
                    .onSubmit { if !model.isLoadingWeb { model.captureWeb() } }
                    .disabled(model.isLoadingWeb)
                HStack(spacing: 8) {
                    width(L("Computer"), "desktopcomputer", 1440)
                    width("Tablet", "ipad", 820)
                    width(L("Phone"), "iphone", 390)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Whole page", isOn: $model.webOptions.wholePage)
                    Toggle("Dark mode website", isOn: $model.webOptions.dark)
                }
                .toggleStyle(.checkbox).font(.system(size: 14))
                Group {
                    if model.isLoadingWeb {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading and capturing the page…") }
                    } else if let message = model.webMessage {
                        Label(message, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.callout).accessibilityElement(children: .combine)
            }
        }
        .onAppear { focused = true }
    }

    private func width(_ title: String, _ symbol: String, _ value: Int) -> some View {
        let selected = model.webOptions.width == value
        return Button { model.webOptions.width = value } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17)).frame(height: 20)
                Text(title).font(.caption)
            }
            .foregroundStyle(.white.opacity(selected ? 1 : 0.75))
            .modifier(SwitchSize())
            .background { if selected { Color.clear.glass(12, lit: true) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Width \(value) points")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
