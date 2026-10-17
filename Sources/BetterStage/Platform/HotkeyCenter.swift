import Carbon.HIToolbox
import WorkspaceCore

/// Global hotkeys through Carbon `RegisterEventHotKey`, which needs no extra permission and
/// consumes the key event so the focused app never sees it. Each center has its own signature,
/// so the configured hotkeys and the keys that only exist while the overview or the deck fan is
/// open never answer for each other.
@MainActor
final class HotkeyCenter {
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
    private let signature: OSType

    init(signature: OSType = OSType(0x4253_5447)) { // "BSTG"
        self.signature = signature
    }

    /// Registers bindings and returns human-readable failures (usually conflicts with other apps).
    func register(_ bindings: [HotkeyBinding], onCommand: @escaping (Command) -> Void) -> [String] {
        register(bindings.map { binding in (binding.combo, { onCommand(binding.command) }) })
    }

    @discardableResult
    func register(_ bindings: [(KeyCombo, () -> Void)]) -> [String] {
        unregisterAll()
        installHandlerIfNeeded()

        var failures: [String] = []
        for (offset, (combo, action)) in bindings.enumerated() {
            guard let keyCode = KeyCombo.virtualKeyCode(for: combo.key) else { continue }
            let id = UInt32(offset + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, carbonModifiers(combo.modifiers),
                                             EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                actions[id] = action
            } else {
                failures.append(tr("Shortcut \(combo) could not be registered; another app may be using it",
                                   "快捷键 \(combo) 注册失败，可能已被其他应用占用"))
            }
        }
        return failures
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id, signature = hotKeyID.signature
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard signature == center.signature, let action = center.actions[id] else { return false }
                action()
                return true
            }
            return handled ? noErr : OSStatus(eventNotHandledErr)
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func carbonModifiers(_ modifiers: Set<KeyModifier>) -> UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        return UInt32(flags)
    }
}
