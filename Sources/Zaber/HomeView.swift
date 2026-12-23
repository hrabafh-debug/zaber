import SwiftUI

/// Rozměry úvodních stránek. Rostou s oknem, aby obsah nezůstal namačkaný uprostřed.
struct Roominess: Hashable {
    /// 0 v nejmenším okně, 1 ve výchozím, víc ve velkém.
    var value: CGFloat = 0

    init() {}
    init(_ size: CGSize) { value = min(max(min((size.width - 574) / 240, (size.height - 500) / 80), 0), 2.1) }

    func callAsFunction(_ small: CGFloat, _ regular: CGFloat) -> CGFloat { (small + (regular - small) * value).rounded() }
}

extension EnvironmentValues { @Entry var room = Roominess() }

/// Velký objekt vlevo, nadpis a volby vpravo. Společné pro úvod všech úkolů.
struct StageView<Content: View>: View {
    let art: String
    let title: String
    let detail: String
    /// Sloupec jen s krátkým textem je užší, jinak by sestava nebyla uprostřed.
    var isBrief = false
    /// Místo pro kulaté tlačítko.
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
                        // Záře, která prosvítá želé a rozlévá se kolem něj.
                        if let mood = LibrarySection(rawValue: art)?.mood {
                            RadialGradient(colors: [Mood.color(mood.glow).opacity(0.75), Mood.color(mood.glow).opacity(0)], center: .center, startRadius: 0, endRadius: glow / 2)
                                .frame(width: glow, height: glow).accessibilityHidden(true)
                                // Záře sahá až přes levou nabídku a jinak by jí brala kliknutí.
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

/// Rozměr přepínače v trojici.
private struct SwitchSize: ViewModifier {
    @Environment(\.room) private var room
    func body(content: Content) -> some View { content.frame(maxWidth: .infinity).frame(height: room(54, 64)) }
}

/// Sloupec, jehož mezery rostou s oknem.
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

/// Volba s malým objektem; vybraná je skleněná.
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
        StageView(art: "home", title: "Nový záběr", detail: "Vyberte, co se má vyfotit. Snímek se rovnou uloží do\u{A0}knihovny.") {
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
        StageView(art: "recording", title: "Nahrávání", detail: "Pohyb myši a\u{A0}kliknutí se ukládají zvlášť, přiblížení proto půjde upravit i\u{A0}potom.") {
            RoomyStack(16, 24) {
                RoomyStack(4, 8, alignment: .center) {
                    ForEach([CaptureKind.area, .window, .screen], id: \.self) { kind in
                        ChoiceRow(art: "\(kind.rawValue)-recording", title: kind.noun, selected: model.recordKind == kind) { model.recordKind = kind }
                    }
                }
                .padding(.leading, -10)
                HStack(spacing: 8) {
                    source("Zvuk Macu", "speaker.wave.2.fill", off: "speaker.slash.fill", $model.recordsSystemAudio)
                    source("Mikrofon", "mic.fill", off: "mic.slash.fill", $model.recordsMicrophone)
                    source("Kamera", "video.fill", off: "video.slash.fill", $model.recordsCamera)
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
        .accessibilityValue(isOn.wrappedValue ? "zapnuto" : "vypnuto")
        .accessibilityAddTraits(.isToggle)
    }
}

struct WebView: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        StageView(art: "web", title: "Web", detail: "Zadejte adresu a\u{A0}stránka se vyfotí celá, bez posouvání.") {
            RoomyStack(14, 22) {
                TextField("Adresa webu", text: $model.webAddress, prompt: Text("example.com").foregroundStyle(.white.opacity(0.65)))
                    .textFieldStyle(.plain).font(.system(size: 15)).focused($focused)
                    .padding(.horizontal, 14).frame(height: 42)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focused ? .white.opacity(0.7) : Palette.edge))
                    .onSubmit { if !model.isLoadingWeb { model.captureWeb() } }
                    .disabled(model.isLoadingWeb)
                HStack(spacing: 8) {
                    width("Počítač", "desktopcomputer", 1440)
                    width("Tablet", "ipad", 820)
                    width("Telefon", "iphone", 390)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Celá stránka", isOn: $model.webOptions.wholePage)
                    Toggle("Tmavý režim webu", isOn: $model.webOptions.dark)
                }
                .toggleStyle(.checkbox).font(.system(size: 14))
                Group {
                    if model.isLoadingWeb {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Stránka se načítá a\u{A0}fotí…") }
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
        .help("Šířka \(value) bodů")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
