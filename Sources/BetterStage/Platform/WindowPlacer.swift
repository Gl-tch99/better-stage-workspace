import AppKit
import ApplicationServices
import WorkspaceCore

/// Applies window moves off the main thread so slow Accessibility round-trips never stall
/// strip animations. Operations for different apps run in parallel; operations for the same
/// app run in order, because each app serves AX requests on its own main thread.
final class WindowPlacer: @unchecked Sendable {
    enum Action {
        case show(CGRect)
        case park(CGPoint)
    }

    struct Operation {
        let id: WindowID
        let pid: pid_t
        let element: AXUIElement
        let action: Action
    }

    struct Focus {
        let app: AXUIElement
        let window: AXUIElement
    }

    private let queue = DispatchQueue(label: "dev.betterstage.placer", qos: .userInteractive)

    /// Shows first so the new workspace appears immediately, then focuses, then parks the rest.
    func apply(_ operations: [Operation], focus: Focus?, completion: (@MainActor () -> Void)? = nil) {
        guard !operations.isEmpty || focus != nil else { return }
        queue.async {
            let shows = operations.filter { if case .show = $0.action { true } else { false } }
            let parks = operations.filter { if case .park = $0.action { true } else { false } }
            Self.runGrouped(shows)
            if let focus {
                focus.app.setBool(kAXFrontmostAttribute, true)
                focus.window.setBool(kAXMainAttribute, true)
                focus.window.raise()
            }
            Self.runGrouped(parks)
            if let completion { DispatchQueue.main.async { MainActor.assumeIsolated(completion) } }
        }
    }

    /// Synchronous variant used while quitting.
    func applyNow(_ operations: [Operation]) {
        queue.sync { Self.runGrouped(operations) }
    }

    private static func runGrouped(_ operations: [Operation]) {
        let groups = Dictionary(grouping: operations, by: \.pid).map(\.value)
        guard !groups.isEmpty else { return }
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            for op in groups[i] { perform(op) }
        }
    }

    private static func perform(_ op: Operation) {
        switch op.action {
        case .show(let frame):
            // Size, position, size: apps clamp sizes against the screen they are currently on.
            op.element.setSize(frame.size)
            op.element.setPosition(frame.origin)
            if let size = op.element.size, abs(size.width - frame.width) > 1 || abs(size.height - frame.height) > 1 {
                op.element.setSize(frame.size)
            }
        case .park(let origin):
            op.element.setPosition(origin)
        }
    }
}
