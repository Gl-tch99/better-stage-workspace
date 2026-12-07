import Carbon.HIToolbox
import WorkspaceCore

@MainActor
final class HotkeyCenter {
    private var registrations: [KeyCombo: (ref: EventHotKeyRef, id: UInt32)] = [:]
    private var nextID: UInt32 = 0
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
    private let signature: OSType

    init(signature: OSType = OSType(0x4253_5447)) { self.signature = signature }

    @discardableResult
    func register(_ bindings: [KeyCombo: () -> Void]) -> [String] {
        for (combo, entry) in registrations where bindings[combo] == nil {
            UnregisterEventHotKey(entry.ref); registrations[combo] = nil; actions[entry.id] = nil
        }
        installHandlerIfNeeded()
        var failures: [String] = []
        for (combo, action) in bindings {
            if let existing = registrations[combo] { actions[existing.id] = action; continue }
            guard let keyCode = KeyCombo.virtualKeyCode(for: combo.key) else { continue }
            nextID &+= 1
            let id = nextID
            var ref: EventHotKeyRef?
            let flags = (combo.modifiers.contains(.command) ? cmdKey : 0)
                | (combo.modifiers.contains(.option) ? optionKey : 0)
                | (combo.modifiers.contains(.control) ? controlKey : 0)
                | (combo.modifiers.contains(.shift) ? shiftKey : 0)
            if RegisterEventHotKey(keyCode, UInt32(flags), EventHotKeyID(signature: signature, id: id),
                                   GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                registrations[combo] = (ref, id); actions[id] = action
            } else {
                failures.append(tr("Could not register shortcut \(combo) (may be in use by another app)",
                                   "快捷键 \(combo) 注册失败，可能已被其他 App 占用"))
            }
        }
        return failures
    }

    func unregisterAll() {
        registrations.values.forEach { UnregisterEventHotKey($0.ref) }
        registrations.removeAll(); actions.removeAll()
        if let handler { RemoveEventHandler(handler) }; handler = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            let id = hk.id, sig = hk.signature
            return MainActor.assumeIsolated {
                guard sig == center.signature, let action = center.actions[id] else { return false }
                action(); return true
            } ? noErr : OSStatus(eventNotHandledErr)
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
