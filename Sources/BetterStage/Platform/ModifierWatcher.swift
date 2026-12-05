import AppKit

/// Follows the modifier keys held anywhere, for the hold-to-see gestures: ⌥ alone for the
/// overview, ⌃⌥ for the deck fan. Global monitors only observe; the keys still reach the
/// focused app, and anything typed meanwhile (⌥E for an accent, say) cancels a pending hold.
@MainActor
final class ModifierWatcher {
    enum Held: Equatable {
        case none
        case option
        case controlOption
        case controlOptionWithOtherModifiers
        /// Any combination without the full deck chord.
        case other
    }

    private var monitors: [Any] = []
    private(set) var held = Held.none
    var onChange: (Held) -> Void = { _ in }
    /// A key was typed while modifiers were held.
    var onKeyDown: () -> Void = {}

    func start() {
        guard monitors.isEmpty else { return }
        let handle: (NSEvent) -> Void = { [weak self] event in
            let type = event.type
            let flags = event.modifierFlags
            MainActor.assumeIsolated { self?.handle(type, flags: flags) }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handle) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { event in
            handle(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handle(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags) {
        if type == .keyDown {
            if held != .none { onKeyDown() }
            return
        }
        let mods = flags.intersection([.command, .option, .control, .shift, .function])
        let now: Held
        switch mods {
        case []: now = .none
        case [.option]: now = .option
        case [.control, .option]: now = .controlOption
        default: now = mods.contains([.control, .option]) ? .controlOptionWithOtherModifiers : .other
        }
        guard now != held else { return }
        held = now
        onChange(now)
    }
}
