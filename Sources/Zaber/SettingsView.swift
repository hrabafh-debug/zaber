import AppKit
import SwiftUI
import ZaberCore

struct SettingsView: View {
    @Bindable var model: AppModel
    let recorder: ShortcutRecorder

    var body: some View {
        Form {
            Section("Shortcuts") {
                ForEach(CaptureKind.allCases, id: \.self) { kind in
                    LabeledContent(kind.title) {
                        let active = recorder.recording == kind
                        Button { active ? recorder.stop() : recorder.start(kind) } label: {
                            Text(active ? L("Press a shortcut") : model.shortcut(kind).label).monospacedDigit().frame(minWidth: 118)
                        }
                        .accessibilityLabel("\(kind.title): \(active ? L("waiting for a shortcut") : model.shortcut(kind).label)")
                        .help("Click to record a new shortcut, Esc cancels recording")
                    }
                }
                if let message = recorder.message {
                    Label(message, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Button("Restore Default Shortcuts") { recorder.resetAll() }
            }
            Section {
                Toggle("Read text in screenshots", isOn: $model.readsText)
                Toggle("Name new screenshots by their content", isOn: $model.namesAutomatically).disabled(!model.readsText)
                Toggle("Describe using Apple Intelligence", isOn: $model.usesLanguageModel).disabled(!model.readsText)
            } header: {
                Text("Screenshot descriptions")
            } footer: {
                Text(Analyzer.modelStatus.explanation + L(" Screenshots never leave this Mac."))
                    .font(.callout).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { Atmosphere() }
        .tint(Palette.action)
    }
}

final class SettingsWindow: NSWindow {
    private let recorder: ShortcutRecorder

    init(model: AppModel) {
        recorder = ShortcutRecorder(model: model)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 500, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = L("Settings")
        immerse()
        isReleasedWhenClosed = false
        contentViewController = Self.hosting(SettingsView(model: model, recorder: recorder))
        setContentSize(CGSize(width: 500, height: 520))
        center()
    }

    /// Without an active window the shortcuts would stay disabled.
    override func resignKey() {
        super.resignKey()
        recorder.stop()
    }
}
