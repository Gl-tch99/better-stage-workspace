import AppKit
import ApplicationServices
import WorkspaceCore

/// Applies window moves off the main thread so slow Accessibility round-trips never stall
/// strip animations. Operations for different apps run in parallel; operations for the same
/// app run in order, because each app serves AX requests on its own main thread.
///
/// Like AeroSpace's per-window frame jobs, an operation is dropped when a newer one for the same
/// window was submitted before it ran, so a burst of layout changes only applies the last frame.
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

    private struct Stamped {
        let operation: Operation
        let serial: UInt64
    }

    private let queue = DispatchQueue(label: "dev.betterstage.placer", qos: .userInteractive)
    private let lock = NSLock()
    /// Serial of the newest operation submitted per window that has not run yet; guarded by `lock`.
    private var newest: [WindowID: UInt64] = [:]
    private var serial: UInt64 = 0

    /// Shows first so the new workspace appears immediately, then focuses, then parks the rest.
    /// `completion` receives the windows whose app answered their operation in time.
    func apply(_ operations: [Operation], focus: Focus?,
               completion: (@MainActor (_ answered: Set<WindowID>) -> Void)? = nil) {
        guard !operations.isEmpty || focus != nil else { return }
        let stamped = stamp(operations)
        queue.async {
            let rawShows = stamped.filter { if case .show = $0.operation.action { true } else { false } }
            let rawParks = stamped.filter { if case .park = $0.operation.action { true } else { false } }
            let claimedShows = rawShows.filter(self.claim)
            let rawParkPIDs = Set(rawParks.map(\.operation.pid))
            let keptSuspended = Collector<[pid_t: AXUIElement?]>([:])

            var answered = self.runGrouped(claimedShows) { pid in
                let app = self.suspendEnhancedAnimation(for: pid)
                if rawParkPIDs.contains(pid) {
                    keptSuspended.update { $0[pid] = app }
                    return nil
                }
                return app
            }
            if let focus {
                focus.app.setBool(kAXFrontmostAttribute, true)
                focus.window.setBool(kAXMainAttribute, true)
                focus.window.raise()
            }
            let claimedParks = rawParks.filter(self.claim)
            let claimedParkPIDs = Set(claimedParks.map(\.operation.pid))
            answered.formUnion(self.runGrouped(claimedParks) { pid in
                if let cached = keptSuspended.value[pid] { return cached }
                return self.suspendEnhancedAnimation(for: pid)
            })
            let leftover = keptSuspended.value.compactMap { pid, app in
                claimedParkPIDs.contains(pid) ? nil : app
            }
            if !leftover.isEmpty { self.restoreEnhancedAnimations(leftover) }
            if let completion { DispatchQueue.main.async { MainActor.assumeIsolated { completion(answered) } } }
        }
    }

    /// Reads frames after every operation submitted before has run; unreadable windows are absent.
    func readFrames(_ windows: [(id: WindowID, pid: pid_t, element: AXUIElement)],
                    completion: @escaping @MainActor ([WindowID: CGRect]) -> Void) {
        queue.async {
            let groups = Array(Dictionary(grouping: windows, by: \.pid).values)
            let frames = Collector<[WindowID: CGRect]>([:])
            DispatchQueue.concurrentPerform(iterations: groups.count) { i in
                for window in groups[i] {
                    guard let frame = window.element.frame else { continue }
                    frames.update { $0[window.id] = frame }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(frames.value) } }
        }
    }

    /// Synchronous variant used while quitting.
    func applyNow(_ operations: [Operation]) {
        let stamped = stamp(operations)
        queue.sync {
            let claimed = stamped.filter(claim)
            _ = runGrouped(claimed) { suspendEnhancedAnimation(for: $0) }
        }
    }

    private func stamp(_ operations: [Operation]) -> [Stamped] {
        lock.withLock {
            operations.map { operation in
                serial += 1
                newest[operation.id] = serial
                return Stamped(operation: operation, serial: serial)
            }
        }
    }

    /// True for the newest operation of its window; that window's entry is cleared as it runs.
    private func claim(_ stamped: Stamped) -> Bool {
        lock.withLock {
            guard newest[stamped.operation.id] == stamped.serial else { return false }
            newest[stamped.operation.id] = nil
            return true
        }
    }

    /// Returns the windows whose app answered.
    private func runGrouped(_ operations: [Stamped], begin: (pid_t) -> AXUIElement?) -> Set<WindowID> {
        let groups = Array(Dictionary(grouping: operations, by: \.operation.pid).values)
        guard !groups.isEmpty else { return [] }
        let answered = Collector<Set<WindowID>>([])
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            let pid = groups[i][0].operation.pid
            let enhanced = begin(pid)
            defer {
                if let enhanced { enhanced.setBool(Self.enhancedUserInterface, true) }
            }
            for stamped in groups[i] {
                // A timeout means the app is busy: its other windows would only time out too.
                guard Self.perform(stamped.operation) else { break }
                answered.update { $0.insert(stamped.operation.id) }
            }
        }
        return answered.value
    }

    private func suspendEnhancedAnimation(for pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.75)
        guard app.bool(Self.enhancedUserInterface) == true else { return nil }
        app.setBool(Self.enhancedUserInterface, false)
        return app
    }

    private func restoreEnhancedAnimations(_ apps: [AXUIElement]) {
        guard !apps.isEmpty else { return }
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            apps[i].setBool(Self.enhancedUserInterface, true)
        }
    }

    /// Returns false when the app did not answer in time.
    private static func perform(_ op: Operation) -> Bool {
        switch op.action {
        case .show(let frame):
            // Already there: nothing to set and no notifications to echo back.
            if let current = op.element.frame, current.isAlmostEqual(to: frame, tolerance: 1) { return true }
            // Size, position, size: apps clamp sizes against the screen they are currently on.
            guard op.element.setSize(frame.size) != .cannotComplete,
                  op.element.setPosition(frame.origin) != .cannotComplete else { return false }
            if let size = op.element.size, abs(size.width - frame.width) > 1 || abs(size.height - frame.height) > 1 {
                return op.element.setSize(frame.size) != .cannotComplete
            }
            return true
        case .park(let origin):
            return op.element.setPosition(origin) != .cannotComplete
        }
    }

    private static let enhancedUserInterface = "AXEnhancedUserInterface"
}

/// A value filled in from concurrent iterations.
private final class Collector<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value { lock.withLock { stored } }

    func update(_ body: (inout Value) -> Void) {
        lock.withLock { body(&stored) }
    }
}
