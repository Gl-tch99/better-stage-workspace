import AppKit
@preconcurrency import ApplicationServices
import WorkspaceCore

final class WindowPlacer: @unchecked Sendable {
    enum Action: Sendable { case show(CGRect), park(CGPoint) }
    struct Operation: @unchecked Sendable { let id: WindowID, pid: pid_t, element: AXUIElement, action: Action }
    struct Focus: @unchecked Sendable { let app: AXUIElement, window: AXUIElement }
    private struct Stamped: @unchecked Sendable { let operation: Operation, serial: UInt64 }

    struct EnhancedUICache {
        static let falseTTL: Duration = .seconds(30)
        private var falseEntries: [pid_t: ContinuousClock.Instant] = [:]
        func cachedDecision(for pid: pid_t, now: ContinuousClock.Instant = .now) -> Bool? {
            falseEntries[pid].flatMap { $0.duration(to: now) < Self.falseTTL ? false : nil }
        }
        mutating func record(pid: pid_t, enabled: Bool, now: ContinuousClock.Instant = .now) { falseEntries[pid] = enabled ? nil : now }
        mutating func forget(pid: pid_t) { falseEntries[pid] = nil }
    }

    private let queue = DispatchQueue(label: "dev.betterstage.placer", qos: .userInteractive)
    private let titleQueue = DispatchQueue(label: "dev.betterstage.placer.titles", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var newest: [WindowID: UInt64] = [:], serial: UInt64 = 0, generation: UInt64 = 0, titleSerial: UInt64 = 0, latestTitleSerial: [WindowID: UInt64] = [:]
    private var enhancedUICache = EnhancedUICache()

    var readFrame: @Sendable (AXUIElement) -> CGRect? = { $0.frame }
    var readTitle: @Sendable (AXUIElement) -> String? = { $0.title }
    var readEnhancedUI: @Sendable (pid_t, AXUIElement) -> Bool? = { _, app in app.bool(WindowPlacer.enhancedUserInterface) }
    var writeEnhancedUI: @Sendable (pid_t, AXUIElement, Bool) -> Void = { _, app, v in app.setBool(WindowPlacer.enhancedUserInterface, v) }

    func apply(_ operations: [Operation], focus: Focus?, completion: (@Sendable @MainActor (_ answered: Set<WindowID>) -> Void)? = nil) {
        guard !operations.isEmpty || focus != nil else { return }
        let (stamped, gen) = lock.withLock {
            let s = operations.map { serial += 1; newest[$0.id] = serial; return Stamped(operation: $0, serial: serial) }
            return (s, generation)
        }
        queue.async {
            let rawShows = stamped.filter { if case .show = $0.operation.action { true } else { false } }
            let rawParks = stamped.filter { if case .park = $0.operation.action { true } else { false } }
            let rawParkPIDs = Set(rawParks.map(\.operation.pid)), keptSuspended = Collector<[pid_t: AXUIElement?]>([:])
            var answered = self.runGrouped(rawShows.filter(self.claim)) { pid in
                let app = self.suspendEnhancedAnimation(for: pid)
                if rawParkPIDs.contains(pid) { keptSuspended.update { $0[pid] = app }; return nil }
                return app
            }
            if let focus, self.lock.withLock({ self.generation == gen }) {
                focus.app.setBool(kAXFrontmostAttribute, true); focus.window.setBool(kAXMainAttribute, true); focus.window.raise()
            }
            let claimedParks = rawParks.filter(self.claim), claimedParkPIDs = Set(claimedParks.map(\.operation.pid))
            answered.formUnion(self.runGrouped(claimedParks) { keptSuspended.value[$0] ?? self.suspendEnhancedAnimation(for: $0) })
            let leftover = keptSuspended.value.compactMap { pid, app in !claimedParkPIDs.contains(pid) ? app.map { (pid, $0) } : nil }
            if !leftover.isEmpty { DispatchQueue.concurrentPerform(iterations: leftover.count) { self.writeEnhancedUI(leftover[$0].0, leftover[$0].1, true) } }
            let finalAnswered = answered
            if let completion { DispatchQueue.main.async { MainActor.assumeIsolated { completion(finalAnswered) } } }
        }
    }

    func readFrames(_ windows: [(id: WindowID, pid: pid_t, element: AXUIElement)], completion: @escaping @Sendable @MainActor ([WindowID: CGRect]) -> Void) {
        let readFrame = self.readFrame
        queue.async {
            let groups = Array(Dictionary(grouping: windows, by: \.pid).values), frames = Collector<[WindowID: CGRect]>([:])
            DispatchQueue.concurrentPerform(iterations: groups.count) { i in
                for w in groups[i] { if let f = readFrame(w.element) { frames.update { $0[w.id] = f } } }
            }
            let result = frames.value
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    func readTitles(_ windows: [(id: WindowID, pid: pid_t, element: AXUIElement)], completion: @escaping @Sendable @MainActor ([WindowID: String]) -> Void) {
        guard !windows.isEmpty else { DispatchQueue.main.async { MainActor.assumeIsolated { completion([:]) } }; return }
        let stamped: [(id: WindowID, pid: pid_t, element: AXUIElement, serial: UInt64)] = lock.withLock {
            windows.map { titleSerial += 1; latestTitleSerial[$0.id] = titleSerial; return ($0.id, $0.pid, $0.element, titleSerial) }
        }
        let readTitle = self.readTitle
        titleQueue.async {
            let groups = Array(Dictionary(grouping: stamped, by: \.pid).values)
            let fetched = Collector<[(id: WindowID, title: String?, serial: UInt64)]>([])
            DispatchQueue.concurrentPerform(iterations: groups.count) { i in
                let local = groups[i].map { ($0.id, readTitle($0.element), $0.serial) }; fetched.update { $0.append(contentsOf: local) }
            }
            let accepted: [WindowID: String] = self.lock.withLock {
                var result: [WindowID: String] = [:]
                for entry in fetched.value {
                    guard self.latestTitleSerial[entry.id] == entry.serial else { continue }
                    self.latestTitleSerial[entry.id] = nil; if let title = entry.title { result[entry.id] = title }
                }
                return result
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(accepted) } }
        }
    }

    func forget(pid: pid_t) { lock.withLock { enhancedUICache.forget(pid: pid) } }
    func forget(window id: WindowID) { lock.withLock { newest[id] = nil; latestTitleSerial[id] = nil } }
    func applyNow(_ operations: [Operation]) {
        guard !operations.isEmpty else { return }
        let s = lock.withLock {
            generation &+= 1
            newest.removeAll()
            latestTitleSerial.removeAll()
            return operations.map { serial += 1; newest[$0.id] = serial; return Stamped(operation: $0, serial: serial) }
        }
        queue.sync { _ = runGrouped(s.filter(claim)) { suspendEnhancedAnimation(for: $0) } }
    }

    /// Cancels queued work and blocks until any in-flight `apply` batch finishes restoring `AXEnhancedUserInterface`.
    func drain() {
        lock.withLock {
            generation &+= 1
            newest.removeAll()
            latestTitleSerial.removeAll()
        }
        queue.sync {}
    }

    private func stamp(_ ops: [Operation]) -> [Stamped] {
        lock.withLock { ops.map { serial += 1; newest[$0.id] = serial; return Stamped(operation: $0, serial: serial) } }
    }
    private func claim(_ s: Stamped) -> Bool {
        lock.withLock { guard newest[s.operation.id] == s.serial else { return false }; newest[s.operation.id] = nil; return true }
    }

    private func runGrouped(_ ops: [Stamped], begin: @Sendable (pid_t) -> AXUIElement?) -> Set<WindowID> {
        let groups = Array(Dictionary(grouping: ops, by: \.operation.pid).values); guard !groups.isEmpty else { return [] }
        let answered = Collector<Set<WindowID>>([])
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            let pid = groups[i][0].operation.pid, enhanced = begin(pid)
            defer { if let enhanced { self.writeEnhancedUI(pid, enhanced, true) } }
            for s in groups[i] { guard Self.perform(s.operation) else { break }; answered.update { $0.insert(s.operation.id) } }
        }
        return answered.value
    }

    private func suspendEnhancedAnimation(for pid: pid_t) -> AXUIElement? {
        let now = ContinuousClock.now; if lock.withLock({ enhancedUICache.cachedDecision(for: pid, now: now) }) == false { return nil }
        let app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app, 0.75)
        let enabled = readEnhancedUI(pid, app) == true; lock.withLock { enhancedUICache.record(pid: pid, enabled: enabled, now: now) }
        guard enabled else { return nil }; writeEnhancedUI(pid, app, false); return app
    }

    private static func perform(_ op: Operation) -> Bool {
        switch op.action {
        case .show(let frame):
            if let cur = op.element.frame {
                if cur.isAlmostEqual(to: frame, tolerance: 1) { return true }
                if abs(cur.width - frame.width) <= 1 && abs(cur.height - frame.height) <= 1 {
                    return op.element.setPosition(frame.origin) != .cannotComplete
                }
            }
            guard op.element.setSize(frame.size) != .cannotComplete, op.element.setPosition(frame.origin) != .cannotComplete else { return false }
            if let sz = op.element.size, abs(sz.width - frame.width) > 1 || abs(sz.height - frame.height) > 1 {
                return op.element.setSize(frame.size) != .cannotComplete
            }
            return true
        case .park(let origin): return op.element.setPosition(origin) != .cannotComplete
        }
    }

    private static let enhancedUserInterface = "AXEnhancedUserInterface"
}

private final class Collector<Value>: @unchecked Sendable {
    private let lock = NSLock(); private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func update(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
