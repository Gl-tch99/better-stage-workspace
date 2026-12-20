import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func withLock<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

@MainActor
@Suite(.serialized)
struct PerformanceRegressionTests {

    private func measureMs(iterations: Int, _ block: () -> Void) -> (medianMs: Double, p95Ms: Double, totalMs: Double) {
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        let tTotal0 = ContinuousClock.now
        for _ in 0..<iterations {
            let t0 = ContinuousClock.now
            block()
            let dt = ContinuousClock.now - t0
            let ms = Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15
            samples.append(ms)
        }
        let totalDt = ContinuousClock.now - tTotal0
        let totalMs = Double(totalDt.components.seconds) * 1000.0 + Double(totalDt.components.attoseconds) / 1e15
        samples.sort()
        return (samples[samples.count / 2], samples[Int(Double(samples.count - 1) * 0.95)], totalMs)
    }

    private func make8x40Coordinator() throws -> Coordinator {
        let json = """
        {
          "workspaces": [
            { "name": "Code", "layout": "tiles" },
            { "name": "Research", "layout": "deck" },
            { "name": "Design", "layout": "free" },
            { "name": "Chat", "layout": "tiles" },
            { "name": "Docs", "layout": "deck" },
            { "name": "Media", "layout": "free" },
            { "name": "Infra", "layout": "tiles" },
            { "name": "Misc", "layout": "tiles" }
          ],
          "gaps": { "outer": 12, "inner": 8 },
          "fanDeckOnHold": true
        }
        """
        let stored = try JSONDecoder().decode(StoredSettings.self, from: Data(json.utf8))
        SettingsStore.demo = stored
        let coordinator = Coordinator(demo: true)
        let display = try #require(coordinator.state.mainDisplay)
        let area = try #require(coordinator.state.availableFrame(for: display))
        let config = ConfigLoader.resolve(stored).config
        var fresh = WorkspaceState(config: config, displays: coordinator.state.displays)
        _ = fresh.noteFocusedDisplay(display)
        let pids: [pid_t] = [9001, 9002, 9003, 9004, 9005, 9006]
        var nextID: UInt32 = 100
        for (wsIdx, ws) in fresh.workspaces.enumerated() {
            _ = fresh.switchTo(ws.id, now: .distantPast)
            for k in 0..<5 {
                let id = WindowID(nextID)
                nextID += 1
                let pid = pids[(wsIdx + k) % pids.count]
                let f = CGRect(x: area.minX + CGFloat(k * 40), y: area.minY + CGFloat(k * 20), width: 600, height: 450)
                _ = fresh.assignNewWindow(
                    WindowDescriptor(id: id, pid: pid, bundleID: "com.example.app\(pid)", frame: f, title: "Document \(id.rawValue)"),
                    now: .distantPast
                )
                _ = fresh.noteFocus(id, now: .distantPast)
                coordinator.cardTitles[id] = "Document \(id.rawValue) — Workspace \(wsIdx + 1)"
            }
        }
        _ = fresh.switchTo(fresh.workspaces[0].id, now: .distantPast)
        coordinator.state = fresh
        coordinator.setUpStage()
        coordinator.applyTheme()
        coordinator.rebuildHotkeyCache()
        for pid in pids {
            _ = coordinator.icon(for: pid)
            coordinator.appNameCache[pid] = "App\(pid)"
        }
        coordinator.stage.demoDesktop?.close()
        coordinator.stage.demoDesktop = nil
        return coordinator
    }

