import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite("Zoom protocol & surface suppression", .serialized)
struct ZoomProtocolTests {
    private func makeCoordinator(dimEnabled: Bool = false) throws -> (
        coord: Coordinator,
        ws1: WorkspaceID,
        ws2: WorkspaceID,
        area: CGRect,
        hiddenCalls: Box<[pid_t]>,
        unhiddenCalls: Box<[pid_t]>,
        activatedCalls: Box<[pid_t]>,
        frontmost: Box<pid_t?>,
        submittedOrders: Box<[[WindowID]]>
    ) {
        _ = NSApplication.shared
        let placer = WindowPlacer()
        placer.readEnhancedUI = { _, _ in false }
        placer.writeEnhancedUI = { _, _, _ in }
        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"dimInactiveWindows":\#(dimEnabled),"workspaces":[{"name":"Code","layout":"tiles"},{"name":"Web","layout":"tiles"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])

        let hiddenCalls = Box<[pid_t]>([])
        let unhiddenCalls = Box<[pid_t]>([])
        let activatedCalls = Box<[pid_t]>([])
        let frontmost = Box<pid_t?>(nil)
        let osHidden = Box<Set<pid_t>>([])
        let submittedOrders = Box<[[WindowID]]>([])
        coord.supervisor.onSubmitOrder = { ids in submittedOrders.value.append(ids) }
        coord.stageHideVerifyDelay = 0.05
        coord.stageFocusRetryDelay = 0.05
        coord.hideApp = { pid in hiddenCalls.value.append(pid); osHidden.value.insert(pid); return true }
        coord.unhideApp = { pid in unhiddenCalls.value.append(pid); osHidden.value.remove(pid); return true }
        coord.activateApp = { pid in activatedCalls.value.append(pid); frontmost.value = pid }
        coord.isAppHidden = { pid in osHidden.value.contains(pid) }
        coord.frontmostPID = { frontmost.value }
        coord.onScreenWindowsByPID = { [:] }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        let area = try #require(coord.state.availableFrame(for: disp.id))
        return (coord, wss[0].id, wss[1].id, area, hiddenCalls, unhiddenCalls, activatedCalls, frontmost, submittedOrders)
    }

    private func registerWindow(_ coord: Coordinator, id: UInt32, pid: pid_t, frame: CGRect = CGRect(x: 40, y: 60, width: 800, height: 600)) {
        let wid = WindowID(id)
        let el = AXUIElementCreateApplication(pid)
        coord.tracker.registerElementForTesting(el, id: wid)
        _ = coord.state.assignNewWindow(.init(id: wid, pid: pid, bundleID: nil, frame: frame), now: .distantPast)
    }

    private func reconcileAndWait(_ coord: Coordinator, focus: WindowID?) async {
        await withCheckedContinuation { cont in
            coord.reconcileWindows(focus: focus) { cont.resume() }
        }
    }

