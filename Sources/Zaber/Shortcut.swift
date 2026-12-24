import AppKit
import Carbon.HIToolbox
import Observation
import ZaberCore

enum CaptureKind: String, CaseIterable, Codable {
    case area, window, screen, scroll, recording

    static let shots: [CaptureKind] = [.area, .window, .screen, .scroll]

    var title: String {
        switch self {
        case .area: L("Capture Area")
        case .window: L("Capture Window")
        case .screen: L("Capture Screen")
        case .scroll: L("Capture Long Page")
        case .recording: L("Start or Stop Recording")
        }
    }

    var noun: String {
        switch self {
        case .area: L("Part of the screen")
        case .window: L("One window")
        case .screen: L("Entire screen")
        case .scroll: L("Long page")
        case .recording: L("Recording")
        }
    }

    var defaultShortcut: Shortcut {
        let (code, key) = switch self {
        case .area: (kVK_ANSI_1, "1")
        case .window: (kVK_ANSI_2, "2")
        case .screen: (kVK_ANSI_3, "3")
        case .scroll: (kVK_ANSI_4, "4")
        case .recording: (kVK_ANSI_5, "5")
        }
        return Shortcut(keyCode: code, flags: [.control, .option], key: key)
    }
}

struct Shortcut: Codable, Hashable {
    let keyCode: Int
    let modifiers: UInt
    let key: String

    init(keyCode: Int, flags: NSEvent.ModifierFlags, key: String) {
        self.keyCode = keyCode
        modifiers = flags.intersection([.control, .option, .shift, .command]).rawValue
        self.key = key
    }

    /// `nil` for keys that can't be named readably.
    init?(event: NSEvent) {
        // On a Czech keyboard the top row gives accented letters, but the shortcut reads as a digit.
        let digits = [kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5",
                      kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9", kVK_ANSI_0: "0"]
        let code = Int(event.keyCode)
        let key = digits[code] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        guard key.count == 1, let scalar = key.unicodeScalars.first,
              CharacterSet.alphanumerics.union(.punctuationCharacters).union(.symbols).contains(scalar) else { return nil }
        self.init(keyCode: code, flags: event.modifierFlags, key: key)
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var label: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
    }

    var carbonModifiers: UInt32 {
        var value = 0
        if flags.contains(.control) { value |= controlKey }
        if flags.contains(.option) { value |= optionKey }
        if flags.contains(.shift) { value |= shiftKey }
        if flags.contains(.command) { value |= cmdKey }
        return UInt32(value)
    }

    /// A global shortcut must not take over typing or common app commands like ⌘C.
    var isAllowed: Bool {
        flags.contains(.control) || (flags.contains(.command) && !flags.isDisjoint(with: [.option, .shift]))
    }
}

/// Recording a new shortcut in Settings.
@Observable
final class ShortcutRecorder {
    private let model: AppModel
    private(set) var recording: CaptureKind?
    private(set) var message: String?
    @ObservationIgnored private var monitor: Any?

    init(model: AppModel) { self.model = model }

    func start(_ kind: CaptureKind) {
        stop()
        recording = kind
        message = nil
        // Otherwise the app's own shortcuts would trigger instead of being recorded.
        model.suspendHotKeys(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, recording != nil else { return event }
            handle(event)
            return nil
        }
    }

    func stop() {
        guard recording != nil else { return }
        recording = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        model.suspendHotKeys(false)
    }

    func handle(_ event: NSEvent) {
        guard let kind = recording else { return }
        if event.keyCode == kVK_Escape { return stop() }
        guard let shortcut = Shortcut(event: event), shortcut.isAllowed else {
            message = L("Use a letter or digit with the ⌃ key, or ⌘ together with ⌥ or ⇧.")
            return
        }
        stop()
        message = model.setShortcut(shortcut, for: kind)
    }

    func resetAll() {
        stop()
        message = model.resetShortcuts()
    }
}
