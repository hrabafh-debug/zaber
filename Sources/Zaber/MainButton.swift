import SwiftUI

/// Hlavní tlačítko úkolu. Knihovna ho nemá.
struct MainButton: View {
    /// Odstup od spodní hrany okna.
    static let margin: CGFloat = 16
    let model: AppModel

    var body: some View {
        if model.section != .all { button.background { ButtonGlow(mood: model.section.mood) } }
    }

    @ViewBuilder private var button: some View {
        switch model.section {
        case .recording:
            RoundButton(title: model.recordingSince == nil ? "Nahrát" : "Ukončit", art: "button-recording") { model.capture(.recording) }
                .help("\(CaptureKind.recording.title) (\(model.shortcut(.recording).label))")
        case .web:
            RoundButton(title: model.isLoadingWeb ? "Zrušit" : "Vyfotit", art: "button-web") { model.captureWeb() }
        case .home, .all:
            RoundButton(title: "Vyfotit", art: "button-home") { model.capture(model.homeKind) }
                .help("\(model.homeKind.title) (\(model.shortcut(model.homeKind).label))")
        }
    }
}
