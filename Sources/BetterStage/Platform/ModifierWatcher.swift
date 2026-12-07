import AppKit

@MainActor
final class ModifierWatcher {
    enum Held: Equatable { case none, option, controlOption, controlOptionWithOtherModifiers, other }
    private var monitors: [Any] = []
    private(set) var held = Held.none
    var onChange: (Held) -> Void = { _ in }
    var onKeyDown: () -> Void = {}

    func start() {
        guard monitors.isEmpty else { return }
        let handle: (NSEvent) -> Void = { [weak self] e in
            let t = e.type, f = e.modifierFlags
            MainActor.assumeIsolated { self?.handle(t, flags: f) }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handle) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { handle($0); return $0 }) { monitors.append(l) }
    }

    func stop() { monitors.forEach(NSEvent.removeMonitor); monitors.removeAll() }

    private func handle(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags) {
        if type == .keyDown { if held != .none { onKeyDown() }; return }
        let mods = flags.intersection([.command, .option, .control, .shift, .function])
        let now: Held = switch mods {
        case []: .none
        case [.option]: .option
        case [.control, .option]: .controlOption
        default: mods.contains([.control, .option]) ? .controlOptionWithOtherModifiers : .other
        }
        if now != held { held = now; onChange(now) }
    }
}