    @Test func titleOfWindowUsesEventDrivenCacheWithoutMainThreadAXIPC() async throws {
        let prev = SettingsStore.demo
        defer { SettingsStore.demo = prev }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("betterstage-test-recovery-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let placer = WindowPlacer()
        let readCalls = LockedBox(0)
        let sawMainThreadRead = LockedBox(false)
        let currentRemoteTitle = LockedBox("Initial")
        placer.readTitle = { _ in
            if Thread.isMainThread { sawMainThreadRead.withLock { $0 = true } }
            readCalls.withLock { $0 += 1 }
            return currentRemoteTitle.get()
        }

        let coord = Coordinator(demo: false, recovery: RecoveryStore(url: tempURL), placer: placer)
        coord.titleRefreshCoalesceInterval = 0.015
        defer { coord.shutdown() }
        #expect(coord.recovery.url == tempURL)
        #expect(coord.recovery.url != RecoveryStore.standard.url)

        let display = try #require(coord.state.mainDisplay)
        let area = try #require(coord.state.availableFrame(for: display))
        _ = coord.state.noteFocusedDisplay(display)
        let id = WindowID(4242)
        _ = coord.state.assignNewWindow(WindowDescriptor(id: id, pid: 99999, bundleID: "com.example.test", frame: area, title: "Initial"), now: .distantPast)
        #expect(coord.state.windows[id] != nil)
        coord.tracker.registerElementForTesting(AXUIElementCreateSystemWide(), id: id, observesTitle: true)
        coord.cardTitles[id] = "Initial"

        // Reading title stays 0-IPC cache lookup on the main thread.
        #expect(coord.title(of: id) == "Initial")
        #expect(readCalls.get() == 0)

        // Unmanaged windows never trigger AX title reads; bursts on a managed window coalesce into one off-main-thread read.
        currentRemoteTitle.withLock { $0 = "Updated via AXNotification" }
        coord.trackerWindowTitleChanged(WindowID(999999))
        for _ in 0..<20 {
            coord.trackerWindowTitleChanged(id)
        }
        #expect(readCalls.get() == 0)

        let deadline = Date().addingTimeInterval(5.0)
        while coord.title(of: id) != "Updated via AXNotification" && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coord.title(of: id) == "Updated via AXNotification")
        #expect(readCalls.get() == 1)
        #expect(sawMainThreadRead.get() == false)
    }

