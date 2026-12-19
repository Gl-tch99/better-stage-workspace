import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite("Menu bar popup focus and visibility guards", .serialized)
struct MenuBarPopupFocusTests {
    private func makeCoordinator() throws -> (
        coord: Coordinator,
        ws1: WorkspaceID,
        ws2: WorkspaceID,
        hiddenCalls: Box<[pid_t]>,
        unhiddenCalls: Box<[pid_t]>,
        activatedCalls: Box<[pid_t]>,
        frontmost: Box<pid_t?>,
        accessoryPIDs: Box<Set<pid_t>>
    ) {
        _ = NSApplication.shared
        let placer = WindowPlacer()
        placer.readEnhancedUI = { _, _ in false }
        placer.writeEnhancedUI = { _, _, _ in }
        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        let disp = DisplayInfo(
            id: 1, name: "M",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 32, width: 1600, height: 968),
            isMain: true
        )
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])

        let hiddenCalls = Box<[pid_t]>([])
        let unhiddenCalls = Box<[pid_t]>([])
        let activatedCalls = Box<[pid_t]>([])
        let osHidden = Box<Set<pid_t>>([])
        let frontmost = Box<pid_t?>(nil)
        let accessoryPIDs = Box<Set<pid_t>>([])

        coord.unhideGraceDelay = 0.04
        coord.stageHideVerifyDelay = 0.05
        coord.stageFocusRetryDelay = 0.04
        coord.hideApp = { pid in hiddenCalls.value.append(pid); osHidden.value.insert(pid); return true }
        coord.unhideApp = { pid in unhiddenCalls.value.append(pid); osHidden.value.remove(pid); return true }
        coord.activateApp = { pid in activatedCalls.value.append(pid) }
        coord.isAppHidden = { pid in osHidden.value.contains(pid) }
        coord.frontmostPID = { frontmost.value }
        coord.isAccessoryApp = { pid in accessoryPIDs.value.contains(pid) }
        coord.onScreenWindowsByPID = { [:] }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        return (coord, wss[0].id, wss[1].id, hiddenCalls, unhiddenCalls, activatedCalls, frontmost, accessoryPIDs)
    }

    private func registerWindow(_ coord: Coordinator, id: UInt32, pid: pid_t) {
        let wid = WindowID(id)
        let el = AXUIElementCreateApplication(pid)
        coord.tracker.registerElementForTesting(el, id: wid)
        _ = coord.state.assignNewWindow(
            .init(id: wid, pid: pid, bundleID: nil, frame: CGRect(x: 40, y: 60, width: 800, height: 600)),
            now: .distantPast
        )
    }

    private func reconcileAndWait(_ coord: Coordinator, focus: WindowID? = nil) async {
        await withCheckedContinuation { cont in
            coord.reconcileWindows(focus: focus) { cont.resume() }
        }
    }

    @Test func clickingMenuBarOfStageHiddenAppKeepsAppUnhiddenUntilFocusLeavesPopup() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1101, pid: 8101)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1102, pid: 8102)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [8101])
        #expect(env.hiddenCalls.value == [8101])

        // User clicks 8101's menu bar icon while on ws2: 8101 unhides and shows its popup,
        // so focus leaves ws2's managed window (8102) and frontmost becomes 8101.
        env.frontmost.value = 8101
        env.coord.trackerApplication(8101, hidden: false)
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: 8101)

        // Wait past unhideGraceDelay: deferredUnhideChecks must NOT re-hide 8101 while popup is active;
        // instead its off-stage managed window falls back to .parked and 8101 stays deferred.
        try await Task.sleep(for: .milliseconds(90))
        #expect(env.hiddenCalls.value == [8101])
        #expect(env.coord.stageHideDeferredPIDs.contains(8101))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.activatedCalls.value.isEmpty)
        if case .parked = env.coord.supervisor.target(of: WindowID(1101)) {
            // expected
        } else {
            Issue.record("Expected off-stage window 1101 to be parked while 8101 menu bar popup is open")
        }

        // Also stays unhidden if dialogOwnerPID clears (e.g. popup closed only when focus returns to ws2).
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(env.hiddenCalls.value == [8101])

        // Once user returns focus to ws2's window 1102, 8101 is stage-hidden again cleanly without stealing focus.
        env.frontmost.value = 8102
        env.coord.observedFocus = WindowID(1102)
        env.coord.trackerWindowFocused(WindowID(1102))
        try await Task.sleep(for: .milliseconds(50))
        #expect(env.hiddenCalls.value == [8101, 8101])
        #expect(env.coord.stageHiddenPIDs == [8101])
        #expect(env.coord.stageHideDeferredPIDs.isEmpty)
    }

    @Test func switchingFromActiveWorkspaceToEmptyWorkspaceStillHidesPreviousApp() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1201, pid: 8201)
        await reconcileAndWait(env.coord)
        if case .shown = env.coord.supervisor.target(of: WindowID(1201)) {
            // expected
        } else {
            Issue.record("Expected 1201 to have .shown target on ws1")
        }

        // Even when observedFocus is nil and 8201 is still frontmost, switching to empty ws2
        // must hide 8201 because its window currently had a .shown target.
        env.frontmost.value = 8201
        env.coord.observedFocus = nil
        let transition = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord, focus: transition.focusWindow)
        #expect(env.hiddenCalls.value == [8201])
        #expect(env.coord.stageHiddenPIDs == [8201])
        #expect(env.coord.stageHideDeferredPIDs.isEmpty)
    }

    @Test func pendingStageFocusYieldsToAccessoryMenuBarAppAndMouseDown() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1301, pid: 8301)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1302, pid: 8302)
        let t1 = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord, focus: t1.focusWindow)
        env.activatedCalls.value.removeAll()

        // Switch to ws2 -> sets pendingStageFocus for 8302.
        let t2 = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord, focus: t2.focusWindow)
        #expect(env.coord.pendingStageFocus?.window == WindowID(1302))
        let initialActivations = env.activatedCalls.value.count

        // Accessory menu bar app (e.g. Raycast/menu bar utility) becomes frontmost before retry fires.
        env.accessoryPIDs.value = [9900]
        env.frontmost.value = 9900
        env.coord.trackerApplication(8301, hidden: true)
        #expect(env.coord.pendingStageFocus == nil)
        #expect(env.activatedCalls.value.count == initialActivations)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.activatedCalls.value.count == initialActivations)

        // New left mouse down also clears any pendingStageFocus immediately.
        let tBack = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord, focus: tBack.focusWindow)
        #expect(env.coord.pendingStageFocus?.window == WindowID(1301))
        env.coord.mouseButton(down: true)
        #expect(env.coord.pendingStageFocus == nil)
        env.coord.mouseButton(down: false)
    }

    @Test func backgroundDestroyAndMinimizeDoNotStealFocusWhenFocusIsOutsideManagedWindows() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1401, pid: 8401)
        registerWindow(env.coord, id: 1402, pid: 8402)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1403, pid: 8403)
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        _ = env.coord.state.focusWindow(WindowID(1401))

        // Focus is outside managed windows (e.g. user clicked a menu bar popup).
        env.coord.observedFocus = nil
        env.coord.observedDialogPID = nil

        // Minimizing 1401 while focus is outside managed windows must NOT arm pendingStageFocus for 1402.
        env.coord.trackerWindowMinimized(WindowID(1401), minimized: true)
        #expect(env.coord.pendingStageFocus == nil)

        // Destroying 1401 while focus is outside managed windows must NOT arm pendingStageFocus for 1402.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1405, pid: 8405)
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        _ = env.coord.state.focusWindow(WindowID(1401))
        env.coord.observedFocus = nil
        env.coord.observedDialogPID = nil
        env.coord.trackerWindowDestroyed(WindowID(1401))
        #expect(env.coord.pendingStageFocus == nil)

        // By contrast, if focus WAS on managed window 1402, minimizing it with off-stage 1406
        // needing hide does schedule pendingStageFocus for the sole remaining app 1404.
        registerWindow(env.coord, id: 1404, pid: 8404)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1406, pid: 8406)
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        _ = env.coord.state.focusWindow(WindowID(1402))
        env.coord.observedFocus = WindowID(1402)
        env.coord.trackerWindowMinimized(WindowID(1402), minimized: true)
        #expect(env.coord.pendingStageFocus?.window == WindowID(1404))
    }

    @Test func windowTrackerLayerGuardAndMenuBarFocusDeferral() async throws {
        final class RecordingDelegate: WindowTrackerDelegate {
            var focused: [WindowID] = []
            var leftWithOwner: [pid_t?] = []
            func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool) {}
            func trackerWindowCreated(_ window: TrackedWindow) {}
            func trackerWindowDestroyed(_ id: WindowID) {}
            func trackerWindowFocused(_ id: WindowID, source: WindowFocusSource) { focused.append(id) }
            func trackerWindowFrameChanged(_ id: WindowID) {}
            func trackerWindowMinimized(_ id: WindowID, minimized: Bool) {}
            func trackerWindowTitleChanged(_ id: WindowID) {}
            func trackerApplication(_ pid: pid_t, hidden: Bool) {}
            func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?) { leftWithOwner.append(dialogOwnerPID) }
        }

        let tracker = WindowTracker()
        defer { tracker.stop() }
        let delegate = RecordingDelegate()
        tracker.delegate = delegate

        // 1. Layer guard rejects non-zero layers (popups/panels) and accepts layer 0 and unknown (nil).
        let layerMap = Box<[CGWindowID: Int]>([10: 0, 20: 25, 30: 101])
        tracker.windowLayer = { layerMap.value[$0] }
        #expect(tracker.shouldManageWindow(id: 10) == true)
        #expect(tracker.shouldManageWindow(id: 20) == false)
        #expect(tracker.shouldManageWindow(id: 30) == false)
        #expect(tracker.shouldManageWindow(id: 99) == true)

        // 2. Without a recent menu bar click or active popup session, onScreenMenuBarPopups alone does NOT suppress focus.
        let hasPopup = Box<Bool>(true)
        let recentClick = Box<Bool>(false)
        let clickID = Box<UInt64>(1)
        let frontmost = Box<pid_t?>(555)
        let samplePopup = ScreenWindows.MenuBarPopupCandidate(
            id: 9101, layer: 25, frame: CGRect(x: 900, y: 32, width: 320, height: 400), distanceToMenuBar: 0
        )
        tracker.onScreenMenuBarPopups = { _ in hasPopup.value ? [samplePopup] : [] }
        tracker.isRecentMenuBarClick = { recentClick.value }
        tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        tracker.frontmostPID = { frontmost.value }
        tracker.menuBarActivationGraceDelay = 0.04

        tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: true) {}
        #expect(delegate.focused == [WindowID(101)])
        #expect(delegate.leftWithOwner.isEmpty)

        // When a recent menu bar click coincides with an on-screen popup, focus is suppressed
        // and continues to stay suppressed even after the click window expires while the popup stays open.
        delegate.focused.removeAll()
        recentClick.value = true
        tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: true) {}
        #expect(delegate.focused.isEmpty)
        #expect(delegate.leftWithOwner == [555])

        recentClick.value = false
        tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: true) {}
        #expect(delegate.focused.isEmpty)
        #expect(delegate.leftWithOwner == [555, 555])

        // Once the popup closes, normal focus resumes immediately.
        hasPopup.value = false
        tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: true) {}
        #expect(delegate.focused == [WindowID(101)])
        delegate.focused.removeAll()

        // 3. Recent menu bar click defers focus; if popup appears before grace timer fires, focus stays suppressed.
        hasPopup.value = false
        recentClick.value = true
        delegate.leftWithOwner.removeAll()
        var recheckCount = 0
        tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: true) {
            recheckCount += 1
            tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: false) {}
        }
        #expect(delegate.focused.isEmpty)
        #expect(delegate.leftWithOwner == [555])

        hasPopup.value = true
        try await Task.sleep(for: .milliseconds(80))
        #expect(recheckCount == 1)
        #expect(delegate.focused.isEmpty)
        #expect(delegate.leftWithOwner == [555, 555])

        // 4. Fresh menu bar click without popup appearing commits focus after grace delay.
        hasPopup.value = false
        tracker.dispatchManagedWindowFocus(WindowID(101), pid: 555, allowMenuBarDefer: true) {}
        delegate.focused.removeAll()
        delegate.leftWithOwner.removeAll()
        clickID.value += 1
        tracker.dispatchManagedWindowFocus(WindowID(102), pid: 555, allowMenuBarDefer: true) {
            tracker.dispatchManagedWindowFocus(WindowID(102), pid: 555, allowMenuBarDefer: false) {}
        }
        #expect(delegate.focused.isEmpty)
        try await Task.sleep(for: .milliseconds(80))
        #expect(delegate.focused == [WindowID(102)])
    }

    @Test func menuBarGeometryAndPopupDetection() {
        let regularDisplay = DisplayInfo(
            id: 1, name: "Built-in",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            isMain: true
        )
        let autoHideDisplay = DisplayInfo(
            id: 2, name: "AutoHide",
            frame: CGRect(x: 1512, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1512, y: 0, width: 1440, height: 830),
            isMain: false
        )
        let displays = [regularDisplay, autoHideDisplay]

        #expect(ScreenWindows.isPointInMenuBar(CGPoint(x: 1200, y: 18), displays: displays) == true)
        #expect(ScreenWindows.isPointInMenuBar(CGPoint(x: 1200, y: 80), displays: displays) == false)
        #expect(ScreenWindows.isPointInMenuBar(CGPoint(x: 2000, y: 12), displays: displays) == true)
        #expect(ScreenWindows.isPointInMenuBar(CGPoint(x: 2000, y: 40), displays: displays) == false)

        // Valid menu bar popup anchored just below the menu bar (layer > 0).
        let popupBounds = CGRect(x: 1120, y: 38, width: 320, height: 420)
        // NSStatusBarWindow icon lives inside the menu bar itself.
        let statusIconBounds = CGRect(x: 1240, y: 4, width: 28, height: 24)
        // Small tooltip near the menu bar.
        let tooltipBounds = CGRect(x: 1230, y: 38, width: 52, height: 22)
        // Bottom-right Picture-in-Picture style floating window.
        let pipBounds = CGRect(x: 1100, y: 700, width: 360, height: 210)

        func cgEntry(pid: pid_t, layer: Int, rect: CGRect, alpha: Double = 1) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: layer,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(rect) as NSDictionary,
            ]
        }

        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 25, rect: popupBounds)], displays: displays) == true)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 0, rect: popupBounds)], displays: displays) == false)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 25, rect: popupBounds, alpha: 0)], displays: displays) == false)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 25, rect: statusIconBounds)], displays: displays) == false)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 101, rect: tooltipBounds)], displays: displays) == false)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 20, rect: pipBounds)], displays: displays) == false)

        // Auto-hide menu bar popup anchored near top edge of autoHideDisplay.
        let autoHidePopup = CGRect(x: 2400, y: 32, width: 280, height: 340)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 700, windows: [cgEntry(pid: 700, layer: 25, rect: autoHidePopup)], displays: displays) == true)
    }

    @Test func backgroundDestroyAndMinimizeKeepMenuBarPopupOpenWhenDialogOwnerIsSet() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        // Workspace 1 has A (8501) and B (8502), focused on A. Workspace 2 has stage-hidden C (8503).
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1501, pid: 8501)
        registerWindow(env.coord, id: 1502, pid: 8502)
        _ = env.coord.state.focusWindow(WindowID(1501))
        env.coord.observedFocus = WindowID(1501)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1503, pid: 8503)
        await reconcileAndWait(env.coord)

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord, focus: WindowID(1501))
        #expect(env.coord.stageHiddenPIDs == [8503])
        env.frontmost.value = 8501
        env.coord.trackerWindowFocused(WindowID(1501))
        #expect(env.coord.pendingStageFocus == nil)
        env.hiddenCalls.value.removeAll()
        env.activatedCalls.value.removeAll()

        // User clicks C's menu bar icon: C unhides, becomes frontmost, and dispatchManagedWindowFocus
        // detects C's popup and sets observedDialogPID = 8503 with observedFocus = nil.
        let popupC = ScreenWindows.MenuBarPopupCandidate(
            id: 9503, layer: 25, frame: CGRect(x: 1100, y: 32, width: 300, height: 360), distanceToMenuBar: 0
        )
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { $0 == 8503 ? [popupC] : [] }
        env.coord.tracker.isRecentMenuBarClick = { true }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        env.frontmost.value = 8503
        env.coord.trackerApplication(8503, hidden: false)
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1503), pid: 8503, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8503)

        // After unhideGraceDelay, C enters stageHideDeferredPIDs and is NOT re-hidden.
        try await Task.sleep(for: .milliseconds(90))
        #expect(env.coord.stageHideDeferredPIDs.contains(8503))
        #expect(env.hiddenCalls.value.isEmpty)

        // 1. Minimizing A while C's popup is open (observedDialogPID == 8503) must NOT re-hide C or activate B.
        env.coord.trackerWindowMinimized(WindowID(1501), minimized: true)
        #expect(env.hiddenCalls.value.isEmpty)
        #expect(env.coord.stageHideDeferredPIDs.contains(8503))
        #expect(env.coord.pendingStageFocus == nil)
        #expect(env.activatedCalls.value.isEmpty)

        // 2. Destroying another background window on ws1 while C's popup is open must NOT re-hide C or activate B.
        registerWindow(env.coord, id: 1504, pid: 8504)
        _ = env.coord.state.focusWindow(WindowID(1504))
        env.coord.observedFocus = nil
        env.coord.observedDialogPID = 8503
        env.coord.trackerWindowDestroyed(WindowID(1504))
        #expect(env.hiddenCalls.value.isEmpty)
        #expect(env.coord.stageHideDeferredPIDs.contains(8503))
        #expect(env.coord.pendingStageFocus == nil)
        #expect(env.activatedCalls.value.isEmpty)

        // 3. Normal close of a currently focused managed window (observedFocus != nil) still hands focus to B.
        registerWindow(env.coord, id: 1505, pid: 8505)
        _ = env.coord.state.focusWindow(WindowID(1505))
        env.coord.observedFocus = WindowID(1505)
        env.coord.observedDialogPID = nil
        env.frontmost.value = 8505
        env.coord.trackerWindowDestroyed(WindowID(1505))
        #expect(env.coord.state.focusedWindow == WindowID(1502))
        #expect(env.coord.pendingStageFocus?.window == WindowID(1502))
    }

    @Test func topRightFloatingWindowDoesNotBlockNormalWorkspaceActivation() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0] // 1600x1000, visibleFrame minY = 32
        let pipBounds = CGRect(x: 1220, y: 52, width: 360, height: 210)
        let realPopupBounds = CGRect(x: 1220, y: 32, width: 320, height: 400)
        let pipEntry: [String: Any] = [
            kCGWindowOwnerPID as String: pid_t(8601),
            kCGWindowLayer as String: 20,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(pipBounds) as NSDictionary,
        ]
        let popupEntry: [String: Any] = [
            kCGWindowOwnerPID as String: pid_t(8601),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(realPopupBounds) as NSDictionary,
        ]

        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 8601, windows: [pipEntry], displays: [display]) == false)
        #expect(ScreenWindows.hasOnScreenMenuBarPopup(for: 8601, windows: [popupEntry], displays: [display]) == true)

        // Workspace 1 has app 8601's main window; Workspace 2 is active with 8602.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1601, pid: 8601)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1602, pid: 8602)
        env.coord.observedFocus = WindowID(1602)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Normal activation of 8601's main window from ws2 with NO recent menu bar click:
        // even with a same-process top-right floating window, focus switches cleanly to ws1.
        let hasFloatingAtMenuEdge = Box<Bool>(false)
        let recentClick = Box<Bool>(false)
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8601 else { return [] }
            return ScreenWindows.onScreenMenuBarPopups(
                for: pid,
                windows: hasFloatingAtMenuEdge.value ? [popupEntry] : [pipEntry],
                displays: [display]
            )
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        env.frontmost.value = 8601
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1601), pid: 8601, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1601))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)

        // Even if a same-process floating window sits at y = 32, without a recent menu bar click
        // normal app activation still focuses 1601.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        env.coord.observedFocus = WindowID(1602)
        hasFloatingAtMenuEdge.value = true
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1601), pid: 8601, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1601))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)

        // With a real recent menu bar click and popup present, focus IS suppressed and ws2 stays active.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        env.coord.observedFocus = WindowID(1602)
        recentClick.value = true
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1601), pid: 8601, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8601)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
    }

    @Test(arguments: [false, true])
    func closingMenuBarPopupRestoresFocusEvenWithSameProcessFloatingWindow(reverseOrder: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0] // 1600x1000, menuBarBottom = 32
        let popupID: CGWindowID = 9701
        let floatingID: CGWindowID = 9702
        let popupEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: popupID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ]
        let floatingEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: floatingID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 3,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1220, y: 40, width: 360, height: 210)) as NSDictionary,
        ]

        // Workspace 1 has A (8701, main window 1701); Workspace 2 has B (8702) and is active.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [8701])
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        let includePopup = Box<Bool>(true)
        let recentClick = Box<Bool>(true)
        let preClickIDs = Box<Set<CGWindowID>>([floatingID])
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            var entries: [[String: Any]] = reverseOrder ? [floatingEntry] : []
            if includePopup.value { entries.append(popupEntry) }
            if !reverseOrder { entries.append(floatingEntry) }
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { recentClick.value ? preClickIDs.value : [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        // Simulate A becoming frontmost, unhiding, and opening its real menu bar popup 9701
        // while same-process persistent floating window 9702 is also on screen.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Wait 650ms (past normal 600ms click window): A stays in stageHideDeferredPIDs and popup 9701 remains protected.
        try await Task.sleep(for: .milliseconds(650))
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))
        recentClick.value = false
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Real popup 9701 closes while persistent floating window 9702 remains on screen.
        // Normal activation of A's main window 1701 must now restore focus, switch to ws1, and clear deferred hide.
        includePopup.value = false
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))
    }

    @Test func fastCloseMenuBarPopupWithinClickWindowDoesNotRebindPersistentFloat() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0] // 1600x1000, menuBarBottom = 32
        let popupID: CGWindowID = 9701
        let floatingID: CGWindowID = 9702
        let popupEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: popupID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ]
        let floatingEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: floatingID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 3,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1220, y: 40, width: 360, height: 210)) as NSDictionary,
        ]

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [8701])

        let includePopup = Box<Bool>(true)
        let recentClick = Box<Bool>(true)
        let clickID = Box<UInt64>(1)
        let preClickIDs = Box<Set<CGWindowID>>([floatingID])
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            let entries = includePopup.value ? [popupEntry, floatingEntry] : [floatingEntry]
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { recentClick.value ? preClickIDs.value : [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        // A becomes frontmost, unhides, and opens real popup 9701 alongside persistent float 9702.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Wait 200ms (still inside 600ms recent window), close 9701 leaving only 9702, and report focus on 1701.
        try await Task.sleep(for: .milliseconds(200))
        includePopup.value = false
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))

        // Wait past 650ms (recent=false) and report focus twice more: must stay on 1701 / ws1.
        try await Task.sleep(for: .milliseconds(450))
        recentClick.value = false
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))
    }

    @Test func delayedMenuBarPopupBindsRealPopupNotPersistentFloat() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0]
        let popupID: CGWindowID = 9701
        let floatingID: CGWindowID = 9702
        let popupEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: popupID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ]
        let floatingEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: floatingID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 3,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1220, y: 40, width: 360, height: 210)) as NSDictionary,
        ]

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [8701])

        let includePopup = Box<Bool>(false)
        let recentClick = Box<Bool>(true)
        let clickID = Box<UInt64>(1)
        let preClickIDs = Box<Set<CGWindowID>>([floatingID])
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.menuBarActivationGraceDelay = 0.08
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            let entries = includePopup.value ? [floatingEntry, popupEntry] : [floatingEntry]
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { recentClick.value ? preClickIDs.value : [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        // T=0ms: only persistent float 9702 is on screen; dispatchManagedWindowFocus defers instead of binding 9702.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        func dispatchFocus() {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {
                env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: false) {}
            }
        }
        dispatchFocus()
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // T=35ms: real popup 9701 appears and focus is reported again -> binds 9701 (and stays protected past 600ms).
        try await Task.sleep(for: .milliseconds(35))
        includePopup.value = true
        dispatchFocus()
        try await Task.sleep(for: .milliseconds(620))
        recentClick.value = false
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))
        dispatchFocus()
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Close 9701 leaving only 9702 and report focus twice on 1701 -> restores focus and ws1 cleanly.
        includePopup.value = false
        dispatchFocus()
        dispatchFocus()
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))
    }

    @Test(arguments: [false, true])
    func deferredCheckCrossingClickWindowRetainsExclusionContext(popupAppears: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0]
        let popupID: CGWindowID = 9701
        let floatingID: CGWindowID = 9702
        let popupEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: popupID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ]
        let floatingEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: floatingID),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 3,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1220, y: 40, width: 360, height: 210)) as NSDictionary,
        ]

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)

        let includePopup = Box<Bool>(false)
        let recentClick = Box<Bool>(true)
        let preClickIDs = Box<Set<CGWindowID>>([floatingID])
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.menuBarActivationGraceDelay = 0.08
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            let entries = includePopup.value ? [floatingEntry, popupEntry] : [floatingEntry]
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { recentClick.value ? preClickIDs.value : [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        env.frontmost.value = 8701
        func dispatchFocus() {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {
                env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: false) {}
            }
        }
        dispatchFocus()

        // Click window expires before the 80ms grace timer fires, so recentMenuBarClickPoint() -> nil
        // and preClickMenuBarPopupIDs() -> [].
        try await Task.sleep(for: .milliseconds(25))
        recentClick.value = false
        includePopup.value = popupAppears
        try await Task.sleep(for: .milliseconds(90))

        if popupAppears {
            // Deferred check retained context -> bound 9701 (not 9702) and keeps 9701 protected.
            #expect(env.coord.observedFocus == nil)
            #expect(env.coord.observedDialogPID == 8701)
            #expect(env.coord.state.activeWorkspace[1] == env.ws2)

            // Closing 9701 while 9702 stays visible restores focus to 1701 / ws1.
            includePopup.value = false
            dispatchFocus()
            dispatchFocus()
            #expect(env.coord.observedFocus == WindowID(1701))
            #expect(env.coord.observedDialogPID == nil)
            #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        } else {
            // Deferred check retained exclusion of 9702 -> committed focus to 1701 / ws1.
            #expect(env.coord.observedFocus == WindowID(1701))
            #expect(env.coord.observedDialogPID == nil)
            #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        }
    }

    @Test func selectActiveMenuBarPopupsDisambiguatesOrderIndependently() {
        let persistentFloat = ScreenWindows.MenuBarPopupCandidate(
            id: 9702, layer: 3, frame: CGRect(x: 1220, y: 40, width: 360, height: 210), distanceToMenuBar: 8
        )
        let realPopup = ScreenWindows.MenuBarPopupCandidate(
            id: 9701, layer: 25, frame: CGRect(x: 620, y: 32, width: 320, height: 400), distanceToMenuBar: 0
        )

        // 1. Pre-click exclusion filters out pre-existing floating windows in any order,
        //    and returns empty when all candidates were present before the click.
        for list in [[persistentFloat, realPopup], [realPopup, persistentFloat]] {
            let selected = ScreenWindows.selectActiveMenuBarPopups(from: list, excluding: [9702])
            #expect(selected == [realPopup])
        }
        #expect(ScreenWindows.selectActiveMenuBarPopups(from: [persistentFloat], excluding: [9702]).isEmpty)

        // 2. Click point horizontal alignment selects the popup under the clicked status icon.
        let otherPopup = ScreenWindows.MenuBarPopupCandidate(
            id: 9703, layer: 25, frame: CGRect(x: 1180, y: 32, width: 320, height: 320), distanceToMenuBar: 0
        )
        for list in [[otherPopup, realPopup], [realPopup, otherPopup]] {
            let selected = ScreenWindows.selectActiveMenuBarPopups(from: list, clickPoint: CGPoint(x: 680, y: 14))
            #expect(selected == [realPopup])
        }

        // 3. Window level tier (>= mainMenuWindow) prefers menu bar popups over lower floating windows even without preClickIDs/clickPoint.
        for list in [[persistentFloat, realPopup], [realPopup, persistentFloat]] {
            let selected = ScreenWindows.selectActiveMenuBarPopups(from: list)
            #expect(selected == [realPopup])
        }

        // 4. When multiple candidates share the same layer tier, flush-to-menu-bar distance wins.
        let lowerFloating = ScreenWindows.MenuBarPopupCandidate(
            id: 9704, layer: 8, frame: CGRect(x: 620, y: 42, width: 300, height: 200), distanceToMenuBar: 10
        )
        let flushFloating = ScreenWindows.MenuBarPopupCandidate(
            id: 9705, layer: 8, frame: CGRect(x: 620, y: 32, width: 300, height: 200), distanceToMenuBar: 0
        )
        for list in [[lowerFloating, flushFloating], [flushFloating, lowerFloating]] {
            let selected = ScreenWindows.selectActiveMenuBarPopups(from: list)
            #expect(selected == [flushFloating])
        }
    }

    @Test func consecutiveMenuBarClickDirectlySwitchingPopupsKeepsNewPopupProtected() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0] // 1600x1000, menuBarBottom = 32
        let popup1 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9701)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]
        let popup2 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9703)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1090, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]

        // Workspace 1 has A (8701, main window 1701); Workspace 2 has B (8702) and is active.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [8701])
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        let entries = Box<[[String: Any]]>([popup1])
        let recentClick = Box<Bool>(true)
        let clickID = Box<UInt64>(1)
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries.value, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        // First click (clickID=1) opens popup 9701 and protects it.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // 120ms later: user clicks another menu bar icon of the same app (clickID=2, (1200,16))
        // and popup list directly switches from 9701 to 9703 with no empty-popup gap.
        try await Task.sleep(for: .milliseconds(120))
        clickID.value = 2
        clickPoint.value = CGPoint(x: 1200, y: 16)
        entries.value = [popup2]
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))

        // Wait past unhideGraceDelay and 600ms click window: 9703 stays protected.
        try await Task.sleep(for: .milliseconds(550))
        recentClick.value = false
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))

        // Once 9703 closes, normal focus restores to 1701 / ws1 and clears deferred hide.
        entries.value = []
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))
    }

    @Test func consecutiveMenuBarClickWithDelayedSecondPopupProtectsThenRestores() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0]
        let popup1 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9701)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]
        let popup2 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9703)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1090, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)

        let entries = Box<[[String: Any]]>([popup1])
        let recentClick = Box<Bool>(true)
        let clickID = Box<UInt64>(1)
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.menuBarActivationGraceDelay = 0.08
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries.value, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        func dispatchFocus() {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {
                env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: false) {}
            }
        }

        // Click 1 opens 9701.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        dispatchFocus()
        #expect(env.coord.observedDialogPID == 8701)

        // 120ms later: click 2 arrives after 9701 closed and before 9703 appears -> defers instead of restoring 1701.
        try await Task.sleep(for: .milliseconds(120))
        clickID.value = 2
        clickPoint.value = CGPoint(x: 1200, y: 16)
        entries.value = []
        dispatchFocus()
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // 35ms later: 9703 appears; grace timer / deferred check binds 9703 and keeps it protected past 600ms.
        try await Task.sleep(for: .milliseconds(35))
        entries.value = [popup2]
        try await Task.sleep(for: .milliseconds(550))
        recentClick.value = false
        dispatchFocus()
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))

        // Close 9703 -> restores focus to 1701 / ws1 and clears deferred hide.
        entries.value = []
        dispatchFocus()
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))
    }

    @Test func consecutiveMenuBarClickAfterFocusRestoredProtectsSecondPopup() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0]
        let popup1 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9701)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]
        let popup2 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9703)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1090, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)

        let entries = Box<[[String: Any]]>([popup1])
        let recentClick = Box<Bool>(true)
        let clickID = Box<UInt64>(1)
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries.value, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        // Click 1 opens 9701, then closes within 600ms -> restores focus to 1701 / ws1 and consumes clickID=1.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedDialogPID == 8701)

        entries.value = []
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)

        // Click 2 arrives (still within recent window) and opens 9703 -> must protect 9703 without being blocked by consumed clickID=1.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        env.coord.observedFocus = WindowID(1702)
        clickID.value = 2
        clickPoint.value = CGPoint(x: 1200, y: 16)
        entries.value = [popup2]
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
    }

    @Test(arguments: [true, false])
    func consecutiveMenuBarClickWithOverlappingPopupsProtectsNewPopupAfterClickWindowExpires(newPopupFirst: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let display = env.coord.screens[0] // 1600x1000, menuBarBottom = 32
        let popup1 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9701)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 620, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]
        let popup2 = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9703)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1090, y: 32, width: 320, height: 400)) as NSDictionary,
        ] as [String: Any]
        let floatingEntry = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9702)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(8701)),
            kCGWindowLayer as String: 3,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1220, y: 40, width: 360, height: 210)) as NSDictionary,
        ] as [String: Any]

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord)

        let entries = Box<[[String: Any]]>([popup1, floatingEntry])
        let recentClick = Box<Bool>(true)
        let clickID = Box<UInt64>(1)
        let clickPoint = Box<CGPoint?>(CGPoint(x: 680, y: 16))
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 8701 else { return [] }
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: entries.value, displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { recentClick.value }
        env.coord.tracker.menuBarClickID = { recentClick.value ? clickID.value : nil }
        env.coord.tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        env.coord.tracker.preClickMenuBarPopupIDs = { recentClick.value ? [CGWindowID(9702)] : [] }
        env.coord.tracker.frontmostPID = { env.frontmost.value }

        // Click 1 (clickID=1, (680,16)) opens popup 9701 alongside persistent float 9702.
        env.frontmost.value = 8701
        env.coord.trackerApplication(8701, hidden: false)
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        // Same-click subsequent focus check with float first must not adopt 9702.
        entries.value = [floatingEntry, popup1]
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // 120ms later: A has entered stageHideDeferredPIDs. Click 2 (clickID=2, (1200,16)) opens 9703
        // while 9701 is still briefly on screen (either [9703, 9701] or [9701, 9703]). Dispatch once.
        try await Task.sleep(for: .milliseconds(120))
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))
        clickID.value = 2
        clickPoint.value = CGPoint(x: 1200, y: 16)
        entries.value = newPopupFirst ? [popup2, popup1, floatingEntry] : [popup1, popup2, floatingEntry]
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // 9701 closes leaving only [9703, 9702], with NO AX focus event until 650ms after click 2.
        entries.value = [popup2, floatingEntry]
        try await Task.sleep(for: .milliseconds(650))
        recentClick.value = false
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == nil)
        #expect(env.coord.observedDialogPID == 8701)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.stageHideDeferredPIDs.contains(8701))

        // Once 9703 closes leaving only persistent float 9702, normal focus restores to 1701 / ws1.
        entries.value = [floatingEntry]
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(1701), pid: 8701, allowMenuBarDefer: true) {}
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(!env.coord.stageHideDeferredPIDs.contains(8701))
    }

    @Test func layer0MenuBarPopupSurvivesActivationEvalAndRestoresOnClose() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let appPID: pid_t = 8801
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1801, pid: appPID)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1802, pid: 8802)
        await reconcileAndWait(env.coord)

        let popupOnScreen = Box(true)
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.isRecentMenuBarClick = { true }
        env.coord.tracker.onScreenMenuBarPopups = { _ in [] }
        env.coord.tracker.isWindowOnScreen = { _ in popupOnScreen.value }
        env.coord.hasAnyMenuBarPopup = { _, _ in false }
        env.coord.capturePreClickMenuBarPopupCheck = { _ in { _ in false } }
        env.coord.resolveSystemClick = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: appPID, bundleID: nil) : nil)
        }
        env.coord.frontmostPID = { appPID }
        env.coord.currentMousePoint = { CGPoint(x: 1100, y: 16) }

        // User clicks appPID's menu bar extra -> unmanaged layer-0 popup opens and receives focus.
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: appPID)
        #expect(env.coord.observedDialogPID == appPID)
        #expect(env.coord.observedFocus == nil)

        // evaluateMenuBarExtraActivation must NOT kill the open layer-0 dialog or switch workspaces.
        env.coord.evaluateMenuBarExtraActivation(clickID: env.coord.menuBarClickGeneration)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.activatedCalls.value.isEmpty)

        // Once the popup closes, focus returns cleanly when the user focuses WS2 or main window.
        popupOnScreen.value = false
        env.coord.trackerWindowFocused(WindowID(1802))
        #expect(env.coord.observedFocus == WindowID(1802))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
    }

    @Test func axPopoverRoleKeepsDialogOwnerAndTracksSession() {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let display = DisplayInfo(
            id: 1, name: "M",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 32, width: 1600, height: 968),
            isMain: true
        )
        let popupFrame = CGRect(x: 1100, y: 36, width: 320, height: 380)
        #expect(ScreenWindows.isMenuBarPopupFrame(popupFrame, displays: [display]) == true)

        // Verify the WindowTracker guard preserves observedDialogPID for a non-standard popover focus.
        let env = try! makeCoordinator()
        defer { env.coord.shutdown() }
        let appPID: pid_t = 8851
        env.coord.tracker.delegate = env.coord
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: appPID)
        #expect(env.coord.observedDialogPID == appPID)
        #expect(env.coord.observedFocus == nil)
    }

    // Finding #6: Persistent layer-0 AXDialog near the menu bar must not start a popup session,
    // and valid AXPopover sessions must yield when AXFocusedWindow returns to a document window.
    @Test func persistentLayer0DialogDoesNotBlockFocusAndPopoverSessionYieldsToDocumentWindow() {
        final class RecordingDelegate: WindowTrackerDelegate {
            var focused: [WindowID] = []
            var leftWithOwner: [pid_t?] = []
            func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool) {}
            func trackerWindowCreated(_ window: TrackedWindow) {}
            func trackerWindowDestroyed(_ id: WindowID) {}
            func trackerWindowFocused(_ id: WindowID, source: WindowFocusSource) { focused.append(id) }
            func trackerWindowFrameChanged(_ id: WindowID) {}
            func trackerWindowMinimized(_ id: WindowID, minimized: Bool) {}
            func trackerWindowTitleChanged(_ id: WindowID) {}
            func trackerApplication(_ pid: pid_t, hidden: Bool) {}
            func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?) { leftWithOwner.append(dialogOwnerPID) }
        }

        let display = DisplayInfo(
            id: 1, name: "M",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 32, width: 1600, height: 968),
            isMain: true
        )
        let tracker = WindowTracker()
        defer { tracker.stop() }
        let delegate = RecordingDelegate()
        tracker.delegate = delegate

        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        let docEl = AXUIElementCreateApplication(pid)
        let docID = WindowID(7701)
        let panelEl = AXUIElementCreateSystemWide()
        let panelID: CGWindowID = 7702
        tracker.registerAppWindowForTesting(docEl, id: docID, app: app)

        let recentClick = Box(true)
        let clickPoint = Box<CGPoint?>(CGPoint(x: 1120, y: 16))
        let preClickIDs = Box<Set<CGWindowID>>([])
        let onScreen = Box(true)
        let currentFocused = Box<AXUIElement?>(panelEl)
        let currentSnapshot = Box<AXUIElement.WindowSnapshot?>(
            AXUIElement.WindowSnapshot(
                role: kAXWindowRole, subrole: kAXDialogSubrole,
                isFullScreen: false, isMinimized: false, title: "Panel",
                frame: CGRect(x: 1000, y: 38, width: 320, height: 240)
            )
        )

        tracker.frontmostPID = { pid }
        tracker.isRecentMenuBarClick = { recentClick.value }
        tracker.menuBarClickID = { recentClick.value ? 1 : nil }
        tracker.recentMenuBarClickPoint = { recentClick.value ? clickPoint.value : nil }
        tracker.preClickMenuBarPopupIDs = { recentClick.value ? preClickIDs.value : [] }
        tracker.isMenuBarPopupFrame = { ScreenWindows.isMenuBarPopupFrame($0, displays: [display]) }
        tracker.onScreenMenuBarPopups = { _ in [] }
        tracker.isWindowOnScreen = { _ in onScreen.value }
        tracker.readFocusedWindowElement = { _, _ in currentFocused.value }
        tracker.readMainWindowElement = { _ in nil }
        tracker.readWindowID = { el, _ in CFEqual(el, panelEl) ? panelID : docID.rawValue }
        tracker.readWindowSnapshot = { _ in currentSnapshot.value }

        // 1. Layer-0 AXDialog at y=38 after a menu bar click must NOT establish activeMenuBarPopup.
        tracker.reportFocus(of: pid)
        #expect(tracker.activeMenuBarPopupPID() == nil)
        #expect(delegate.leftWithOwner == [pid])

        // After click window expires, focusing managed doc window succeeds even while panel remains on screen.
        recentClick.value = false
        currentFocused.value = docEl
        tracker.reportFocus(of: pid)
        #expect(delegate.focused == [docID])

        // 2. Genuine newly-opened AXPopover establishes a requiresOnScreenCheck session...
        delegate.focused.removeAll()
        recentClick.value = true
        preClickIDs.value = []
        currentFocused.value = panelEl
        currentSnapshot.value = AXUIElement.WindowSnapshot(
            role: "AXPopover", subrole: nil,
            isFullScreen: false, isMinimized: false, title: "Popover",
            frame: CGRect(x: 1000, y: 36, width: 300, height: 320)
        )
        tracker.reportFocus(of: pid)
        #expect(tracker.activeMenuBarPopupPID() == pid)

        // ...and after click expires, focusing the managed document window recovers cleanly even while popover stays on screen.
        recentClick.value = false
        currentFocused.value = docEl
        tracker.reportFocus(of: pid)
        #expect(delegate.focused == [docID])
        #expect(tracker.activeMenuBarPopupPID() == nil)

        // 3. Pre-existing popover ID in preClickIDs does NOT create a new popup session.
        let layer0Info: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: panelID),
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1000, y: 38, width: 320, height: 240)) as NSDictionary,
        ]
        #expect(layer0Info[kCGWindowLayer as String] as? Int == 0)
        recentClick.value = true
        preClickIDs.value = [panelID]
        currentFocused.value = panelEl
        tracker.reportFocus(of: pid)
        #expect(tracker.activeMenuBarPopupPID() == nil)
    }

    enum PopoverCloseEvent: CaseIterable { case none, mainWindowFallback, mouseDown }

    @Test(arguments: PopoverCloseEvent.allCases)
    func closingLayer0PopoverWithFadeOutRecoversDocumentFocusWithoutSecondAXEvent(event: PopoverCloseEvent) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        let c = env.coord
        defer { c.shutdown() }
        let t = c.tracker
        let pid = NSRunningApplication.current.processIdentifier
        let doc = AXUIElementCreateApplication(987654)
        let docID = WindowID(4210)
        let pop = AXUIElementCreateSystemWide()
        let onScreen = Box(true)
        let focused = Box<AXUIElement?>(pop)
        let front = Box<pid_t?>(pid)

        _ = c.state.assignNewWindow(.init(id: docID, pid: pid, bundleID: nil, frame: CGRect(x: 40, y: 80, width: 640, height: 480)), now: .distantPast)
        _ = c.state.focusWindow(docID)
        c.observedFocus = docID
        c.frontmostPID = { front.value }

        t.registerAppWindowForTesting(doc, id: docID, app: NSRunningApplication.current)
        t.delegate = c
        t.popupCloseRecheckInterval = 0.04
        t.readFocusedWindowElement = { _, _ in focused.value }
        t.frontmostPID = { front.value }
        t.isWindowOnScreen = { _ in onScreen.value }
        t.isRecentMenuBarClick = { c.isRecentMenuBarClick() }
        t.menuBarClickID = { c.menuBarClickGeneration }
        t.recentMenuBarClickPoint = { c.lastMenuBarClickPoint }
        t.onScreenMenuBarPopups = { _ in [] }
        t.readWindowID = { _, _ in 4211 }
        t.isMenuBarPopupFrame = { _ in true }
        t.readWindowSnapshot = { _ in
            AXUIElement.WindowSnapshot(
                role: "AXPopover", subrole: nil, isFullScreen: false, isMinimized: false, title: nil,
                frame: CGRect(x: 1100, y: 38, width: 300, height: 400)
            )
        }
        c.hasAnyMenuBarPopup = { _, _ in false }
        c.capturePreClickMenuBarPopupCheck = { _ in { _ in false } }
        c.resolveSystemClick = { _, _, done in done(.menuBarExtra(rawPID: pid, bundleID: nil)) }
        c.currentMousePoint = { CGPoint(x: 1250, y: 16) }

        c.mouseButton(down: true)
        t.reportFocus(of: pid)
        #expect(t.activeMenuBarPopupPID() == pid)

        c.mouseButton(down: true)
        #expect(c.lastMenuBarExtraClick?.hadActivatingPreClickPopup == true)
        focused.value = doc
        t.reportFocus(of: pid)
        if event == .mainWindowFallback {
            focused.value = nil
            t.readMainWindowElement = { _ in doc }
            t.reportFocus(of: pid)
            focused.value = doc
        }
        #expect(c.observedDialogPID == pid)
        onScreen.value = false
        if event == .mouseDown {
            c.currentMousePoint = { CGPoint(x: 720, y: 400) }
            c.mouseButton(down: true)
            #expect(t.activeMenuBarPopupPID() == nil)
            c.currentMousePoint = { CGPoint(x: 1250, y: 16) }
        }
        try await Task.sleep(for: .milliseconds(160))
        #expect(c.observedFocus == docID)
        #expect(c.observedDialogPID == nil)
        #expect(t.activeMenuBarPopupPID() == nil)

        onScreen.value = true
        focused.value = pop
        c.mouseButton(down: true)
        t.reportFocus(of: pid)
        #expect(t.activeMenuBarPopupPID() == pid)
        if event == .mainWindowFallback {
            // An expired click and a main window alone cannot dismiss a visible popover.
            t.popupCloseRecheckMaxAttempts = 1
            t.isRecentMenuBarClick = { false }
            focused.value = nil
            t.reportFocus(of: pid)
            try await Task.sleep(for: .milliseconds(120))
            #expect(t.activeMenuBarPopupPID() == pid)
            #expect(c.observedDialogPID == pid)
            #expect(c.observedFocus == nil)
            return
        }

        // Newer focus event cancels pending recheck so it never steals focus back.
        c.mouseButton(down: true)
        focused.value = doc
        t.reportFocus(of: pid)
        front.value = 99999
        c.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        onScreen.value = false
        try await Task.sleep(for: .milliseconds(120))
        #expect(c.observedFocus == nil)
    }

    // Round 2 #6: Indeterminate click resolution (nil) still checks layer-25 popups using production isRecentMenuBarClick();
    // confirmed standard menu bar items skip popup checks.
    @Test func unresolvedMenuBarClickStillChecksPopupsWhileConfirmedStandardMenuSkipsIt() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        let c = env.coord
        defer { c.shutdown() }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4212, pid: 9422)
        _ = c.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(c, id: 4213, pid: 9423)
        _ = c.state.focusWindow(WindowID(4213))
        c.observedFocus = WindowID(4213)
        c.probeMenuBarExtra = { _, done in done(true) }
        await reconcileAndWait(c)

        let t = c.tracker
        t.delegate = c
        t.isRecentMenuBarClick = { c.isRecentMenuBarClick() }
        t.menuBarClickID = { c.isRecentMenuBarClick() ? c.menuBarClickGeneration : nil }
        t.recentMenuBarClickPoint = { c.isRecentMenuBarClick() ? c.lastMenuBarClickPoint : nil }

        let checked = Box(false)
        t.onScreenMenuBarPopups = { _ in
            checked.value = true
            return [.init(id: 4214, layer: 25, frame: CGRect(x: 1100, y: 32, width: 300, height: 400), distanceToMenuBar: 0)]
        }

        // Case A: AX timeout / indeterminate nil result keeps click active and protects layer-25 popup.
        c.resolveSystemClick = { _, _, done in done(nil) }
        c.currentMousePoint = { CGPoint(x: 1250, y: 16) }
        c.mouseButton(down: true)
        #expect(c.isRecentMenuBarClick() == true)
        env.frontmost.value = 9422
        t.dispatchManagedWindowFocus(WindowID(4212), pid: 9422, allowMenuBarDefer: true) {}
        #expect(checked.value == true)
        #expect(c.state.activeWorkspace[1] == env.ws2)

        // Case B: Unmatched menuBarExtra also stays indeterminate (does not disable popup check).
        c.resolveSystemClick = { _, _, done in done(.menuBarExtra(rawPID: 99999, bundleID: "com.unmatched")) }
        c.mouseButton(down: true)
        #expect(c.isRecentMenuBarClick() == true)

        // Case C: Confirmed ordinary left-side menu bar item marks click non-extra so isRecentMenuBarClick() is false.
        c.resolveSystemClick = { _, _, done in done(.standardMenuBarItem) }
        c.currentMousePoint = { CGPoint(x: 120, y: 16) }
        c.mouseButton(down: true)
        #expect(c.isRecentMenuBarClick() == false)
    }
}
