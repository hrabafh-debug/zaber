import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    let recorder: ShortcutRecorder

    var body: some View {
        Form {
            Section("Zkratky") {
                ForEach(CaptureKind.allCases, id: \.self) { kind in
                    LabeledContent(kind.title) {
                        let active = recorder.recording == kind
                        Button { active ? recorder.stop() : recorder.start(kind) } label: {
                            Text(active ? "Stiskněte zkratku" : model.shortcut(kind).label).monospacedDigit().frame(minWidth: 118)
                        }
                        .accessibilityLabel("\(kind.title): \(active ? "čeká na zkratku" : model.shortcut(kind).label)")
                        .help("Kliknutím nahrajete novou zkratku, Esc nahrávání zruší")
                    }
                }
                if let message = recorder.message {
                    Label(message, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Button("Obnovit výchozí zkratky") { recorder.resetAll() }
            }
            Section {
                Toggle("Číst text ve snímcích", isOn: $model.readsText)
                Toggle("Pojmenovávat nové snímky podle obsahu", isOn: $model.namesAutomatically).disabled(!model.readsText)
                Toggle("Popisovat pomocí Apple Intelligence", isOn: $model.usesLanguageModel).disabled(!model.readsText)
            } header: {
                Text("Popis snímků")
            } footer: {
                Text(Analyzer.modelStatus.explanation + " Snímky neopouštějí tento Mac.")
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
        title = "Nastavení"
        immerse()
        isReleasedWhenClosed = false
        contentViewController = Self.hosting(SettingsView(model: model, recorder: recorder))
        setContentSize(CGSize(width: 500, height: 520))
        center()
    }

    /// Bez aktivního okna by zkratky zůstaly vypnuté.
    override func resignKey() {
        super.resignKey()
        recorder.stop()
    }
}