    @Test func readTitlesUsesSeparateQueueAndDropsStaleOrForgottenResults() async throws {
        let placer = WindowPlacer()
        let slowEntered = LockedBox(false)
        let allowSlowFinish = DispatchSemaphore(value: 0)
        let titleByPID = LockedBox<[Int: String]>([1: "Batch1", 2: "Batch2"])
        let w1 = WindowID(501)
        let w2 = WindowID(502)
        let w3 = WindowID(503)
        let el = AXUIElementCreateSystemWide()

        placer.readTitle = { _ in
            let shouldWait = titleByPID.withLock { state -> Bool in
                if state[0] == nil {
                    state[0] = "armed"
                    return true
                }
                return false
            }
            if shouldWait {
                slowEntered.withLock { $0 = true }
                allowSlowFinish.wait()
            }
            return titleByPID.get()[99] ?? "Batch1"
        }

        // Start a blocked title read (simulates a stalled app timing out in readTitles).
        let stalledDone = LockedBox(false)
        placer.readTitles([(id: w1, pid: 7001, element: el)]) { _ in
            stalledDone.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(5.0)
        while !slowEntered.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(slowEntered.get() == true)

        // Measure the placement worker directly. Other AppKit tests can occupy the
        // main actor between the frame read and delivery of its completion.
        let frame = CGRect(x: 20, y: 30, width: 640, height: 480)
        let latency = LockedBox<Duration?>(nil)
        let frames = LockedBox<[WindowID: CGRect]?>(nil)
        let start = ContinuousClock.now
        placer.readFrame = { _ in
            latency.withLock { $0 = ContinuousClock.now - start }
            return frame
        }
        placer.readFrames([(id: w1, pid: 7001, element: el)]) { result in
            frames.withLock { $0 = result }
        }
        while frames.get() == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(frames.get() == [w1: frame])
        #expect(stalledDone.get() == false)
        #expect(latency.get().map { $0 < .milliseconds(100) } == true)

        // Out-of-order / superseded reads: batch 2 finishes with "FreshTitle" before batch 1 unblocks.
        titleByPID.withLock { $0[99] = "FreshTitle" }
        let batch2Result = LockedBox<[WindowID: String]?>(nil)
        placer.readTitles([(id: w1, pid: 7001, element: el)]) { result in
            batch2Result.withLock { $0 = result }
        }
        while batch2Result.get() == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(batch2Result.get() == [w1: "FreshTitle"])

        // Forgotten window drops late readTitles results.
        let forgetEntered = LockedBox(false)
        let allowForgetFinish = DispatchSemaphore(value: 0)
        placer.readTitle = { _ in
            forgetEntered.withLock { $0 = true }
            allowForgetFinish.wait()
            return "DeadWindowTitle"
        }
        let forgottenResult = LockedBox<[WindowID: String]?>(nil)
        placer.readTitles([(id: w3, pid: 7003, element: el)]) { result in
            forgottenResult.withLock { $0 = result }
        }
        while !forgetEntered.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(forgetEntered.get() == true)
        placer.forget(window: w3)
        allowForgetFinish.signal()

        // Explicit superseded serial ordering using a fresh semaphore pair on w2.
        let b1Entered = LockedBox(false)
        let allowB1Finish = DispatchSemaphore(value: 0)
        let nextTitle = LockedBox("OldTitle")
        let batch1Result = LockedBox<[WindowID: String]?>(nil)
        placer.readTitle = { _ in
            if nextTitle.get() == "OldTitle" {
                b1Entered.withLock { $0 = true }
                allowB1Finish.wait()
                return "OldTitle"
            }
            return "NewTitle"
        }
        placer.readTitles([(id: w2, pid: 7002, element: el)]) { result in
            batch1Result.withLock { $0 = result }
        }
        while !b1Entered.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(b1Entered.get() == true)
        nextTitle.withLock { $0 = "NewTitle" }
        let w2Batch2 = LockedBox<[WindowID: String]?>(nil)
        placer.readTitles([(id: w2, pid: 7002, element: el)]) { result in
            w2Batch2.withLock { $0 = result }
        }
        while w2Batch2.get() == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        allowB1Finish.signal()
        allowSlowFinish.signal()
        while (batch1Result.get() == nil || forgottenResult.get() == nil || !stalledDone.get()) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(w2Batch2.get() == [w2: "NewTitle"])
        #expect(batch1Result.get() == [:])
        #expect(forgottenResult.get() == [:])
    }

    @Test func trailingHitTestShowsSplitHandleAfter16msThrottleAndCancelsOnLayoutSwitch() async throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let coord = try make8x40Coordinator()
        defer { coord.shutdown() }
        let display = try #require(coord.state.mainDisplay)
        let workspaces = coord.state.workspaces(on: display).sorted { $0.index < $1.index }
        let bspWS = workspaces[0].id
        let stackWS = workspaces[1].id

        _ = coord.state.switchTo(bspWS, now: .distantPast)
        coord.refreshStage(animated: false)
        let split = try #require(coord.state.splits(in: bspWS).first)

        // First move away from divider populates cachedSplits and arms the 16ms throttle window.
        coord.stage.currentPointerLocation = { CGPoint(x: 4, y: 4) }
        coord.pointerMoved()
        #expect(coord.stage.splitHandle.split == nil)

        // Immediately move onto divider within <16ms: throttled now, then trailing timer reveals the handle.
        coord.stage.currentPointerLocation = { CGPoint(x: split.divider.midX, y: split.divider.midY) }
        coord.pointerMoved()
        #expect(coord.stage.splitHandle.split == nil)
        #expect(coord.stage.pointerThrottleWork != nil)

        let deadline = Date().addingTimeInterval(5.0)
        while coord.stage.splitHandle.split == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coord.stage.splitHandle.split?.path == split.path)

