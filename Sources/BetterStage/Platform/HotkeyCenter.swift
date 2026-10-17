import Carbon.HIToolbox
import WorkspaceCore

/// Global hotkeys through Carbon `RegisterEventHotKey`, which needs no extra permission and
/// consumes the key event so the focused app never sees it.
@MainActor
final class HotkeyCenter {
    private var refs: [EventHotKeyRef] = []
    private var commands: [UInt32: Command] = [:]
    private var handler: EventHandlerRef?
    private var onCommand: ((Command) -> Void)?

    /// Registers bindings and returns human-readable failures (usually conflicts with other apps).
    func register(_ bindings: [HotkeyBinding], onCommand: @escaping (Command) -> Void) -> [String] {
        unregisterAll()
        self.onCommand = onCommand
        installHandlerIfNeeded()

        var failures: [String] = []
        for (offset, binding) in bindings.enumerated() {
            guard let keyCode = KeyCombo.virtualKeyCode(for: binding.combo.key) else { continue }
            let id = UInt32(offset + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, carbonModifiers(binding.combo.modifiers),
                                             EventHotKeyID(signature: OSType(0x4253_5447), id: id), // "BSTG"
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                commands[id] = binding.command
            } else {
                failures.append(tr("Shortcut \(binding.combo) could not be registered; another app may be using it",
                                   "快捷键 \(binding.combo) 注册失败，可能已被其他应用占用"))
            }
        }
        return failures
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        commands.removeAll()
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
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                if let command = center.commands[id] { center.onCommand?(command) }
            }
            return noErr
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
