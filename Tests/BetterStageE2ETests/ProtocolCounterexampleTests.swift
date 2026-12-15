import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var continuation: CheckedContinuation<Void, Never>?
    func signal() {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            if let c = continuation { continuation = nil; return c }
            signaled = true; return nil
        }
        cont?.resume()
    }
    func wait() async {
        await withCheckedContinuation { cont in
            let ready = lock.withLock { () -> Bool in
                if signaled { signaled = false; return true }
                continuation = cont; return false
            }
            if ready { cont.resume() }
        }
    }
}

@MainActor
@Suite("Protocol & UI Formal Invariant Regressions", .serialized)
struct ProtocolCounterexampleTests {

    // Z3 Counterexample #3: ShelfLayout overflows panelSize on narrow band (band.width=100, count=2, widths=[64,64]).
    @Test func z3Counterexample_compactShelfPillExceedsPanelBoundsOnNarrowBand() {
        let layout = ShelfLayout(band: CGSize(width: 100, height: 60), count: 2, compactWidths: [64, 64])
        let bounds = CGRect(origin: .zero, size: layout.panelSize)
        let r0 = layout.pillRect(slot: 0, on: 0)
        // Bug: r0.maxX > bounds.maxX because rowWidth clamps to avail (8pt) while pillRect uses raw 64pt!
        #expect(bounds.contains(r0))
    }

    // Async Model Checker Counterexample #1 (I2):
    // ['switch(2)', 'reconcileFocusNil', 'placerAck', 'finderStealsFocusOnHide', 'focusRetryFire']
    // A concurrent reconcileWindows(focus: nil) while a workspace switch is in flight destroys pendingStageFocus,
    // stranding focus on Finder!
    @Test func mcCounterexample_reconcileFocusNilWipesPendingStageFocus() async throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let placer = WindowPlacer()
        placer.readEnhancedUI = { _, _ in false }
        placer.writeEnhancedUI = { _, _, _ in }
        let coord = Coordinator(demo: true, placer: placer)
        defer { coord.shutdown() }
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])
        coord.stageHideVerifyDelay = 0.05
        coord.stageFocusRetryDelay = 0.08
        var front: pid_t? = 9101
        var activated: [pid_t] = []
        coord.hideApp = { _ in true }
        coord.unhideApp = { _ in true }
        coord.isAppHidden = { _ in false }
        coord.activateApp = { pid in activated.append(pid); front = pid }
        coord.frontmostPID = { front }
        coord.onScreenWindowsByPID = { [:] }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        _ = coord.state.switchTo(wss[0].id, now: .distantPast)
        coord.tracker.registerElementForTesting(AXUIElementCreateApplication(9101), id: WindowID(101))
        _ = coord.state.assignNewWindow(.init(id: WindowID(101), pid: 9101, bundleID: nil, frame: disp.visibleFrame), now: .distantPast)

        _ = coord.state.switchTo(wss[1].id, now: .distantPast)
        coord.tracker.registerElementForTesting(AXUIElementCreateApplication(9102), id: WindowID(102))
        _ = coord.state.assignNewWindow(.init(id: WindowID(102), pid: 9102, bundleID: nil, frame: disp.visibleFrame), now: .distantPast)

        // First switch to ws1 so pid 9102 becomes stage-hidden.
        let t1 = coord.state.switchTo(wss[0].id, now: .distantPast)
        await withCheckedContinuation { cont in coord.reconcileWindows(focus: t1.focusWindow) { cont.resume() } }
        #expect(coord.stageHiddenPIDs == [9102])
        activated.removeAll()

        // Switch to ws2 (focusing 102 / pid 9102), then an unrelated reconcileWindows(focus: nil) fires
        // (e.g. background window created/settled or stageHideVerify check), and Finder steals focus when 9101 hides.
        let t2 = coord.state.switchTo(wss[1].id, now: .distantPast)
        let done = Box(false)
        coord.reconcileWindows(focus: t2.focusWindow) { done.value = true }
        coord.reconcileWindows(focus: nil)
        // Finder steals focus when 9101 hides:
        front = 654
        coord.trackerApplication(9101, hidden: true)
        try await Task.sleep(for: .milliseconds(180))
        // Bug: reconcileWindows(focus: nil) wiped pendingStageFocus, so front remains Finder (654) instead of 9102!
        #expect(front == 9102)
    }

    // Async Counterexample #2 (I3): PlacementSupervisor.forget(_ id:) clears running[id] = nil while an async
    // placer.apply is still in flight; if the same WindowID is re-submitted before old completion returns,
    // the stale completion decrements the new placement's running count to nil prematurely!
    @Test func mcCounterexample_supervisorForgetDoesNotCorruptNewPlacementRunningCount() async throws {
        let placer = WindowPlacer()
        let entered1 = AsyncSignal()
        let gate1 = DispatchSemaphore(value: 0)
        let entered2 = AsyncSignal()
        let gate2 = DispatchSemaphore(value: 0)
        let callState = LockedCounter()
        placer.readEnhancedUI = { _, _ in
            let n = callState.next()
            if n == 1 { entered1.signal(); gate1.wait() }
            else if n == 2 { entered2.signal(); gate2.wait() }
            return true
        }
        placer.writeEnhancedUI = { _, _, _ in }
        let sup = PlacementSupervisor(placer: placer)
        let wid = WindowID(555)
        let el = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let req1 = PlacementSupervisor.Request(id: wid, pid: 1001, element: el, target: .shown(CGRect(x: 10, y: 10, width: 300, height: 300)), followup: .none)
        let req2 = PlacementSupervisor.Request(id: wid, pid: 1001, element: el, target: .shown(CGRect(x: 20, y: 20, width: 300, height: 300)), followup: .none)

        sup.apply([req1], focus: nil)
        await entered1.wait()
        #expect(sup.isPlacing(wid) == true)
        sup.forget(wid)
        #expect(sup.isPlacing(wid) == false)

        // Re-submit while req1 is blocked inside readEnhancedUI; then unblock req1 while holding req2 on gate2.
        let req2Done = Box(false)
        sup.apply([req2], focus: nil) { req2Done.value = true }
        #expect(sup.isPlacing(wid) == true)
        gate1.signal()
        await entered2.wait()
        try await Task.sleep(for: .milliseconds(50))
        defer { gate2.signal() }
        // req1 completion ran on main while req2 is still blocked on gate2 -> isPlacing(wid) MUST remain true!
        #expect(!req2Done.value)
        #expect(sup.isPlacing(wid) == true)
    }

    // Async Counterexample #3 (I5): Coordinator.start() leaks NotificationCenter & NSWorkspace observers
    // across shutdown(), and permissionTimer keeps firing if shutdown() happens before permission grant.
    @Test func mcCounterexample_coordinatorShutdownStopsAllObservers() {
        _ = NSApplication.shared
        let coord = Coordinator(demo: true)
        coord.start()
        var displaysChangedCalls = 0
        coord.onChange = { displaysChangedCalls += 1 }
        coord.shutdown()
        coord.onChange = { displaysChangedCalls += 1 }
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Bug: observer was never stored/removed in shutdown(), so displaysChangedCalls increments after shutdown()!
        #expect(displaysChangedCalls == 0)
    }
}