    @Test func samePIDZoomOutUnparksPeerBeforeShrinkingZoomedWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 101, pid: 9101)
        registerWindow(env.coord, id: 102, pid: 9101)
        _ = env.coord.state.focusWindow(WindowID(101))
        let cell101 = try #require(env.coord.state.placedFrame(of: WindowID(101)))
        let cell102 = try #require(env.coord.state.placedFrame(of: WindowID(102)))
        await reconcileAndWait(env.coord, focus: WindowID(101))

        let tIn = env.coord.state.toggleZoom(now: Date())
        await reconcileAndWait(env.coord, focus: tIn.focusWindow)
        #expect(env.hiddenCalls.value.isEmpty)
        #expect(env.coord.supervisor.target(of: WindowID(101)) == .shown(env.area))
        if case .parked = env.coord.supervisor.target(of: WindowID(102)) {} else {
            Issue.record("Expected same-PID peer 102 to park during zoom")
        }

        env.submittedOrders.value.removeAll()
        let tOut = env.coord.state.toggleZoom(now: Date())
        await reconcileAndWait(env.coord, focus: tOut.focusWindow)

        let order = try #require(env.submittedOrders.value.first)
        #expect(order == [WindowID(102), WindowID(101)], "Previously parked peer 102 must unpark before zoomed 101 shrinks")
        #expect(env.coord.supervisor.target(of: WindowID(101)) == .shown(cell101))
        #expect(env.coord.supervisor.target(of: WindowID(102)) == .shown(cell102))
    }

    @Test func crossPIDZoomInRescuesFinderFocusStealAndInstantCmdTabExitsZoom() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.unhideGraceDelay = 0.05

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 201, pid: 9201)
        registerWindow(env.coord, id: 202, pid: 9202)
        _ = env.coord.state.focusWindow(WindowID(201))
        env.frontmost.value = 9201
        await reconcileAndWait(env.coord, focus: WindowID(201))
        env.activatedCalls.value.removeAll()

        env.coord.hideApp = { pid in
            env.hiddenCalls.value.append(pid)
            env.frontmost.value = 654 // Finder steals focus on hide
            return true
        }

        let tIn = env.coord.state.toggleZoom(now: Date())
        await reconcileAndWait(env.coord, focus: tIn.focusWindow)
        #expect(env.coord.stageHiddenPIDs == [9202])
        #expect(env.coord.pendingStageFocus?.window == WindowID(201))

        env.coord.trackerApplication(9202, hidden: true)
        #expect(env.activatedCalls.value.contains(9201))
        #expect(env.frontmost.value == 9201)
        env.coord.trackerWindowFocused(WindowID(201))
        #expect(env.coord.pendingStageFocus == nil)

        // Instant Cmd+Tab back to hidden peer 9202 within 0.6s echo window clears echo and exits zoom.
        env.frontmost.value = 9202
        env.coord.trackerApplication(9202, hidden: false)
        env.coord.trackerWindowFocused(WindowID(202))
        try await Task.sleep(for: .milliseconds(80))
        #expect(!env.coord.state.isZoomed(env.ws1))
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        #expect(env.coord.state.focusedWindow == WindowID(202))
    }

    @Test func samePIDParkFailureNeverHidesZoomedAppAndRestoreAllRestoresBoth() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 401, pid: 9401)
        registerWindow(env.coord, id: 402, pid: 9401)
        registerWindow(env.coord, id: 403, pid: 9403)
        _ = env.coord.state.focusWindow(WindowID(401))
        let cell401 = try #require(env.coord.state.placedFrame(of: WindowID(401)))
        let cell402 = try #require(env.coord.state.placedFrame(of: WindowID(402)))
        await reconcileAndWait(env.coord, focus: WindowID(401))

        let tIn = env.coord.state.toggleZoom(now: Date())
        await reconcileAndWait(env.coord, focus: tIn.focusWindow)
        #expect(env.coord.stageHiddenPIDs == [9403])

        env.coord.windowFailedToPark(WindowID(402), pid: 9401)
        #expect(!env.coord.stageHiddenPIDs.contains(9401))
        #expect(!env.hiddenCalls.value.contains(9401))

        env.coord.readWindowFrame = { id, _ in
            if id == WindowID(401) { return env.area }
            if id == WindowID(402) { return CGRect(x: 1599, y: 999, width: 600, height: 400) }
            return cell401
        }
        env.coord.restoreAllWindows()

        #expect(!env.coord.state.isZoomed(env.ws1))
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        #expect(env.unhiddenCalls.value.contains(9403))
        #expect(env.coord.supervisor.target(of: WindowID(401)) == .shown(cell401))
        #expect(env.coord.supervisor.target(of: WindowID(402)) == .shown(cell402))
    }

    @Test func zoomedStateSuppressesDimmerFocusContainerAndSplitHandleMonitor() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator(dimEnabled: true)
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 501, pid: 9501)
        registerWindow(env.coord, id: 502, pid: 9502)
        _ = env.coord.state.focusWindow(WindowID(501))
        env.coord.updatePointerMonitor()
        #expect(env.coord.stage.mouseMonitor != nil)
        #expect(env.coord.resolveTileFocusFrame(in: env.ws1, display: env.coord.screens[0], useLiveWindowFrames: false) != nil)
        #expect(env.coord.state.windowsToDim(focusedWindow: WindowID(501)) == [WindowID(502)])

        _ = env.coord.state.toggleZoom(now: Date())
        env.coord.updatePointerMonitor()
        #expect(env.coord.stage.mouseMonitor == nil)
        #expect(env.coord.resolveTileFocusFrame(in: env.ws1, display: env.coord.screens[0], useLiveWindowFrames: false) == nil)
        #expect(env.coord.state.windowsToDim(focusedWindow: WindowID(501)).isEmpty)
    }

    @Test func applySettingsPreservesZoomStateAcrossConfigReload() throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 601, pid: 9601)
        registerWindow(env.coord, id: 602, pid: 9602)
        _ = env.coord.state.focusWindow(WindowID(601))
        _ = env.coord.state.toggleZoom(now: Date())
        #expect(env.coord.state.zoomedWindow(in: env.ws1) == WindowID(601))

        SettingsStore.demo = DemoContent.settings()
        env.coord.applySettings()
        #expect(env.coord.state.zoomedWindow(in: env.ws1) == WindowID(601))
        #expect(env.coord.state.isZoomed(env.ws1))
    }

    @Test func switchZoomDirectlyFromAToBStillRestoresBothOnRestoreAllWithoutTouchingUnrelatedWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        // Put unrelated never-zoomed window C (703) in ws2.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 703, pid: 9703, frame: CGRect(x: 100, y: 100, width: 600, height: 420))
        let cell703 = try #require(env.coord.state.placedFrame(of: WindowID(703)))
        await reconcileAndWait(env.coord, focus: WindowID(703))

        // Switch to ws1 with cross-PID windows A (701) and B (702).
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 701, pid: 9701)
        registerWindow(env.coord, id: 702, pid: 9702)
        _ = env.coord.state.focusWindow(WindowID(701))
        let cell701 = try #require(env.coord.state.placedFrame(of: WindowID(701)))
        let cell702 = try #require(env.coord.state.placedFrame(of: WindowID(702)))
        await reconcileAndWait(env.coord, focus: WindowID(701))

        // Zoom A -> A gets full area, B is stage-hidden.
        let zoomA = env.coord.state.toggleZoom(target: WindowID(701), now: Date())
        await reconcileAndWait(env.coord, focus: zoomA.focusWindow)
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(701)))
        #expect(env.coord.stageHiddenPIDs.contains(9702))

        // Directly switch zoom to B -> A is stage-hidden (still at area, NOT in possiblyParked!).
        let zoomB = env.coord.state.toggleZoom(target: WindowID(702), now: Date())
        await reconcileAndWait(env.coord, focus: zoomB.focusWindow)
        #expect(env.coord.stageHiddenPIDs.contains(9701))
        #expect(!env.coord.supervisor.possiblyParked.contains(WindowID(701)))
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(701)))
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(702)))

        // Simulate A and B still at zoom area, and C at a distinct non-parked frame.
        let unrelatedLiveFrame = CGRect(x: 120, y: 120, width: 610, height: 430)
        env.coord.readWindowFrame = { id, _ in
            if id == WindowID(701) || id == WindowID(702) { return env.area }
            if id == WindowID(703) { return unrelatedLiveFrame }
            return nil
        }
        env.coord.restoreAllWindows()

        #expect(env.unhiddenCalls.value.contains(9701))
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        #expect(env.coord.zoomedSizedWindowIDs.isEmpty)
        #expect(env.coord.supervisor.target(of: WindowID(701)) == .shown(cell701))
        #expect(env.coord.supervisor.target(of: WindowID(702)) == .shown(cell702))
        #expect(env.coord.supervisor.target(of: WindowID(703)) == nil)
        #expect(cell703 != unrelatedLiveFrame)
    }

    @Test func zoomingDuringActiveSplitDragCancelsDragAndProtectsBSPRatio() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 801, pid: 9801)
        registerWindow(env.coord, id: 802, pid: 9802)
        _ = env.coord.state.focusWindow(WindowID(801))
        let cell801 = try #require(env.coord.state.placedFrame(of: WindowID(801)))
        let cell802 = try #require(env.coord.state.placedFrame(of: WindowID(802)))
        let split = try #require(env.coord.state.splits(in: env.ws1).first)
        let treeBefore = try #require(env.coord.state.workspace(env.ws1)?.tree)

        // Start an active split handle drag via mouseDown on the handle view.
        env.coord.updatePointerMonitor()
        env.coord.stage.splitHandle.show(split, accent: StageColor.palette[0])
        env.coord.cachedSplits = (env.ws1, [split])
        env.coord.splitBaseline = treeBefore
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil,
                                                   eventNumber: 0, clickCount: 1, pressure: 1))
        env.coord.stage.splitHandle.handleView.mouseDown(with: down)
        #expect(env.coord.stage.splitHandle.isDragging)

        // Trigger toggleZoom while drag is active.
        env.coord.perform(.toggleZoom)
        #expect(env.coord.state.isZoomed(env.ws1))
        #expect(!env.coord.stage.splitHandle.isDragging)
        #expect(env.coord.stage.splitHandle.split == nil)
        #expect(env.coord.splitBaseline == nil)
        #expect(env.coord.cachedSplits == nil)

        // Stale dragSplit & splitDragEnded while zoomed must NOT change the BSP ratio (e.g. to ~0.189).
        let stalePoint = CGPoint(x: split.frame.minX + split.frame.width * 0.189, y: split.divider.midY)
        env.coord.dragSplit(split, to: stalePoint)
        env.coord.splitDragEnded()
        #expect(env.coord.state.workspace(env.ws1)?.tree == treeBefore)

        // Unzoom restores exact pre-zoom frames.
        env.coord.perform(.toggleZoom)
        #expect(!env.coord.state.isZoomed(env.ws1))
        #expect(env.coord.state.workspace(env.ws1)?.tree == treeBefore)
        #expect(env.coord.state.placedFrame(of: WindowID(801)) == cell801)
        #expect(env.coord.state.placedFrame(of: WindowID(802)) == cell802)
    }

    @Test func judgeBatchSettlesMultipleWindowsWithSingleCallbackAndClearsPerWindowChecks() {
        let placer = WindowPlacer()
        placer.readEnhancedUI = { _, _ in false }
        placer.writeEnhancedUI = { _, _, _ in }
        let supervisor = PlacementSupervisor(placer: placer)
        let settledCount = Box<Int>(0)
        supervisor.onSettled = { settledCount.value += 1 }

        let c1 = CGRect(x: 14, y: 44, width: 780, height: 1320)
        let c2 = CGRect(x: 802, y: 44, width: 780, height: 1320)
        let w1 = WindowID(901), w2 = WindowID(902)
        let el = AXUIElementCreateApplication(9901)
        let t1 = supervisor.seedEpisodeForTest(.init(id: w1, pid: 9901, element: el, target: .shown(c1), followup: .check))
        let t2 = supervisor.seedEpisodeForTest(.init(id: w2, pid: 9901, element: el, target: .shown(c2), followup: .check))
        #expect(supervisor.isChecking(w1) && supervisor.isChecking(w2))

        supervisor.judgeBatch([w1: t1, w2: t2], frames: [w1: c1, w2: c2])
        #expect(settledCount.value == 1)
        #expect(!supervisor.isPlacing(w1) && !supervisor.isChecking(w1))
        #expect(!supervisor.isPlacing(w2) && !supervisor.isChecking(w2))
    }

    @Test func inFlightUnzoomWithRedundantReconcileStillRestoresOnRestoreAll() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 711, pid: 9711)
        registerWindow(env.coord, id: 712, pid: 9712)
        _ = env.coord.state.focusWindow(WindowID(711))
        let originalA = try #require(env.coord.state.placedFrame(of: WindowID(711)))
        await reconcileAndWait(env.coord, focus: WindowID(711))

        let zoomA = env.coord.state.toggleZoom(target: WindowID(711), now: Date())
        await reconcileAndWait(env.coord, focus: zoomA.focusWindow)
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(711)))

        // Unzoom A, then issue two synchronous reconciles without awaiting.
        let restore = env.coord.state.toggleZoom(now: Date())
        env.coord.reconcileWindows(focus: restore.focusWindow)
        env.coord.reconcileWindows(focus: nil)
        #expect(env.coord.supervisor.isPlacing(WindowID(711)))
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(711)))

        env.coord.readWindowFrame = { id, _ in
            id == WindowID(711) ? env.area : nil
        }
        env.coord.restoreAllWindows()

        #expect(env.coord.supervisor.target(of: WindowID(711)) == .shown(originalA))
        #expect(env.coord.zoomedSizedWindowIDs.isEmpty)

        // Verify onShownAnswered clears marker only for matching non-zoom .shown frames (not stale zoom frames).
        let zoomA2 = env.coord.state.toggleZoom(target: WindowID(711), now: Date())
        await reconcileAndWait(env.coord, focus: zoomA2.focusWindow)
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(711)))
        _ = env.coord.state.toggleZoom(now: Date())
        // Stale zoom-sized callback must not clear the marker.
        env.coord.supervisor.onShownAnswered?(WindowID(711), env.area)
        #expect(env.coord.zoomedSizedWindowIDs.contains(WindowID(711)))
        // Answered non-zoom .shown frame matching the restored BSP cell clears the marker.
        env.coord.supervisor.onShownAnswered?(WindowID(711), originalA)
        #expect(!env.coord.zoomedSizedWindowIDs.contains(WindowID(711)))
    }
}
