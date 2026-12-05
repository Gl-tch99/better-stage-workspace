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

    struct EnhancedUICache {
        static let falseTTL: Duration = .seconds(30)
        private var falseEntries: [pid_t: ContinuousClock.Instant] = [:]

        func cachedDecision(for pid: pid_t, now: ContinuousClock.Instant = .now) -> Bool? {
            guard let checkedAt = falseEntries[pid] else { return nil }
            return checkedAt.duration(to: now) < Self.falseTTL ? false : nil
        }

        mutating func record(pid: pid_t, enabled: Bool, now: ContinuousClock.Instant = .now) {
            falseEntries[pid] = enabled ? nil : now
        }

        mutating func forget(pid: pid_t) {
            falseEntries[pid] = nil
        }
    }

    private let queue = DispatchQueue(label: "dev.betterstage.placer", qos: .userInteractive)
    private let titleQueue = DispatchQueue(label: "dev.betterstage.placer.titles", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    /// Serial of the newest operation submitted per window that has not run yet; guarded by `lock`.
    private var newest: [WindowID: UInt64] = [:]
    private var serial: UInt64 = 0
    /// Monotonic serial of the newest title read per window; guarded by `lock`.
    private var titleSerial: UInt64 = 0
    private var latestTitleSerial: [WindowID: UInt64] = [:]
    /// Per-PID cache of `AXEnhancedUserInterface`, guarded by `lock`.
    private var enhancedUICache = EnhancedUICache()

    var readTitle: @Sendable (AXUIElement) -> String? = { $0.title }
    var readEnhancedUI: @Sendable (pid_t, AXUIElement) -> Bool? = { _, app in app.bool(WindowPlacer.enhancedUserInterface) }
    var writeEnhancedUI: @Sendable (pid_t, AXUIElement, Bool) -> Void = { _, app, value in
        app.setBool(WindowPlacer.enhancedUserInterface, value)
    }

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
            let leftover: [(pid: pid_t, element: AXUIElement)] = keptSuspended.value.compactMap { pid, app in
                guard !claimedParkPIDs.contains(pid), let app else { return nil }
                return (pid, app)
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

    /// Reads titles off the main thread and off the placement queue so slow AX title reads never block placement.
    func readTitles(_ windows: [(id: WindowID, pid: pid_t, element: AXUIElement)],
                    completion: @escaping @MainActor ([WindowID: String]) -> Void) {
        guard !windows.isEmpty else {
            DispatchQueue.main.async { MainActor.assumeIsolated { completion([:]) } }
            return
        }
        let stamped: [(id: WindowID, pid: pid_t, element: AXUIElement, serial: UInt64)] = lock.withLock {
            windows.map { window in
                titleSerial += 1
                latestTitleSerial[window.id] = titleSerial
                return (window.id, window.pid, window.element, titleSerial)
            }
        }
        let readTitle = self.readTitle
        titleQueue.async {
            let groups = Array(Dictionary(grouping: stamped, by: \.pid).values)
            let fetched = Collector<[(id: WindowID, title: String?, serial: UInt64)]>([])
            DispatchQueue.concurrentPerform(iterations: groups.count) { i in
                var local: [(WindowID, String?, UInt64)] = []
                local.reserveCapacity(groups[i].count)
                for window in groups[i] {
                    local.append((window.id, readTitle(window.element), window.serial))
                }
                fetched.update { $0.append(contentsOf: local) }
            }
            let accepted: [WindowID: String] = self.lock.withLock {
                var result: [WindowID: String] = [:]
                for entry in fetched.value {
                    guard self.latestTitleSerial[entry.id] == entry.serial else { continue }
                    self.latestTitleSerial[entry.id] = nil
                    if let title = entry.title {
                        result[entry.id] = title
                    }
                }
                return result
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(accepted) } }
        }
    }

    func forget(pid: pid_t) {
        lock.withLock { enhancedUICache.forget(pid: pid) }
    }

    func forget(window id: WindowID) {
        lock.withLock {
            newest[id] = nil
            latestTitleSerial[id] = nil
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
                if let enhanced { self.writeEnhancedUI(pid, enhanced, true) }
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
        let now = ContinuousClock.now
        if lock.withLock({ enhancedUICache.cachedDecision(for: pid, now: now) }) == false {
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.75)
        let enabled = readEnhancedUI(pid, app) == true
        lock.withLock { enhancedUICache.record(pid: pid, enabled: enabled, now: now) }
        guard enabled else { return nil }
        writeEnhancedUI(pid, app, false)
        return app
    }

    private func restoreEnhancedAnimations(_ apps: [(pid: pid_t, element: AXUIElement)]) {
        guard !apps.isEmpty else { return }
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            self.writeEnhancedUI(apps[i].pid, apps[i].element, true)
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
