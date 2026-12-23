import Carbon.HIToolbox

/// Globální zkratky přes Carbon; nepotřebují oprávnění ke zpřístupnění.
final class HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var references: [UInt32: EventHotKeyRef] = [:]
    private static var handlerInstalled = false

    /// - Returns: `false`, když zkratku používá macOS nebo ji nejde zaregistrovat.
    ///   Kolizi s běžnou aplikací systém nehlásí, zjistit ji proto nejde.
    static func register(id: UInt32, shortcut: Shortcut, action: @escaping () -> Void) -> Bool {
        installHandler()
        unregister(id: id)
        guard !isUsedBySystem(shortcut) else { return false }
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: 0x5A42_4552, id: id) // „ZBER“
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), shortcut.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &reference
        )
        guard status == noErr, let reference else { return false }
        references[id] = reference
        actions[id] = action
        return true
    }

    /// Zapnuté systémové zkratky, například snímky obrazovky ⇧⌘4.
    static func isUsedBySystem(_ shortcut: Shortcut) -> Bool {
        systemShortcuts().contains { $0.keyCode == shortcut.keyCode && $0.modifiers == shortcut.carbonModifiers }
    }

    static func systemShortcuts() -> [(keyCode: Int, modifiers: UInt32)] {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let mask = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        return entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return (code, UInt32(truncatingIfNeeded: modifiers) & mask)
        }
    }

    static func unregister(id: UInt32) {
        if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
        actions[id] = nil
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = id.id
            // Carbon volá obsluhu na hlavním vlákně.
            MainActor.assumeIsolated { HotKeys.actions[key]?() }
            return noErr
        }, 1, &type, nil, nil)
    }
}
