import AppKit
import Carbon.HIToolbox
import Observation

enum CaptureKind: String, CaseIterable, Codable {
    case area, window, screen, scroll, recording

    static let shots: [CaptureKind] = [.area, .window, .screen, .scroll]

    var title: String {
        switch self {
        case .area: "Vyfotit oblast"
        case .window: "Vyfotit okno"
        case .screen: "Vyfotit obrazovku"
        case .scroll: "Vyfotit dlouhou stránku"
        case .recording: "Spustit nebo ukončit nahrávání"
        }
    }

    var noun: String {
        switch self {
        case .area: "Část obrazovky"
        case .window: "Jedno okno"
        case .screen: "Celá obrazovka"
        case .scroll: "Dlouhá stránka"
        case .recording: "Nahrávka"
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

    /// `nil` pro klávesy, které nejdou čitelně pojmenovat.
    init?(event: NSEvent) {
        // Horní řada dává na české klávesnici písmena s háčky, zkratka se ale čte jako číslice.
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

    /// Globální zkratka nesmí zabrat psaní ani běžné příkazy aplikací jako ⌘C.
    var isAllowed: Bool {
        flags.contains(.control) || (flags.contains(.command) && !flags.isDisjoint(with: [.option, .shift]))
    }
}

/// Nahrání nové zkratky v Nastavení.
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
        // Vlastní zkratky by se jinak spustily místo nahrání.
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
            message = "Použijte písmeno nebo číslici s\u{A0}klávesou ⌃, případně ⌘ spolu s\u{A0}⌥ nebo ⇧."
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
