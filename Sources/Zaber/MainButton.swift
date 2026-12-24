import SwiftUI
import ZaberCore

/// The main button of a task. The library doesn't have one.
struct MainButton: View {
    /// Distance from the bottom edge of the window.
    static let margin: CGFloat = 16
    let model: AppModel

    var body: some View {
        if model.section != .all { button.background { ButtonGlow(mood: model.section.mood) } }
    }

    @ViewBuilder private var button: some View {
        switch model.section {
        case .recording:
            RoundButton(title: model.recordingSince == nil ? L("Start") : L("Stop"), art: "button-recording") { model.capture(.recording) }
                .help("\(CaptureKind.recording.title) (\(model.shortcut(.recording).label))")
        case .web:
            RoundButton(title: model.isLoadingWeb ? L("Cancel") : L("Capture"), art: "button-web") { model.captureWeb() }
        case .home, .all:
            RoundButton(title: L("Capture"), art: "button-home") { model.capture(model.homeKind) }
                .help("\(model.homeKind.title) (\(model.shortcut(model.homeKind).label))")
        }
    }
}
