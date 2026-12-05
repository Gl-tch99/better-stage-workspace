import Carbon.HIToolbox
import WorkspaceCore

/// Global hotkeys through Carbon `RegisterEventHotKey`, which needs no extra permission and
/// consumes the key event so the focused app never sees it. A separate signature identifies
/// the overview’s temporary shortcuts.
@MainActor
final class HotkeyCenter {
    private var registrations: [KeyCombo: (ref: EventHotKeyRef, id: UInt32)] = [:]
    private var nextID: UInt32 = 0
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
    private let signature: OSType

    init(signature: OSType = OSType(0x4253_5447)) { // "BSTG"
        self.signature = signature
    }

    /// Keep each chord registered once, even when its action changes while the deck is open.
    @discardableResult
    func register(_ bindings: [KeyCombo: () -> Void]) -> [String] {
        for (combo, entry) in registrations where bindings[combo] == nil {
            UnregisterEventHotKey(entry.ref)
            registrations[combo] = nil
            actions[entry.id] = nil
        }
        installHandlerIfNeeded()

        var failures: [String] = []
        for (combo, action) in bindings {
            if let existing = registrations[combo] {
                actions[existing.id] = action
                continue
            }
            guard let keyCode = KeyCombo.virtualKeyCode(for: combo.key) else { continue }
            nextID &+= 1
            let id = nextID
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, carbonModifiers(combo.modifiers),
                                             EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registrations[combo] = (ref, id)
                actions[id] = action
            } else {
                failures.append(tr("Could not register shortcut \(combo) (may be in use by another app)",
                                   "快捷键 \(combo) 注册失败，可能已被其他 App 占用"))
            }
        }
        return failures
    }

    func unregisterAll() {
        registrations.values.forEach { UnregisterEventHotKey($0.ref) }
        registrations.removeAll()
        actions.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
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