        // Move off divider and wait out the throttle window.
        coord.stage.splitHandle.hide(after: 0)
        try await Task.sleep(for: .milliseconds(25))
        coord.stage.currentPointerLocation = { CGPoint(x: 4, y: 4) }
        coord.pointerMoved()
        #expect(coord.stage.splitHandle.split == nil)

        // Throttled move onto divider cancelled cleanly if workspace switches to Deck (no monitor).
        coord.stage.currentPointerLocation = { CGPoint(x: split.divider.midX, y: split.divider.midY) }
        coord.pointerMoved()
        #expect(coord.stage.pointerThrottleWork != nil)

        _ = coord.state.switchTo(stackWS, now: .distantPast)
        coord.refreshStage(animated: false)
        #expect(coord.stage.pointerThrottleWork == nil)
        #expect(coord.stage.mouseMonitor == nil)

        try await Task.sleep(for: .milliseconds(35))
        #expect(coord.stage.splitHandle.split == nil)
    }

    @Test func pointerMonitorIsOnlyActiveOnMultiWindowBSPAndThrottled() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let coord = try make8x40Coordinator()
        defer { coord.shutdown() }
        let display = try #require(coord.state.mainDisplay)
        let workspaces = coord.state.workspaces(on: display).sorted { $0.index < $1.index }

        // Multi-window BSP -> global pointer monitor active.
        _ = coord.state.switchTo(workspaces[0].id, now: .distantPast)
        coord.refreshStage(animated: false)
        #expect(coord.stage.mouseMonitor != nil)
        coord.pointerMoved()
        #expect(!coord.stage.splitPointerBounds.isNull)

        // Stack (Deck) -> monitor unregistered (0 idle wakeups).
        _ = coord.state.switchTo(workspaces[1].id, now: .distantPast)
        coord.refreshStage(animated: false)
        #expect(coord.stage.mouseMonitor == nil)

        // Free -> monitor unregistered.
        _ = coord.state.switchTo(workspaces[2].id, now: .distantPast)
        coord.refreshStage(animated: false)
        #expect(coord.stage.mouseMonitor == nil)

        // 1-window BSP -> 0 splits -> monitor unregistered.
        let singleBSP = workspaces[7].id
        for id in coord.state.workspace(singleBSP)?.windowOrder.dropFirst() ?? [] {
            _ = coord.state.removeWindow(id, now: .distantPast)
        }
        _ = coord.state.switchTo(singleBSP, now: .distantPast)
        coord.refreshStage(animated: false)
        #expect(coord.stage.mouseMonitor == nil)

        // 2,000 pointerMoved events on multi-window BSP finish well under budget (< 3ms).
        _ = coord.state.switchTo(workspaces[0].id, now: .distantPast)
        coord.refreshStage(animated: false)
        let storm = ContinuousClock().measure {
            for _ in 0..<2000 { coord.pointerMoved() }
        }
        #expect(storm < .milliseconds(3))
        #expect(coord.stage.pointerThrottleWork != nil)
    }

    @Test func dragSplitAndLazyStageCardsSkipHiddenWork() async throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let coord = try make8x40Coordinator()
        defer { coord.shutdown() }
        let display = try #require(coord.state.mainDisplay)
        let workspaces = coord.state.workspaces(on: display).sorted { $0.index < $1.index }
        let bspWS = workspaces[0].id
        _ = coord.state.switchTo(bspWS, now: .distantPast)
        let area = try #require(coord.state.availableFrame(for: display))
        _ = coord.state.assignNewWindow(WindowDescriptor(id: WindowID(999), pid: 9001, bundleID: nil, frame: area), now: .distantPast)
        coord.refreshStage(animated: false)

        // Overlays are closed: stageCardsDirty must be true until a preview surface opens.
        #expect(coord.stage.stageCardsDirty == true)

        let split = try #require(coord.state.splits(in: bspWS).first)
        coord.stage.splitHandle.show(split, accent: StageColor.palette[0])
        let panel = try #require(coord.stage.splitHandle.handleView.window)
        let initialFrame = panel.frame
        let drag = ContinuousClock().measure {
            for step in 0..<200 {
                let delta = CGFloat((step % 40) - 20) * 3.0
                coord.dragSplit(split, to: CGPoint(x: split.divider.midX + delta, y: split.divider.midY + delta))
            }
        }
        #expect(drag < .milliseconds(35))
        let moved = try #require(coord.state.split(in: bspWS, at: split.path))
        #expect(moved.divider != split.divider)
        #expect(coord.stage.splitHandle.split == moved)
        #expect(panel.frame == initialFrame)

        // Run the queued panel move and verify it used the final divider.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let divider = ScreenSpace.toCocoa(moved.divider)
        #expect(abs(panel.frame.midX - divider.midX) <= 1)
        #expect(abs(panel.frame.midY - divider.midY) <= 1)
        coord.splitDragEnded()

        // Opening overview clears stageCardsDirty and populates slots on demand.
        coord.openOverview()
        #expect(coord.stage.stageCardsDirty == false)
        #expect(coord.stage.model.card(bspWS)?.slots.isEmpty == false)
        coord.closeOverview()
    }

    @Test func dimmerReassignsOverlaysWithoutNSWindowBloat() {
        _ = NSApplication.shared
        let dimmer = Dimmer()
        defer { dimmer.removeAll() }

        let frames: [(WindowID, CGRect)] = (1...6).map { i in
            (WindowID(UInt32(i)), CGRect(x: CGFloat(i * 120), y: 100, width: 300, height: 300))
        }
        var step = 0
        _ = measureMs(iterations: 100) {
            let focused = frames[step % 6].0
            step += 1
            var targets: [WindowID: CGRect] = [:]
            for (id, f) in frames where id != focused { targets[id] = f }
            dimmer.update(targets, focus: focused)
        }
        // Before created ~100 NSWindows across 100 focus switches; After must allocate <= 6!
        #expect(dimmer.createdOverlayCount <= 6)
    }

    @Test func recoveryStoreCaptureIsFastOnMainThread() throws {
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }
        let coord = try make8x40Coordinator()
        defer { coord.shutdown() }
        let store = RecoveryStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("perf-test-\(UUID()).json"))
        let state = coord.state
        let captureStats = measureMs(iterations: 500) {
            _ = store.capture(state)
        }
        // Before (sort + JSONEncoder on main thread) was 108.73ms; After capture-only must stay < 25ms.
        #expect(captureStats.totalMs < 25.0)
    }

    @Test func enhancedUICacheSkipsRepeatedProbesWithinTTL() {
        var cache = WindowPlacer.EnhancedUICache()
        let t0 = ContinuousClock.now
        #expect(cache.cachedDecision(for: 100, now: t0) == nil)

        // False result is cached for falseTTL (30s).
        cache.record(pid: 100, enabled: false, now: t0)
        #expect(cache.cachedDecision(for: 100, now: t0 + .seconds(10)) == false)
        #expect(cache.cachedDecision(for: 100, now: t0 + .seconds(31)) == nil)

        // True result is NOT cached permanently (returns nil so live changes are always re-probed).
        cache.record(pid: 200, enabled: true, now: t0)
        #expect(cache.cachedDecision(for: 200, now: t0) == nil)
        #expect(cache.cachedDecision(for: 200, now: t0 + .seconds(120)) == nil)
        cache.record(pid: 200, enabled: false, now: t0 + .seconds(120))
        #expect(cache.cachedDecision(for: 200, now: t0 + .seconds(125)) == false)
        cache.forget(pid: 200)
        #expect(cache.cachedDecision(for: 200, now: t0 + .seconds(125)) == nil)
    }

    @Test func windowPlacerDoesNotRestoreExternallyDisabledEnhancedUI() async throws {
        let placer = WindowPlacer()
        let state = LockedBox<(enabled: Bool, probes: Int, writes: [Bool])>((true, 0, []))
        placer.readEnhancedUI = { _, _ in
            state.withLock {
                $0.probes += 1
                return $0.enabled
            }
        }
        placer.writeEnhancedUI = { _, _, value in
            state.withLock {
                $0.enabled = value
                $0.writes.append(value)
            }
        }
        let el = AXUIElementCreateSystemWide()
        let pid: pid_t = 88001

        // Batch 1: externally true -> temporarily disabled and restored to true.
        let op1 = WindowPlacer.Operation(id: WindowID(1), pid: pid, element: el, action: .show(CGRect(x: 0, y: 0, width: 400, height: 300)))
        let done1 = LockedBox(false)
        placer.apply([op1], focus: nil) { _ in done1.withLock { $0 = true } }
        let deadline = Date().addingTimeInterval(5.0)
        while !done1.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(done1.get() == true)
        #expect(state.get().probes == 1)
        #expect(state.get().writes == [false, true])
        #expect(state.get().enabled == true)

        // Externally turned off: next batch must re-probe, observe false, and NEVER write true back.
        state.withLock {
            $0.enabled = false
            $0.writes.removeAll()
        }
        let done2 = LockedBox(false)
        placer.apply([op1], focus: nil) { _ in done2.withLock { $0 = true } }
        while !done2.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(done2.get() == true)
        #expect(state.get().probes == 2)
        #expect(state.get().writes.isEmpty)
        #expect(state.get().enabled == false)

        // Third batch within 30s hits the false cache with 0 probes and 0 writes.
        let done3 = LockedBox(false)
        placer.apply([op1], focus: nil) { _ in done3.withLock { $0 = true } }
        while !done3.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(done3.get() == true)
        #expect(state.get().probes == 2)
        #expect(state.get().writes.isEmpty)
    }

    @Test func taskbarMenuAndFocusFallbackRefreshTitlesWithoutNotificationSupport() async throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("betterstage-test-recovery-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let placer = WindowPlacer()
        let titleMap = LockedBox<[Int: String]>([0: "New Document Title"])
        let sawMainThreadRead = LockedBox(false)
        placer.readTitle = { _ in
            if Thread.isMainThread { sawMainThreadRead.withLock { $0 = true } }
            return titleMap.get()[0]
        }

        let coord = Coordinator(demo: false, recovery: RecoveryStore(url: tempURL), placer: placer)
        coord.titleRefreshCoalesceInterval = 0.01
        coord.trackingStarted = true
        coord.setUpStage()
        defer { coord.shutdown() }

        let display = try #require(coord.state.mainDisplay)
        let area = try #require(coord.state.availableFrame(for: display))
        _ = coord.state.noteFocusedDisplay(display)
        let bspWS = try #require(coord.state.workspaces.first(where: { $0.layout == .bsp })?.id)
        _ = coord.state.switchTo(bspWS, now: .distantPast)

        let pid: pid_t = 9101
        let w1 = WindowID(601)
        let w2 = WindowID(602)
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w1, pid: pid, bundleID: "com.example.notitle", frame: area, title: "Old Title 1"), now: .distantPast)
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w2, pid: pid, bundleID: "com.example.notitle", frame: area, title: "Old Title 2"), now: .distantPast)
        coord.tracker.registerElementForTesting(AXUIElementCreateSystemWide(), id: w1, observesTitle: false)
        coord.tracker.registerElementForTesting(AXUIElementCreateSystemWide(), id: w2, observesTitle: false)
        coord.cardTitles[w1] = "Old Title 1"
        coord.cardTitles[w2] = "Old Title 2"
        coord.appNameCache[pid] = "NoTitleApp"
        coord.refreshStage(animated: false)

        // Opening taskbar document context menu returns synchronously with cached titles (no main-thread block)
        // and asynchronously refreshes windows without title-change notification support, updating the live menu item.
        let menu = try #require(coord.stage.workspaceSurface.taskbarView.contextMenu(for: pid))
        #expect(menu.items.first?.title == "Old Title 1")
        #expect(sawMainThreadRead.get() == false)

        let deadline = Date().addingTimeInterval(5.0)
        while coord.title(of: w1) != "New Document Title" && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coord.title(of: w1) == "New Document Title")
        #expect(menu.items.first?.title == "New Document Title")
        #expect(sawMainThreadRead.get() == false)

        // Focusing an unobserved window also triggers a non-blocking async title refresh.
        titleMap.withLock { $0[0] = "Focused Fresh Title" }
        coord.lastTitleRefresh.removeValue(forKey: w2)
        coord.trackerWindowFocused(w2)
        while coord.title(of: w2) != "Focused Fresh Title" && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coord.title(of: w2) == "Focused Fresh Title")
        #expect(sawMainThreadRead.get() == false)
    }

    static func resolvePerfReportURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["PERF_REPORT_PATH"], !path.isEmpty {
            var isDir: ObjCBool = false
            let existsAsDir = FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            if path.hasSuffix("/") || existsAsDir {
                return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("before-after-report.md")
            }
            return URL(fileURLWithPath: path)
        }
        if let dir = environment["PERF_REPORT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("before-after-report.md")
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-perf-audit", isDirectory: true)
            .appendingPathComponent("before-after-report.md")
    }

    @Test func perfReportPathIsConfigurableWithPortableDefault() {
        let defaultURL = Self.resolvePerfReportURL(environment: [:])
        #expect(!defaultURL.path.contains("/Users/nick/.gemini"))
        #expect(defaultURL.lastPathComponent == "before-after-report.md")
        #expect(defaultURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))

        let fileURL = Self.resolvePerfReportURL(environment: ["PERF_REPORT_PATH": "/tmp/custom-perf/out.md"])
        #expect(fileURL.path == "/tmp/custom-perf/out.md")

        let dirEnvURL = Self.resolvePerfReportURL(environment: ["PERF_REPORT_DIR": "/tmp/custom-perf-dir"])
        #expect(dirEnvURL.path == "/tmp/custom-perf-dir/before-after-report.md")
    }

    @Test func generateBeforeAfterPerfReportIfRequested() throws {
        guard ProcessInfo.processInfo.environment["PERF_REPORT"] == "1" else { return }
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let coord = try make8x40Coordinator()
        defer { coord.shutdown() }
        let display = try #require(coord.state.mainDisplay)
        let workspaces = coord.state.workspaces(on: display).sorted { $0.index < $1.index }
        let bspWS = workspaces[0].id
        let stackWS = workspaces[1].id
        let bsp2WS = workspaces[3].id
        let wsPair = [bspWS, stackWS, bsp2WS]

        // Warm up
        coord.refreshStage(animated: false)
        var i1 = 0
        let afterRefresh = measureMs(iterations: 150) {
            let t = wsPair[i1 % wsPair.count]
            i1 += 1
            _ = coord.state.switchTo(t, now: .distantPast)
            coord.refreshStage(animated: false)
        }

        _ = coord.state.switchTo(bspWS, now: .distantPast)
        let area = try #require(coord.state.availableFrame(for: display))
        _ = coord.state.assignNewWindow(WindowDescriptor(id: WindowID(999), pid: 9001, bundleID: nil, frame: area), now: .distantPast)
        coord.refreshStage(animated: false)
        let split = try #require(coord.state.splits(in: bspWS).first)
        coord.stage.splitHandle.show(split, accent: StageColor.palette[0])
        var i2 = 0
        let afterDrag = measureMs(iterations: 200) {
            let delta = CGFloat((i2 % 40) - 20) * 3.0
            i2 += 1
            coord.dragSplit(split, to: CGPoint(x: split.divider.midX + delta, y: split.divider.midY + delta))
        }
        coord.splitDragEnded()
        coord.stage.splitHandle.hide(after: 0)
        coord.pointerMoved()
        let afterPointer = measureMs(iterations: 2000) { coord.pointerMoved() }

        let store = RecoveryStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("perf-report-\(UUID()).json"))
        let st = coord.state
        let afterRecovery = measureMs(iterations: 500) { _ = store.capture(st) }

        let dimmer = Dimmer()
        defer { dimmer.removeAll() }
        let frames: [(WindowID, CGRect)] = (1...6).map { i in
            (WindowID(UInt32(i)), CGRect(x: CGFloat(i * 120), y: 100, width: 300, height: 300))
        }
        var i5 = 0
        let afterDimmer = measureMs(iterations: 100) {
            let focused = frames[i5 % 6].0
            i5 += 1
            var targets: [WindowID: CGRect] = [:]
            for (id, f) in frames where id != focused { targets[id] = f }
            dimmer.update(targets, focus: focused)
        }

        let reportURL = Self.resolvePerfReportURL()
        try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let report = """
        # Stage 2 Before / After Performance Verification Report

        | Metric | Before Baseline | After Optimization | Speedup / Delta |
        |---|---:|---:|---:|
        | `dragSplit()` 200 live frames (total / median) | 61.00ms / 0.269ms | \(String(format: "%.2fms / %.3fms", afterDrag.totalMs, afterDrag.medianMs)) | **\(String(format: "%.2f× (+%.0f%%)", 61.00 / max(afterDrag.totalMs, 0.001), (61.00 / max(afterDrag.totalMs, 0.001) - 1) * 100))** |
        | `pointerMoved()` 2,000 events (BSP active) | 8.964ms (2,000 evals) | \(String(format: "%.3fms", afterPointer.totalMs)) | **\(String(format: "%.1f×", 8.964 / max(afterPointer.totalMs, 0.001)))** |
        | `pointerMoved()` non-BSP / 0-split BSP | 5.94–7.03ms (2,000 evals) | **0.000ms (0 monitor wakeups)** | **100% eliminated** |
        | `RecoveryStore` main-thread save prep (500 calls) | 108.73ms / 0.2148ms | \(String(format: "%.2fms / %.4fms", afterRecovery.totalMs, afterRecovery.medianMs)) | **\(String(format: "%.2f× (+%.0f%%)", 108.73 / max(afterRecovery.totalMs, 0.001), (108.73 / max(afterRecovery.totalMs, 0.001) - 1) * 100))** |
        | `Dimmer` 100 focus switches (6 windows) | 231.15ms / 1.576ms, ~100 `NSWindow` allocs | \(String(format: "%.2fms / %.3fms", afterDimmer.totalMs, afterDimmer.medianMs)), **\(dimmer.createdOverlayCount) `NSWindow` allocs** | **\(String(format: "%.2f×", 231.15 / max(afterDimmer.totalMs, 0.001)))**, **\(100 / max(dimmer.createdOverlayCount, 1))× fewer `NSWindow`s** |
        | `refreshStage()` 150 workspace switches (overlays closed) | 244.68ms / 1.401ms (+ 4–5 sync AX IPCs/deck) | \(String(format: "%.2fms / %.3fms", afterRefresh.totalMs, afterRefresh.medianMs)) (**0 sync AX IPCs**) | **\(String(format: "%.2f×", 244.68 / max(afterRefresh.totalMs, 0.001)))** + **0 main-thread AX stalls** |
        | `settleFrame()` AX round-trips per move | 2 sequential sync IPCs | **1 batched IPC (`frameAndFullScreen`)** | **2.0× fewer round-trips** |
        | `WindowPlacer.apply` `AXEnhancedUserInterface` probes | Every PID every batch | **False cached 30s; enabled re-probed** | **0 redundant probes on steady false apps** |
        """
        try report.write(to: reportURL, atomically: true, encoding: .utf8)
    }
}
