import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite("Dock and menu bar activation across workspaces", .serialized)
struct DockAndMenuBarActivationTests {
    private final class Env {
        let coord: Coordinator
        let ws1: WorkspaceID
        let ws2: WorkspaceID
        let ws3: WorkspaceID
        let hiddenCalls = Box<[pid_t]>([])
        let unhiddenCalls = Box<[pid_t]>([])
        let activatedCalls = Box<[pid_t]>([])
        let deminiaturizedCalls = Box<[WindowID]>([])
        let osHidden = Box<Set<pid_t>>([])
        let frontmost = Box<pid_t?>(nil)
        let mousePoint = Box<CGPoint>(.zero)
        let popupPIDs = Box<Set<pid_t>>([])
        let focusedWindowByPID = Box<[pid_t: WindowID]>([:])
        let resolverHandler = Box<(@MainActor (CGPoint, SystemClickResolver.Kind, @escaping @MainActor (SystemClickTarget?) -> Void) -> Void)?>(nil)

        init(
            coord: Coordinator,
            ws1: WorkspaceID,
            ws2: WorkspaceID,
            ws3: WorkspaceID
        ) {
            self.coord = coord
            self.ws1 = ws1
            self.ws2 = ws2
            self.ws3 = ws3
        }
    }

    private func makeEnv() throws -> Env {
        _ = NSApplication.shared
        let placer = WindowPlacer()
        placer.readEnhancedUI = { _, _ in false }
        placer.writeEnhancedUI = { _, _, _ in }
        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(
            data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"},{"name":"Three","layout":"deck"}]}"#.utf8)
        ).config
        // Dock on right (visibleFrame.maxX = 1536 < frame.maxX = 1600), menuBarBottom = 32.
        let disp = DisplayInfo(
            id: 1, name: "M",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 32, width: 1536, height: 968),
            isMain: true
        )
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        let env = Env(coord: coord, ws1: wss[0].id, ws2: wss[1].id, ws3: wss[2].id)

        coord.unhideGraceDelay = 0.04
        coord.stageHideVerifyDelay = 0.05
        coord.stageFocusRetryDelay = 0.04
        coord.menuBarExtraActivationDelay = 0.05
        coord.explicitActivationWindow = .milliseconds(500)
        coord.hideApp = { pid in env.hiddenCalls.value.append(pid); env.osHidden.value.insert(pid); return true }
        coord.unhideApp = { pid in env.unhiddenCalls.value.append(pid); env.osHidden.value.remove(pid); return true }
        coord.activateApp = { pid in env.activatedCalls.value.append(pid); env.frontmost.value = pid }
        coord.isAppHidden = { pid in env.osHidden.value.contains(pid) }
        coord.frontmostPID = { env.frontmost.value }
        coord.currentMousePoint = { env.mousePoint.value }
        coord.onScreenWindowsByPID = { [:] }
        coord.hasAnyMenuBarPopup = { pids, _ in !env.popupPIDs.value.intersection(pids).isEmpty }
        coord.capturePreClickMenuBarPopupCheck = { _ in
            let snap = env.popupPIDs.value
            return { pids in !snap.intersection(pids).isEmpty }
        }
        coord.deminiaturizeWindow = { id in env.deminiaturizedCalls.value.append(id); return true }
        coord.focusedManagedWindowForPID = { pid in env.focusedWindowByPID.value[pid] }
        coord.resolveSystemClick = { point, kind, completion in
            if let handler = env.resolverHandler.value {
                handler(point, kind, completion)
            } else {
                completion(nil)
            }
        }
        return env
    }

    private func registerWindow(_ coord: Coordinator, id: UInt32, pid: pid_t, bundleID: String? = nil) {
        let wid = WindowID(id)
        let el = AXUIElementCreateApplication(pid)
        coord.tracker.registerElementForTesting(el, id: wid)
        _ = coord.state.assignNewWindow(
            .init(id: wid, pid: pid, bundleID: bundleID, frame: CGRect(x: 40, y: 60, width: 800, height: 600)),
            now: .distantPast
        )
    }

    private func reconcileAndWait(_ coord: Coordinator, focus: WindowID? = nil) async {
        await withCheckedContinuation { cont in
            coord.reconcileWindows(focus: focus) { cont.resume() }
        }
    }

    private func clickDock(_ env: Env, at point: CGPoint = CGPoint(x: 1568, y: 400), target: SystemClickTarget?) async throws {
        env.resolverHandler.value = { _, kind, completion in
            guard kind == .dock else { completion(nil); return }
            completion(target)
        }
        env.mousePoint.value = point
        env.coord.mouseButton(down: true)
        try await Task.sleep(for: .milliseconds(15))
        env.coord.mouseButton(down: false)
    }

    @Test func dockGeometryAndMenuBarPopupHelpers() {
        let rightDock = DisplayInfo(
            id: 1, name: "Right",
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 30, width: 2496, height: 1410),
            isMain: true
        )
        let autoHideDock = DisplayInfo(
            id: 2, name: "Auto",
            frame: CGRect(x: 2560, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 2560, y: 32, width: 1600, height: 968),
            isMain: false
        )
        let displays = [rightDock, autoHideDock]

        // Right Dock including 16pt overlap margin (AXList starts at 2492 < 2496).
        #expect(ScreenWindows.isPointNearDock(CGPoint(x: 2520, y: 400), displays: displays) == true)
        #expect(ScreenWindows.isPointNearDock(CGPoint(x: 2492, y: 400), displays: displays) == true)
        #expect(ScreenWindows.isPointNearDock(CGPoint(x: 2400, y: 400), displays: displays) == false)
        // Menu bar top strip is excluded from Dock check.
        #expect(ScreenWindows.isPointNearDock(CGPoint(x: 2520, y: 12), displays: displays) == false)
        // Auto-hide Dock edge band.
        #expect(ScreenWindows.isPointNearDock(CGPoint(x: 3200, y: 950), displays: displays) == true)
        #expect(ScreenWindows.isPointNearDock(CGPoint(x: 3200, y: 500), displays: displays) == false)

        // PopUpMenu layer (101) near clickX counts as active menu bar popup even if owned by WindowServer/another helper.
        let nsMenuEntry: [String: Any] = [
            kCGWindowOwnerPID as String: pid_t(999),
            kCGWindowLayer as String: Int(CGWindowLevelForKey(.popUpMenuWindow)),
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1100, y: 32, width: 220, height: 260)) as NSDictionary,
        ]
        #expect(ScreenWindows.hasAnyMenuBarPopup(for: [500], near: CGPoint(x: 1140, y: 16), windows: [nsMenuEntry], displays: displays) == true)
        #expect(ScreenWindows.hasAnyMenuBarPopup(for: [500], near: CGPoint(x: 400, y: 16), windows: [nsMenuEntry], displays: displays) == false)
    }

    // 1. Dock click on stageHiddenPIDs app (including Finder focus steal and transient AXFocusedWindow == nil).
    @Test func dockClickUnhidesStageHiddenAppSwitchesWorkspaceAndResistsFinderSteal() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 101, pid: 7101, bundleID: "com.test.app1")
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 102, pid: 7102, bundleID: "com.test.app2")
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [7101])
        env.frontmost.value = 7102
        env.coord.observedFocus = WindowID(102)
        env.activatedCalls.value.removeAll()

        // Dock click resolves 7101 while AXFocusedWindow is still nil.
        try await clickDock(env, target: .dockApp(pid: 7101, bundleID: "com.test.app1"))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(101))
        #expect(env.unhiddenCalls.value == [7101])
        #expect(!env.coord.stageHiddenPIDs.contains(7101))

        // Simulate Finder stealing focus when 7102 hides -> pendingStageFocus re-activates 7101.
        env.frontmost.value = 654
        env.coord.trackerApplication(7102, hidden: true)
        try await Task.sleep(for: .milliseconds(90))
        #expect(env.frontmost.value == 7101)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
    }

    // 2. Corner-parked multi-workspace app: stays if active WS has window, else jumps to most recently focused WS.
    @Test func dockClickMultiWorkspaceAppPrefersActiveThenMostRecentlyFocused() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 201, pid: 7201)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 202, pid: 7201)
        registerWindow(env.coord, id: 203, pid: 7202)
        await reconcileAndWait(env.coord)

        // Make 201 (on ws1) more recently focused than 202 (on ws2), then switch back to ws2 focusing 203.
        _ = env.coord.state.noteFocus(WindowID(201), now: Date(timeIntervalSince1970: 100))
        _ = env.coord.state.noteFocus(WindowID(203), now: Date(timeIntervalSince1970: 101))
        await reconcileAndWait(env.coord, focus: WindowID(203))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Active ws2 already has 202 of pid 7201 -> stays on ws2 and focuses 202.
        try await clickDock(env, target: .dockApp(pid: 7201, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedFocus == WindowID(202))

        // Make 201 on ws1 the most recently focused window of 7201 again, then switch to ws3 (which has no 7201 window).
        _ = env.coord.state.noteFocus(WindowID(201), now: Date(timeIntervalSince1970: 102))
        _ = env.coord.state.switchTo(env.ws3, now: Date(timeIntervalSince1970: 103))
        registerWindow(env.coord, id: 204, pid: 7203)
        await reconcileAndWait(env.coord, focus: WindowID(204))
        try await clickDock(env, target: .dockApp(pid: 7201, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(201))
    }

    // 3. Dock click on .stack behind-window app switches WS and flips stack.front.
    @Test func dockClickOnStackBehindWindowSwitchesWorkspaceAndBringsToFront() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws3, now: .distantPast) // deck layout
        registerWindow(env.coord, id: 301, pid: 7301)
        registerWindow(env.coord, id: 302, pid: 7302)
        _ = env.coord.state.focusWindow(WindowID(302)) // 301 is behind 302 in stack
        #expect(env.coord.state.workspace(env.ws3)?.stack.front == WindowID(302))

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 303, pid: 7303)
        await reconcileAndWait(env.coord, focus: WindowID(303))

        try await clickDock(env, target: .dockApp(pid: 7301, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws3)
        #expect(env.coord.state.workspace(env.ws3)?.stack.front == WindowID(301))
        #expect(env.coord.observedFocus == WindowID(301))
    }

    // 4. Dock click inside < 0.6s programmaticUntil window still switches cleanly.
    @Test func dockClickImmediatelyAfterWorkspaceSwitchBypassesProgrammaticEchoGuard() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: Date())
        registerWindow(env.coord, id: 401, pid: 7401)
        // Programmatic switch sets programmaticUntil = now + 0.6s.
        _ = env.coord.state.switchTo(env.ws2, now: Date())
        registerWindow(env.coord, id: 402, pid: 7402)
        await reconcileAndWait(env.coord, focus: WindowID(402))

        try await clickDock(env, target: .dockApp(pid: 7401, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(401))
    }

    // 5. Re-clicking Dock icon of already-frontmost app with zero didActivate notifications still jumps & focuses.
    @Test func dockReclickOnAlreadyFrontmostAppStillSwitchesWorkspace() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 501, pid: 7501)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 502, pid: 7502)
        await reconcileAndWait(env.coord, focus: WindowID(502))

        // App 7501 is already frontmost (no didActivate will fire).
        env.frontmost.value = 7501
        try await clickDock(env, target: .dockApp(pid: 7501, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(501))
    }

    // 6. Minimized-only off-stage app: both dockApp click and dockMinimizedWindow + trackerWindowMinimized deminiaturize & switch.
    @Test func dockClickOnMinimizedOnlyOffStageAppDeminiaturizesAndSwitches() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 601, pid: 7601)
        env.coord.state.setMinimized(WindowID(601), true)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 602, pid: 7602)
        await reconcileAndWait(env.coord, focus: WindowID(602))

        // Part A: Clicking the app icon in Dock deminiaturizes 601 and switches to ws1.
        try await clickDock(env, target: .dockApp(pid: 7601, bundleID: nil))
        #expect(env.deminiaturizedCalls.value == [WindowID(601)])
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.state.windows[WindowID(601)]?.isMinimized == false)
        #expect(env.coord.observedFocus == WindowID(601))

        // Part B: Re-minimize 601, switch to ws2, click AXMinimizedWindowDockItem + OS fires trackerWindowMinimized(false).
        env.coord.state.setMinimized(WindowID(601), true)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord, focus: WindowID(602))
        env.coord.observedFocus = WindowID(602)
        try await clickDock(env, target: .dockMinimizedWindow(title: "Doc"))
        env.coord.trackerWindowMinimized(WindowID(601), minimized: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(601))
    }

    // 7. Zero-window app stays on current workspace; subsequent window creation follows normal rules.
    @Test func dockClickOnZeroWindowAppStaysOnCurrentWorkspaceAndRoutesNewWindowNormally() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 702, pid: 7702)
        await reconcileAndWait(env.coord, focus: WindowID(702))

        try await clickDock(env, target: .dockApp(pid: 7799, bundleID: "com.test.empty"))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.activatedCalls.value.isEmpty)

        // App subsequently creates a window -> assigned to active ws2 normally.
        let el = AXUIElementCreateApplication(7799)
        env.coord.tracker.registerElementForTesting(el, id: WindowID(799))
        env.coord.trackerWindowCreated(
            TrackedWindow(
                id: WindowID(799), pid: 7799, bundleID: "com.test.empty", element: el,
                frame: CGRect(x: 40, y: 60, width: 800, height: 600),
                isMinimized: false, isAppHidden: false, title: "New", isResizable: true
            )
        )
        #expect(env.coord.state.windows[WindowID(799)]?.workspace == env.ws2)
    }

    // 8. Dock drag (> 40pt) and long-press (> 500ms) are ignored.
    @Test func dockDragAndLongPressDoNotTriggerJump() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 801, pid: 7801)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 802, pid: 7802)
        await reconcileAndWait(env.coord, focus: WindowID(802))

        env.resolverHandler.value = { _, _, completion in completion(.dockApp(pid: 7801, bundleID: nil)) }

        // Drag > 40pt.
        env.mousePoint.value = CGPoint(x: 1568, y: 400)
        env.coord.mouseButton(down: true)
        try await Task.sleep(for: .milliseconds(10))
        env.mousePoint.value = CGPoint(x: 1568, y: 480)
        env.coord.mouseButton(down: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Long-press > dockClickMaxDuration.
        env.coord.dockClickMaxDuration = .milliseconds(40)
        env.mousePoint.value = CGPoint(x: 1568, y: 400)
        env.coord.mouseButton(down: true)
        try await Task.sleep(for: .milliseconds(60))
        env.coord.mouseButton(down: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
    }

    // 9. Fast Dock tap where mouseUp beats async AX hit-test still commits when resolver completes.
    @Test func fastDockTapWhereMouseUpPrecedesAsyncResolutionStillCommits() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 901, pid: 7901)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 902, pid: 7902)
        await reconcileAndWait(env.coord, focus: WindowID(902))

        let savedCompletion = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        env.resolverHandler.value = { _, _, completion in savedCompletion.value = completion }

        env.mousePoint.value = CGPoint(x: 1568, y: 400)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        savedCompletion.value?(.dockApp(pid: 7901, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(901))
    }

    // 10 & 11. Menu Bar AXMenuExtra click opening popup stays on current WS; second toggle-close click does not jump.
    @Test func menuBarClickOpeningPopupAndSecondToggleCloseClickStayOnCurrentWorkspace() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1001, pid: 8001, bundleID: "com.test.mb")
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1002, pid: 8002, bundleID: "com.test.other")
        await reconcileAndWait(env.coord, focus: WindowID(1002))
        env.coord.observedFocus = WindowID(1002)

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: 8001, bundleID: "com.test.mb") : nil)
        }

        // Click 1: opens popup -> stays on ws2.
        env.mousePoint.value = CGPoint(x: 1300, y: 16)
        env.popupPIDs.value = [8001]
        env.frontmost.value = 8001
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Click 2: toggle-close click while pre-click popup was present -> closes popup, must NOT jump to ws1.
        env.coord.mouseButton(down: true)
        env.popupPIDs.value = []
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
    }

    // 12. Menu Bar AXMenuExtra click with no popup (direct main-window raise, transient nil AXFocusedWindow, already-frontmost).
    @Test func menuBarClickWithNoPopupJumpsToAppWorkspaceWhenActivated() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1201, pid: 8201, bundleID: "com.test.directmb")
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1202, pid: 8202)
        await reconcileAndWait(env.coord, focus: WindowID(1202))
        #expect(env.coord.stageHiddenPIDs == [8201])

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: 8201, bundleID: "com.test.directmb") : nil)
        }
        env.mousePoint.value = CGPoint(x: 1320, y: 16)
        env.popupPIDs.value = []
        env.frontmost.value = 8201
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(1201))

        // Already-frontmost repeat click on ws2 also jumps back to ws1.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord, focus: WindowID(1202))
        env.coord.observedFocus = nil
        env.frontmost.value = 8201
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(1201))
    }

    // 13. Accessory tray helper sharing bundleID with managed .regular app.
    @Test func menuBarAccessoryHelperProtectsDropdownThenJumpsWhenMainWindowOpens() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        let mainPID: pid_t = 8301
        let helperPID: pid_t = 8399
        let bundle = "com.lemon.lvpro"

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1301, pid: mainPID, bundleID: bundle)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1302, pid: 8302)
        await reconcileAndWait(env.coord, focus: WindowID(1302))

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: helperPID, bundleID: bundle) : nil)
        }

        // Click helper tray icon -> helper shows popup -> stays on ws2.
        env.mousePoint.value = CGPoint(x: 1374, y: 16)
        env.popupPIDs.value = [helperPID]
        env.frontmost.value = helperPID
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // User picks "Open Main Window" inside helper menu -> popup closes & main app window focuses -> jumps to ws1!
        env.popupPIDs.value = []
        env.frontmost.value = mainPID
        // Even within < 0.6s programmaticUntil, trackerWindowFocused jumps cleanly.
        _ = env.coord.state.switchTo(env.ws2, now: Date())
        env.coord.trackerWindowFocused(WindowID(1301))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(1301))
    }

    // 14. Left-side menu bar item (resolved nil) and pure accessory utility with no matching regular app are ignored.
    @Test func leftMenuBarAndUnmatchedAccessoryExtraAreIgnored() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1401, pid: 8401, bundleID: "com.test.main")
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1402, pid: 8402)
        await reconcileAndWait(env.coord, focus: WindowID(1402))

        // Left-side menu item returns nil from resolver.
        env.resolverHandler.value = { _, _, completion in completion(nil) }
        env.mousePoint.value = CGPoint(x: 80, y: 16)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Pure accessory app with no managed regular windows.
        env.resolverHandler.value = { _, _, completion in
            completion(.menuBarExtra(rawPID: 9998, bundleID: "com.test.pureaccessory"))
        }
        env.mousePoint.value = CGPoint(x: 1380, y: 16)
        env.frontmost.value = 9998
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
    }

    // 15. WindowTracker bounded retry recovers focus when AXFocusedWindow is transiently nil.
    @Test func windowTrackerBoundedRetryRecoversFromTransientNilFocusedWindow() async throws {
        final class RecordingDelegate: WindowTrackerDelegate {
            var focused: [WindowID] = []
            var leftCalls = 0
            func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool) {}
            func trackerWindowCreated(_ window: TrackedWindow) {}
            func trackerWindowDestroyed(_ id: WindowID) {}
            func trackerWindowFocused(_ id: WindowID, source: WindowFocusSource) { focused.append(id) }
            func trackerWindowFrameChanged(_ id: WindowID) {}
            func trackerWindowMinimized(_ id: WindowID, minimized: Bool) {}
            func trackerWindowTitleChanged(_ id: WindowID) {}
            func trackerApplication(_ pid: pid_t, hidden: Bool) {}
            func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?) { leftCalls += 1 }
        }

        let tracker = WindowTracker()
        defer { tracker.stop() }
        let delegate = RecordingDelegate()
        tracker.delegate = delegate
        tracker.focusRetryDelay = 0.03

        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        let winEl = AXUIElementCreateApplication(pid)
        let wid = WindowID(4242)
        tracker.registerAppWindowForTesting(winEl, id: wid, app: app)
        tracker.frontmostPID = { pid }

        let attempts = Box(0)
        tracker.readMainWindowElement = { _ in nil }
        tracker.readFocusedWindowElement = { _, _ in
            attempts.value += 1
            return attempts.value >= 2 ? winEl : nil
        }

        tracker.reportFocus(of: pid)
        #expect(delegate.focused.isEmpty)
        #expect(delegate.leftCalls == 1)

        try await Task.sleep(for: .milliseconds(70))
        #expect(delegate.focused == [wid])
        #expect(attempts.value == 2)

        // Without a pending Dock action, normal focus reporting may use the main window.
        tracker.readFocusedWindowElement = { _, _ in nil }
        tracker.readMainWindowElement = { _ in winEl }
        tracker.reportFocus(of: pid)
        #expect(delegate.focused == [wid, wid])
        #expect(tracker.focusedManagedWindow(for: pid) == nil)
    }

    // Bug 1 regression: async AX resolution completing after popup opens must NOT misclassify popup as pre-click.
    @Test func asyncMenuBarResolutionAfterPopupOpensPreservesSubsequentMainWindowJump() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1601, pid: 8601, bundleID: "com.test.asyncmb")
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1602, pid: 8602)
        await reconcileAndWait(env.coord, focus: WindowID(1602))

        let savedCompletion = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        env.resolverHandler.value = { _, kind, completion in
            guard kind == .menuBar else { completion(nil); return }
            savedCompletion.value = completion
        }

        // At mouseDown, NO popup is open yet.
        env.mousePoint.value = CGPoint(x: 1320, y: 16)
        env.popupPIDs.value = []
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)

        // Popup appears while AX hit-test is still in flight, then AX completion arrives.
        env.popupPIDs.value = [8601]
        env.frontmost.value = 8601
        savedCompletion.value?(.menuBarExtra(rawPID: 8601, bundleID: "com.test.asyncmb"))
        #expect(env.coord.lastMenuBarExtraClick?.hadPreClickPopup == false)

        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // Popup closes and user opens main window inside < 0.6s programmaticUntil -> jumps cleanly to ws1.
        env.popupPIDs.value = []
        _ = env.coord.state.switchTo(env.ws2, now: Date())
        env.coord.trackerWindowFocused(WindowID(1601))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(1601))
    }

    // Bug 2 regression: OS echoing trackerWindowFocused for already-focused window must NOT re-arm pendingStageFocus or double-activate.
    @Test func echoingFocusOnAlreadyActivatedDockWindowDoesNotDoubleActivateOrRearmPendingFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1701, pid: 8701)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1702, pid: 8702)
        await reconcileAndWait(env.coord, focus: WindowID(1702))
        env.activatedCalls.value.removeAll()

        try await clickDock(env, target: .dockApp(pid: 8701, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(1701))
        #expect(env.activatedCalls.value == [8701])
        #expect(env.coord.pendingStageFocus?.window == WindowID(1701))

        // OS echoes focus for 1701 -> clears pendingStageFocus and must NOT re-activate or re-arm pendingStageFocus.
        env.coord.trackerWindowFocused(WindowID(1701))
        #expect(env.coord.pendingStageFocus == nil)
        #expect(env.activatedCalls.value == [8701])
    }

    // Bug 3 regression: clicking outside menu bar must NOT increment menuBarClickGeneration.
    @Test func nonMenuBarClickDoesNotIncrementMenuBarClickGeneration() throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        env.mousePoint.value = CGPoint(x: 1320, y: 16)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        let genAfterMenuBar = env.coord.menuBarClickGeneration
        #expect(genAfterMenuBar == 1)

        // Click normal window area -> menuBarClickGeneration must stay 1.
        env.mousePoint.value = CGPoint(x: 500, y: 400)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        #expect(env.coord.menuBarClickGeneration == genAfterMenuBar)
    }

    private func beginDeferredTap(_ e: Env) -> @MainActor (SystemClickTarget?) -> Void {
        let saved = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        e.resolverHandler.value = { _, _, done in saved.value = done }
        e.mousePoint.value = CGPoint(x: 1568, y: 400)
        e.coord.mouseButton(down: true)
        e.coord.mouseButton(down: false)
        return saved.value!
    }

    // Queue a read behind the submitted placements without triggering another layout.
    private func waitForPlacements(_ coord: Coordinator) async {
        await withCheckedContinuation { done in
            coord.supervisor.readFrames([]) { _ in done.resume() }
        }
    }

    @Test func dockAppClickWhileParkingKeepsTheRealFocusNotification() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let id = WindowID(101)
        let handoffs = Box<[pid_t]>([])
        c.relinquishFocusFromParkedApp = { handoffs.value.append($0) }
        c.probeMenuBarExtra = { _, done in done(true) }
        e.frontmost.value = 7101
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: id.rawValue, pid: 7101)
        _ = c.state.focusWindow(id)
        c.observedFocus = id
        await reconcileAndWait(c)

        c.select(e.ws2)
        #expect(c.supervisor.isPlacing(id))
        #expect(c.state.isFocusEcho(id, now: Date()))
        let resolve = beginDeferredTap(e)
        c.trackerWindowFocused(id)
        #expect(c.pendingDockClick?.deferredFocus?.window == id)
        resolve(.dockApp(pid: 7101, bundleID: nil))
        await waitForPlacements(c)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == id)
        #expect(handoffs.value.isEmpty)
    }

    enum DockRestoreOrder: CaseIterable {
        case resolveBeforeRestore, resolveAfterFocus, parkBeforeFocus, parkAfterFocus
    }

    @Test(arguments: DockRestoreOrder.allCases, [false, true])
    func dockThumbnailRestoreKeepsFocusWhileParking(order: DockRestoreOrder, sameTitle: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let id = WindowID(101)
        let handoffs = Box<[pid_t]>([])
        c.relinquishFocusFromParkedApp = { [weak c, weak e] pid in
            handoffs.value.append(pid)
            e?.frontmost.value = ProcessInfo.processInfo.processIdentifier
            c?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        }
        c.probeMenuBarExtra = { pid, done in done(pid == 7101) }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: id.rawValue, pid: 7101)
        c.cardTitles[id] = "README.md"
        c.state.setMinimized(id, true)
        // Keep a normal window so the app is already known to park on workspace switches.
        registerWindow(c, id: 104, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = sameTitle ? "README.md" : "Other"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        await reconcileAndWait(c)

        let resolve = beginDeferredTap(e)
        let thumbnail = SystemClickTarget.dockMinimizedWindow(title: "README.md")
        if order == .resolveBeforeRestore { resolve(thumbnail) }
        e.frontmost.value = 7101
        c.trackerWindowMinimized(id, minimized: false)
        if order == .parkBeforeFocus { await waitForPlacements(c) }

        // Only one AX notification arrives. The separate live focus query returns nil.
        try #require(e.frontmost.value == 7101)
        c.trackerWindowFocused(id)
        if order != .resolveBeforeRestore {
            #expect(c.pendingDockClick?.deferredFocus?.window == id)
            if order == .parkAfterFocus { await waitForPlacements(c) }
            resolve(thumbnail)
        }
        await waitForPlacements(c)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == id)
        #expect(e.activatedCalls.value == [7101])
        #expect(c.pendingDockMinimizedClick == nil)
        #expect(handoffs.value.isEmpty)
    }

    enum UnrelatedDockRestore: CaseIterable { case otherApp, expired, drag }

    @Test(arguments: UnrelatedDockRestore.allCases)
    func unrelatedDockRestoreDoesNotBlockParkedFocusHandoff(reason: UnrelatedDockRestore) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let handoffs = Box<[pid_t]>([])
        c.relinquishFocusFromParkedApp = { handoffs.value.append($0) }
        c.probeMenuBarExtra = { _, done in done(true) }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        registerWindow(c, id: 102, pid: reason == .otherApp ? 7102 : 7101)
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        await reconcileAndWait(c)

        e.resolverHandler.value = { _, _, _ in } // Dock hit testing is still pending.
        e.mousePoint.value = CGPoint(x: 1568, y: 400)
        c.mouseButton(down: true)
        if reason == .drag { e.mousePoint.value.y += 80 }
        c.mouseButton(down: false)
        if reason == .expired { c.dockClickResolveTimeout = .zero }
        e.frontmost.value = 7101
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        await waitForPlacements(c)
        #expect(handoffs.value == [7101])
    }

    @Test func recheckAXBeforeDockResolution() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        registerWindow(c, id: 103, pid: 7102)
        _ = c.state.focusWindow(WindowID(103))
        e.frontmost.value = 7102
        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowFocused(WindowID(101))
        finish(.dockApp(pid: 7101, bundleID: nil))
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
    }

    @Test func recheckSameTitleUnrelated() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.state.setMinimized(WindowID(101), true)
        c.cardTitles[WindowID(101)] = "README.md"
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.state.setMinimized(WindowID(102), true)
        c.cardTitles[WindowID(102)] = "README.md"
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7101
        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(e.activatedCalls.value.isEmpty)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
    }

    @Test func recheckEarlyRestoredClickRearmed() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.state.setMinimized(WindowID(101), true)
        c.cardTitles[WindowID(101)] = "Doc"
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.state.setMinimized(WindowID(102), true)
        c.cardTitles[WindowID(102)] = "Other"
        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        finish(.dockMinimizedWindow(title: nil))
        #expect(c.pendingDockMinimizedClick == nil)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
    }

    @Test func recheckSamePIDBackgroundRestore() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        _ = c.state.focusWindow(WindowID(102))
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
    }

    @Test func recheckExplicitTaskSelection() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        let finish = beginDeferredTap(e)
        c.selectTaskWindow(WindowID(102))
        #expect(c.state.focusedWindow == WindowID(102))
        finish(.dockApp(pid: 7101, bundleID: nil))
        #expect(c.state.activeWorkspace[1] == e.ws2)
    }

    @Test func recheckMinimizedAppActivationEcho() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 103, pid: 7103)
        try await clickDock(e, target: .dockApp(pid: 7101, bundleID: nil))
        #expect(e.activatedCalls.value == [7101])
        e.mousePoint.value = CGPoint(x: 450, y: 450)
        c.mouseButton(down: true)
        c.mouseButton(down: false)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        #expect(c.state.focusedWindow == WindowID(103))
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(e.activatedCalls.value == [7101])
        #expect(c.state.focusedWindow == WindowID(103))
    }

    @Test func recheckHiddenRestoreBeforeUnhide() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.state.setMinimized(WindowID(101), true)
        c.state.setAppHidden(pid: 7101, true)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7102)
        e.frontmost.value = 7101
        try await clickDock(e, target: .dockMinimizedWindow(title: nil))
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerApplication(7101, hidden: false)
        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
    }

    @Test func verifyNilHitMustNotReplayStaleFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        e.frontmost.value = 7102
        c.trackerWindowFocused(WindowID(102))
        #expect(c.observedFocus == WindowID(102))
        finish(nil)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
    }

    @Test func verifyResolvedBeforeMouseUp() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        registerWindow(c, id: 103, pid: 7102)
        _ = c.state.focusWindow(WindowID(103))
        e.frontmost.value = 7102
        e.resolverHandler.value = { _, _, done in done(.dockApp(pid: 7101, bundleID: nil)) }
        e.mousePoint.value = CGPoint(x: 1568, y: 400)
        c.mouseButton(down: true)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowFocused(WindowID(101))
        c.mouseButton(down: false)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
    }

    @Test func verifyThumbnailFollowedByAXConfirmation() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Target document"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7101)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))
        try await clickDock(e, target: .dockMinimizedWindow(title: "Target document"))
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.state.focusedWindow == WindowID(101))
    }

    @Test func verifyWrongSameTitleFrontmostAtDown() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7102)
        e.frontmost.value = 7102
        c.trackerWindowFocused(WindowID(103))
        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
    }

    @Test func verifyDeferredFocusMustRespectOriginalEchoWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7102)
        e.frontmost.value = 7102
        let finish = beginDeferredTap(e)
        c.trackerWindowFocused(WindowID(101))
        try await Task.sleep(for: .milliseconds(680))
        finish(nil)
        #expect(c.state.activeWorkspace[1] == e.ws2)
    }

    @Test func thumbnailReverseOrderFocusBeforeResolveCompletes() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Target document"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7101)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))

        let finish = beginDeferredTap(e)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowFocused(WindowID(101))
        finish(.dockMinimizedWindow(title: "Target document"))

        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.state.focusedWindow == WindowID(101))
        #expect(e.activatedCalls.value == [7101])
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func thumbnailReverseOrderDeminiaturizeBeforeResolveThenFocusConfirm() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Target document"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7101)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))

        let finish = beginDeferredTap(e)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        finish(.dockMinimizedWindow(title: "Target document"))
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.pendingDockMinimizedClick != nil)

        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.state.focusedWindow == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func leavingManagedWindowsDiscardsDeferredDockFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        c.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        finish(nil)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == nil)
    }

    @Test func cancelledDockDragReplayRespectsOriginalEchoWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7102)
        let saved = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        e.resolverHandler.value = { _, _, done in saved.value = done }
        e.mousePoint.value = CGPoint(x: 1568, y: 400)
        c.mouseButton(down: true)
        c.trackerWindowFocused(WindowID(101))
        try await Task.sleep(for: .milliseconds(650))
        e.mousePoint.value = CGPoint(x: 1568, y: 480)
        c.mouseButton(down: false)
        saved.value?(.dockApp(pid: 7101, bundleID: nil))
        #expect(c.state.activeWorkspace[1] == e.ws2)
    }

    @Test func review4LiveAXTargetWithoutSecondNotification() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Target document"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: Date())
        registerWindow(c, id: 102, pid: 7101)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))
        try await clickDock(e, target: .dockMinimizedWindow(title: "Target document"))
        // AX already returns the clicked window at restore time. No second focus event.
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review4SameAppTitlesDeferredFocusWins() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerWindowFocused(WindowID(101))
        // A second document restores without a focus notification. AX now returns nil.
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
    }

    @Test func review4AmbiguousRestoreDoesNotUseFrontmostPIDAlone() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: .distantPast)
        registerWindow(c, id: 103, pid: 7102)
        e.frontmost.value = 7102
        c.trackerFocusLeftManagedWindows(dialogOwnerPID: 7102)
        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        // The original frontmost process restores its other document in the background.
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.observedDialogPID == 7102)
    }

    @Test func review4SameAppTitlesResolveBeforeRestoreThenFocusWins() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        e.frontmost.value = 7101
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(c.pendingDockMinimizedClick != nil)

        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review4SameAppTitlesBothRestoreBeforeResolveWithoutFocusWaitsForFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(c.pendingDockMinimizedClick != nil)

        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review4AmbiguousRestoreBeforeDockResolveKeepsDialogFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: .distantPast)
        registerWindow(c, id: 103, pid: 7102)
        e.frontmost.value = 7102
        c.trackerFocusLeftManagedWindows(dialogOwnerPID: 7102)

        let finish = beginDeferredTap(e)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.observedDialogPID == 7102)

        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(c.observedDialogPID == 7102)

        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
    }

    @Test func review5BackgroundRestoreWithoutAnyClick() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Document A"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        e.frontmost.value = 7102
        c.trackerWindowFocused(WindowID(102))
        // The background application's AXMainWindow still identifies its own document.
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
    }

    @Test func review5BackgroundRestoreDuringNonDockClick() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Document A"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        e.frontmost.value = 7102
        c.trackerWindowFocused(WindowID(102))
        // The background application's AXMainWindow still identifies its own document.
        e.focusedWindowByPID.value[7101] = WindowID(101)
        let finish = beginDeferredTap(e)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        finish(nil)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
    }

    @Test func review5ForegroundConfirmationBeatsBackgroundMainWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7101)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(103))
        let finish = beginDeferredTap(e)
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerWindowFocused(WindowID(101))
        // The other process never became frontmost, but also reports its local main window.
        e.focusedWindowByPID.value[7102] = WindowID(102)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(e.activatedCalls.value == [7101])
    }

    @Test func review5FocusBeforeResolveBeforeRestore() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        // The focus notification arrives before the model has processed deminiaturization.
        c.trackerWindowFocused(WindowID(101))
        finish(.dockMinimizedWindow(title: "README.md"))
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review5BackgroundMainWindowBeforeForegroundRestoreDoesNotConsumeClick() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7101)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(103))

        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        // Background process restores first with its own AXMainWindow while 7101 remains frontmost.
        e.focusedWindowByPID.value[7102] = WindowID(102)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.pendingDockMinimizedClick != nil)

        // Foreground target restores with AX confirmation -> consumes click and switches to ws1.
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review5ResolveBeforeFocusBeforeRestoreCompletes() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review5LaterFocusInvalidatesCarriedConfirmedFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        let finish = beginDeferredTap(e)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.pendingDockMinimizedClick?.confirmedFocus?.window == WindowID(101))

        // A later focus event supersedes the carried focus before any deminiaturize arrives.
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        #expect(c.pendingDockMinimizedClick?.confirmedFocus == nil)

        e.frontmost.value = 7101
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(c.pendingDockMinimizedClick != nil)
    }

    @Test func review6UnrelatedFocusBeforeResolution() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Target document"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "Previous document"
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        let finish = beginDeferredTap(e)
        // The app activates and briefly reports its non-minimized main window.
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))
        finish(.dockMinimizedWindow(title: "Target document"))
        // AX now confirms the clicked window, without another focus notification.
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review6UnknownFrontDoesNotConfirmBackgroundMainWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        e.frontmost.value = nil
        e.focusedWindowByPID.value[7102] = WindowID(102)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.pendingDockMinimizedClick != nil)
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(e.activatedCalls.value == [7101])
    }

    @Test func review6UnknownFrontTwoLocalMainWindowsWaitForFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        let finish = beginDeferredTap(e)
        e.frontmost.value = nil
        e.focusedWindowByPID.value[7101] = WindowID(101)
        e.focusedWindowByPID.value[7102] = WindowID(102)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(e.activatedCalls.value.isEmpty)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(e.activatedCalls.value == [7101])
    }

    @Test func review6UnknownFrontRestoreBeforeResolveStillWaitsForForegroundTarget() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        let finish = beginDeferredTap(e)
        e.frontmost.value = nil
        e.focusedWindowByPID.value[7102] = WindowID(102)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.pendingDockMinimizedClick != nil)

        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(e.activatedCalls.value == [7101])
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review6UnrelatedNonMinimizedFocusAfterResolveDoesNotBlockLiveAXTarget() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "Target document"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "Previous document"
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        try await clickDock(e, target: .dockMinimizedWindow(title: "Target document"))
        e.frontmost.value = 7101
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowFocused(WindowID(102))
        #expect(c.pendingDockMinimizedClick?.confirmedFocus == nil)

        e.focusedWindowByPID.value[7101] = WindowID(101)
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test(arguments: [false, true])
    func review7ConfirmedTargetSurvivesMainWindowFallback(focusBeforeResolution: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        let target = AXUIElementCreateApplication(7101)
        let other = AXUIElementCreateApplication(7102)
        for (workspace, rawID, element) in [(e.ws1, UInt32(101), target), (e.ws2, UInt32(102), other)] {
            _ = c.state.switchTo(workspace, now: .distantPast)
            registerWindow(c, id: rawID, pid: pid)
            let id = WindowID(rawID)
            c.tracker.registerAppWindowForTesting(element, id: id, app: app)
            c.cardTitles[id] = "README.md"
            c.state.setMinimized(id, true)
        }
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))

        // Exercise both the notification path and the live query with distinct AX attributes.
        let focused = Box<AXUIElement?>(target)
        c.tracker.delegate = c
        c.tracker.frontmostPID = { e.frontmost.value }
        c.tracker.readFocusedWindowElement = { _, _ in focused.value }
        c.tracker.readMainWindowElement = { _ in other }
        c.focusedManagedWindowForPID = { [weak c] pid in c?.tracker.focusedManagedWindow(for: pid) }
        let finish = beginDeferredTap(e)
        e.frontmost.value = pid
        if focusBeforeResolution { c.tracker.reportFocus(of: pid) }
        finish(.dockMinimizedWindow(title: "README.md"))
        if !focusBeforeResolution { c.tracker.reportFocus(of: pid) }
        #expect(c.pendingDockMinimizedClick?.confirmedFocus?.window == WindowID(101))

        focused.value = nil
        c.tracker.reportFocus(of: pid)
        #expect(c.focusedManagedWindowForPID(pid) == nil)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(e.activatedCalls.value.isEmpty)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(c.pendingDockMinimizedClick?.confirmedFocus?.window == WindowID(101))

        focused.value = target
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws1)
        #expect(c.observedFocus == WindowID(101))
        #expect(e.activatedCalls.value == [pid])
        #expect(c.pendingDockMinimizedClick == nil)
    }

    enum DockFocusPhase: CaseIterable {
        case idle, resolving, appResolved, otherWorkspace, thumbnail, confirmedThumbnail, realFocus
    }

    @Test(arguments: DockFocusPhase.allCases)
    func unrelatedMainWindowDuringDockClick(phase: DockFocusPhase) throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        let targetPID: pid_t = pid == 7101 ? 7102 : 7101
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: targetPID, bundleID: "test.target")
        c.cardTitles[WindowID(101)] = "Document A"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: pid)
        registerWindow(c, id: 103, pid: pid)
        c.state.setMinimized(WindowID(103), true)
        if phase == .otherWorkspace { _ = c.state.switchTo(e.ws3, now: .distantPast) }

        let main = AXUIElementCreateApplication(pid)
        c.tracker.registerAppWindowForTesting(main, id: WindowID(102), app: app)
        c.tracker.delegate = c
        c.tracker.frontmostPID = c.frontmostPID
        c.tracker.readFocusedWindowElement = { _, _ in phase == .realFocus ? main : nil }
        c.tracker.readMainWindowElement = { _ in main }
        e.frontmost.value = targetPID
        switch phase {
        case .idle:
            break
        case .resolving:
            _ = beginDeferredTap(e)
        case .appResolved, .otherWorkspace:
            e.mousePoint.value = CGPoint(x: 1568, y: 400)
            let rawPID: pid_t = phase == .appResolved ? targetPID : (pid == 7999 ? 7998 : 7999)
            e.resolverHandler.value = { _, _, done in done(.dockApp(pid: rawPID, bundleID: "test.target")) }
            c.mouseButton(down: true)
            #expect(c.pendingDockClick?.resolved == true)
            #expect(!c.tracker.allowsMainWindowFallback(targetPID, nil))
        case .thumbnail, .confirmedThumbnail, .realFocus:
            beginDeferredTap(e)(.dockMinimizedWindow(title: "Document A"))
            if phase != .thumbnail {
                c.trackerWindowFocused(WindowID(101))
                #expect(c.pendingDockMinimizedClick?.confirmedFocus?.window == WindowID(101))
                #expect(!c.tracker.allowsMainWindowFallback(targetPID, nil))
            }
        }
        e.frontmost.value = pid
        c.tracker.reportFocus(of: pid)
        #expect(c.observedFocus == WindowID(102))
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(e.activatedCalls.value.isEmpty)
    }

    @Test func mainWindowAloneCannotConfirmAmbiguousDockRestore() throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        for (workspace, rawID) in [(e.ws1, UInt32(101)), (e.ws2, UInt32(102))] {
            _ = c.state.switchTo(workspace, now: .distantPast)
            registerWindow(c, id: rawID, pid: pid)
            c.cardTitles[WindowID(rawID)] = "README.md"
            c.state.setMinimized(WindowID(rawID), true)
        }
        _ = c.state.switchTo(e.ws3, now: .distantPast)
        let main = AXUIElementCreateApplication(pid)
        c.tracker.registerAppWindowForTesting(main, id: WindowID(102), app: app)
        c.tracker.delegate = c
        c.tracker.frontmostPID = c.frontmostPID
        c.tracker.readFocusedWindowElement = { _, _ in nil }
        c.tracker.readMainWindowElement = { _ in main }
        let finish = beginDeferredTap(e)
        e.frontmost.value = pid
        c.tracker.reportFocus(of: pid)
        #expect(c.pendingDockClick?.deferredFocus == nil)
        finish(.dockMinimizedWindow(title: "README.md"))
        c.tracker.reportFocus(of: pid)
        #expect(c.pendingDockMinimizedClick?.confirmedFocus == nil)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        c.tracker.reportFocus(of: pid)
        #expect(c.state.activeWorkspace[1] == e.ws3)
        #expect(c.pendingDockMinimizedClick != nil)
        #expect(e.activatedCalls.value.isEmpty)

        c.tracker.readFocusedWindowElement = { _, _ in main }
        c.tracker.reportFocus(of: pid)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.pendingDockMinimizedClick == nil)
        #expect(e.activatedCalls.value == [pid])
    }

    enum LaterFocus: CaseIterable { case none, mainOnly, activeMain, focused }

    @Test(arguments: LaterFocus.allCases)
    func unresolvedDockTapPreservesRealFocusOverUnrelatedMainWindow(later: LaterFocus) throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let appB = NSRunningApplication.current
        let b = appB.processIdentifier
        let a: pid_t = b == 7101 ? 7102 : 7101
        for (ws, rawID) in [(e.ws1, UInt32(101)), (e.ws2, UInt32(102))] {
            _ = c.state.switchTo(ws, now: .distantPast)
            registerWindow(c, id: rawID, pid: a)
            c.cardTitles[WindowID(rawID)] = "README.md"
            c.state.setMinimized(WindowID(rawID), true)
        }
        if later == .activeMain { _ = c.state.switchTo(e.ws3, now: .distantPast) }
        registerWindow(c, id: 104, pid: b)
        let other = AXUIElementCreateApplication(b)
        c.tracker.registerAppWindowForTesting(other, id: WindowID(104), app: appB)
        c.tracker.delegate = c
        c.tracker.frontmostPID = c.frontmostPID
        c.tracker.readFocusedWindowElement = { _, _ in later == .focused ? other : nil }
        c.tracker.readMainWindowElement = { _ in other }
        _ = c.state.switchTo(e.ws3, now: .distantPast)
        e.frontmost.value = b
        let finish = beginDeferredTap(e)
        e.frontmost.value = a
        c.trackerWindowFocused(WindowID(101))
        #expect(c.pendingDockClick?.deferredFocus?.window == WindowID(101))
        if later != .none {
            e.frontmost.value = b
            c.tracker.reportFocus(of: b)
        }
        let newerRealFocus = later == .focused
        if later == .activeMain { #expect(c.observedFocus == WindowID(104)) }
        #expect(c.pendingDockClick?.deferredFocus?.source == .focusedWindow)
        #expect(c.pendingDockClick?.deferredFocus?.window == WindowID(newerRealFocus ? 104 : 101))
        e.frontmost.value = a
        finish(.dockMinimizedWindow(title: "README.md"))
        #expect(c.pendingDockMinimizedClick?.confirmedFocus?.window == (newerRealFocus ? nil : WindowID(101)))
        if later == .activeMain {
            e.frontmost.value = b
            c.tracker.reportFocus(of: b)
            #expect(c.pendingDockMinimizedClick?.confirmedFocus?.window == WindowID(101))
            e.frontmost.value = a
        }
        c.trackerWindowMinimized(WindowID(101), minimized: false)
        #expect(c.state.activeWorkspace[1] == (newerRealFocus ? e.ws3 : e.ws1))
        #expect(e.activatedCalls.value == (newerRealFocus ? [] : [a]))
        #expect((c.pendingDockMinimizedClick != nil) == newerRealFocus)
    }

    @Test func mainWindowFallbackStillReplaysWhenDockHitMisses() throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        let main = AXUIElementCreateApplication(pid)
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: pid)
        c.tracker.registerAppWindowForTesting(main, id: WindowID(101), app: app)
        c.tracker.delegate = c
        c.tracker.frontmostPID = c.frontmostPID
        c.tracker.readFocusedWindowElement = { _, _ in nil }
        c.tracker.readMainWindowElement = { _ in main }
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        let finish = beginDeferredTap(e)
        e.frontmost.value = pid
        c.tracker.reportFocus(of: pid)
        #expect(c.pendingDockClick?.deferredFocus?.source == .mainWindow)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        finish(nil)
        #expect(c.observedFocus == WindowID(101))
        #expect(c.state.activeWorkspace[1] == e.ws1)
    }

    @Test func review7NewFocusWins() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        c.cardTitles[WindowID(101)] = "README.md"
        c.state.setMinimized(WindowID(101), true)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7101)
        c.cardTitles[WindowID(102)] = "README.md"
        c.state.setMinimized(WindowID(102), true)
        _ = c.state.switchTo(e.ws3, now: Date())
        registerWindow(c, id: 103, pid: 7103)
        e.frontmost.value = 7103
        c.trackerWindowFocused(WindowID(103))
        try await clickDock(e, target: .dockMinimizedWindow(title: "README.md"))
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        c.trackerWindowFocused(WindowID(102))
        e.focusedWindowByPID.value[7101] = WindowID(102)
        c.trackerWindowMinimized(WindowID(102), minimized: false)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(c.observedFocus == WindowID(102))
        #expect(c.pendingDockMinimizedClick == nil)
    }

    @Test func review7DockModifierClicks() throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let cases: [(NSEvent.ModifierFlags, NSEvent.ModifierFlags)] = [
            (.command, .command), (.option, .option), (.control, .control),
            ([.option, .command], [.option, .command]), (.command, []), ([], .option), ([], []),
        ]
        for (down, up) in cases {
            let e = try makeEnv()
            let c = e.coord
            defer { c.shutdown() }
            _ = c.state.switchTo(e.ws1, now: .distantPast)
            registerWindow(c, id: 101, pid: 7101)
            _ = c.state.switchTo(e.ws2, now: .distantPast)
            registerWindow(c, id: 102, pid: 7102)
            e.frontmost.value = 7102
            let pid: pid_t = down == .option ? 7102 : 7101
            e.resolverHandler.value = { _, _, done in done(.dockApp(pid: pid, bundleID: nil)) }
            e.mousePoint.value = CGPoint(x: 1568, y: 400)
            for (type, flags) in [(NSEvent.EventType.leftMouseDown, down), (.leftMouseUp, up)] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: e.mousePoint.value, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
                c.monitoredMouseEvent(event)
            }
            #expect(c.press == nil)
            #expect(c.pendingDockClick == nil)
            if down.isEmpty && up.isEmpty {
                #expect(e.activatedCalls.value == [7101])
            } else {
                #expect(e.activatedCalls.value.isEmpty)
                #expect(c.state.activeWorkspace[1] == e.ws2)
            }
        }
    }

    @Test func modifiedMouseUpCancelsDelayedDockHit() throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let e = try makeEnv()
        let c = e.coord
        defer { c.shutdown() }
        _ = c.state.switchTo(e.ws1, now: .distantPast)
        registerWindow(c, id: 101, pid: 7101)
        _ = c.state.switchTo(e.ws2, now: .distantPast)
        registerWindow(c, id: 102, pid: 7102)
        let saved = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        e.resolverHandler.value = { _, _, done in saved.value = done }
        e.mousePoint.value = CGPoint(x: 1568, y: 400)
        c.mouseButton(down: true)
        e.frontmost.value = 7101
        c.trackerWindowFocused(WindowID(101))
        c.mouseButton(down: false, modifiers: .command)
        let finish = try #require(saved.value)
        finish(.dockApp(pid: 7101, bundleID: nil))
        #expect(c.press == nil)
        #expect(c.state.activeWorkspace[1] == e.ws2)
        #expect(e.activatedCalls.value.isEmpty)
    }

    // Live macOS read-only verification against real Dock, Menu Bar, and WindowServer.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERSTAGE_E2E"] == "1", "set BETTERSTAGE_E2E=1 to run"))
    func liveMacOSDockMenuBarAndWindowServerConsistency() throws {
        try #require(AXIsProcessTrusted(), "Accessibility permission required for live AX verification")
        let displays = Displays.current()
        try #require(!displays.isEmpty)
        let ownPID = ProcessInfo.processInfo.processIdentifier

        // 1. Verify live Dock items via AXUIElementCopyElementAtPosition + isPointNearDock.
        let dockApp = try #require(NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.dock" })
        let dockEl = AXUIElementCreateApplication(dockApp.processIdentifier)
        var childrenRef: CFTypeRef?
        try #require(AXUIElementCopyAttributeValue(dockEl, kAXChildrenAttribute as CFString, &childrenRef) == .success)
        let lists = (childrenRef as? [AXUIElement] ?? []).filter { $0.role == kAXListRole }
        let items = lists.flatMap { $0.elements(kAXChildrenAttribute) }
        try #require(!items.isEmpty)

        var resolvedDockApps = 0
        var checkedNonAppDockItems = 0
        for item in items {
            guard let rect = item.frame, rect.width > 4, rect.height > 4 else { continue }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            #expect(ScreenWindows.isPointNearDock(center, displays: displays) == true)
            let target = SystemClickResolver.resolveSync(at: center, kind: .dock, ownPID: ownPID)
            if item.subrole == "AXApplicationDockItem" && item.bool("AXIsApplicationRunning") == true {
                if case .dockApp(let pid, _) = target {
                    let app = NSRunningApplication(processIdentifier: pid)
                    #expect(app != nil)
                    #expect(app?.activationPolicy == .regular)
                    #expect(app?.isTerminated == false)
                    resolvedDockApps += 1
                }
            } else if item.subrole == "AXSeparatorDockItem" || item.subrole == "AXTrashDockItem" {
                #expect(target == nil)
                checkedNonAppDockItems += 1
            }
        }
        #expect(resolvedDockApps >= 1)
        #expect(checkedNonAppDockItems >= 1)

        // 2. Verify left-side menu bar item returns nil and real AXMenuExtra items resolve properly.
        let mainCandidate = displays.first(where: \.isMain)
        let mainDisplay = try #require(mainCandidate)
        let leftMenuPoint = CGPoint(x: mainDisplay.frame.minX + 24, y: mainDisplay.frame.minY + 14)
        #expect(ScreenWindows.isPointInMenuBar(leftMenuPoint, displays: displays) == true)
        #expect(ScreenWindows.isPointNearDock(leftMenuPoint, displays: displays) == false)
        #expect(SystemClickResolver.resolveSync(at: leftMenuPoint, kind: .menuBar, ownPID: ownPID) == nil)

        var resolvedMenuBarExtras = 0
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.processIdentifier != ownPID {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            guard let extrasBar = appEl.element("AXExtrasMenuBar") else { continue }
            for extra in extrasBar.elements(kAXChildrenAttribute) {
                guard let rect = extra.frame, rect.width > 4, rect.height > 4 else { continue }
                let center = CGPoint(x: rect.midX, y: rect.midY)
                guard ScreenWindows.isPointInMenuBar(center, displays: displays) else { continue }
                if case .menuBarExtra(let rawPID, _) = SystemClickResolver.resolveSync(at: center, kind: .menuBar, ownPID: ownPID) {
                    #expect(rawPID == app.processIdentifier)
                    resolvedMenuBarExtras += 1
                }
            }
        }
        #expect(resolvedMenuBarExtras >= 1)

        // 3. Verify live WindowServer/AX/NSWorkspace consistency on current frontmost window (read-only).
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular,
           let focusedEl = AXUIElementCreateApplication(front.processIdentifier).element(kAXFocusedWindowAttribute),
           let focusedID = WindowIdentity.windowID(of: focusedEl, pid: front.processIdentifier),
           let axFrame = focusedEl.frame {
            let cgFrames = ScreenWindows.onscreenFrames(for: [WindowID(focusedID)])
            if let cgFrame = cgFrames[WindowID(focusedID)] {
                #expect(axFrame.isAlmostEqual(to: cgFrame, tolerance: 4))
            }
        }
    }

    // Review #1: Stale background AXFocusedWindow/AXMainWindow must NOT override active workspace priority.
    @Test func dockClickIgnoresStaleBackgroundAXFocusedWindowAndStaysInActiveWorkspace() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 201, pid: 7201)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 202, pid: 7201)
        registerWindow(env.coord, id: 203, pid: 7202)
        await reconcileAndWait(env.coord, focus: WindowID(203))
        env.frontmost.value = 7202
        env.coord.observedFocus = WindowID(203)

        // Background AX reports stale 201 (ws1) even though active ws2 has 202 of pid 7201.
        env.focusedWindowByPID.value[7201] = WindowID(201)
        try await clickDock(env, target: .dockApp(pid: 7201, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedFocus == WindowID(202))

        // Stale OS focus echo for 201 right after Dock activation must NOT yank to ws1.
        env.coord.trackerWindowFocused(WindowID(201))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedFocus == WindowID(202))
    }

    // Review #2: Minimized Dock click is title-bound and single-consumed so unrelated background deminiaturize won't steal focus.
    @Test func dockMinimizedClickIsBoundAndSingleConsumed() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 611, pid: 7611)
        env.coord.cardTitles[WindowID(611)] = "Doc A"
        env.coord.state.setMinimized(WindowID(611), true)

        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 612, pid: 7612)
        registerWindow(env.coord, id: 613, pid: 7613)
        env.coord.cardTitles[WindowID(613)] = "Doc B"
        env.coord.state.setMinimized(WindowID(613), true)
        await reconcileAndWait(env.coord, focus: WindowID(612))
        env.frontmost.value = 7612
        env.coord.observedFocus = WindowID(612)

        // Click Dock thumbnail for "Doc A"; while pending, background "Doc B" deminiaturizes -> ignored & does NOT consume "Doc A".
        try await clickDock(env, target: .dockMinimizedWindow(title: "Doc A"))
        env.coord.trackerWindowMinimized(WindowID(613), minimized: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedFocus == WindowID(612))

        // Now "Doc A" deminiaturizes -> consumes click and switches to ws1 focusing 611.
        env.coord.trackerWindowMinimized(WindowID(611), minimized: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(611))
        let activationsAfterA = env.activatedCalls.value.count

        // Re-minimize 613 on ws2 and deminiaturize it in background immediately (< 1.5s) -> must NOT steal focus from A on ws1!
        env.coord.state.setMinimized(WindowID(613), true)
        env.coord.trackerWindowMinimized(WindowID(613), minimized: false)
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(611))
        #expect(env.activatedCalls.value.count == activationsAfterA)
    }

    // Review #3: Minimized Dock click inside < 0.6s programmaticUntil works when mouseUp + deminiaturize + focus arrive BEFORE async resolver.
    @Test func dockMinimizedClickDuringProgrammaticWindowHandlesEarlyDeminiaturizeBeforeResolver() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: Date())
        registerWindow(env.coord, id: 621, pid: 7621)
        env.coord.cardTitles[WindowID(621)] = "Slow Doc"
        env.coord.state.setMinimized(WindowID(621), true)

        // Switch to ws2 setting programmaticUntil = now + 0.6s.
        _ = env.coord.state.switchTo(env.ws2, now: Date())
        registerWindow(env.coord, id: 622, pid: 7622)
        await reconcileAndWait(env.coord, focus: WindowID(622))
        env.frontmost.value = 7622
        env.coord.observedFocus = WindowID(622)
        env.activatedCalls.value.removeAll()

        let savedCompletion = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        env.resolverHandler.value = { _, kind, completion in
            guard kind == .dock else { completion(nil); return }
            savedCompletion.value = completion
        }

        // mouseDown -> mouseUp -> OS deminiaturize + focus arrive while programmaticUntil blocks noteFocus and resolver is still in flight.
        env.mousePoint.value = CGPoint(x: 1568, y: 400)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        env.coord.trackerWindowMinimized(WindowID(621), minimized: false)
        env.coord.trackerWindowFocused(WindowID(621))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.activatedCalls.value.isEmpty)

        // Async resolver finishes -> switches to ws1 and activates 7621 exactly once.
        savedCompletion.value?(.dockMinimizedWindow(title: "Slow Doc"))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(621))
        #expect(env.activatedCalls.value == [7621])
    }

    // Review #4: Stale Menu Bar click is cleared when workspace switches or a subsequent Menu Bar click resolves nil.
    @Test func staleMenuBarClickInvalidatedAfterWorkspaceSwitchAndNilClick() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1801, pid: 8801, bundleID: "com.test.mb1")
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1802, pid: 8802)
        await reconcileAndWait(env.coord, focus: WindowID(1802))

        // Click 1: Menu Bar extra of 8801 without pre-click popup, then popup opens -> stays on ws2.
        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: 8801, bundleID: "com.test.mb1") : nil)
        }
        env.mousePoint.value = CGPoint(x: 1320, y: 16)
        env.popupPIDs.value = []
        env.coord.mouseButton(down: true)
        env.popupPIDs.value = [8801]
        env.frontmost.value = 8801
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)

        // User switches to ws3, then clicks Menu Bar item that resolves nil (e.g. left menu / system item).
        env.coord.select(env.ws3)
        env.popupPIDs.value = []
        env.resolverHandler.value = { _, _, completion in completion(nil) }
        env.mousePoint.value = CGPoint(x: 80, y: 16)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        #expect(env.coord.lastMenuBarExtraClick == nil)

        // Old 8801 focus event during programmaticUntil must NOT bypass programmaticUntil using stale Click 1.
        env.coord.trackerWindowFocused(WindowID(1801))
        #expect(env.coord.state.activeWorkspace[1] == env.ws3)
    }

    // Review #5: Subsequent workspace command or resolve timeout invalidates pending async Dock callback.
    @Test func pendingDockCallbackInvalidatedByWorkspaceCommandAndTimeout() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1901, pid: 8901)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 1902, pid: 8902)
        await reconcileAndWait(env.coord, focus: WindowID(1902))

        let savedCompletion = Box<(@MainActor (SystemClickTarget?) -> Void)?>(nil)
        env.resolverHandler.value = { _, _, completion in savedCompletion.value = completion }

        // Case A: User clicks Dock, releases mouse, then explicitly switches to ws3 via perform/select before AX resolves.
        env.mousePoint.value = CGPoint(x: 1568, y: 400)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        env.coord.perform(.switchTo(env.ws3))
        #expect(env.coord.state.activeWorkspace[1] == env.ws3)

        savedCompletion.value?(.dockApp(pid: 8901, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws3)

        // Case B: Timeout guard drops stale AX callback that finishes long after mouseUp.
        env.coord.dockClickResolveTimeout = .milliseconds(30)
        env.mousePoint.value = CGPoint(x: 1568, y: 400)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        try await Task.sleep(for: .milliseconds(50))
        savedCompletion.value?(.dockApp(pid: 8901, bundleID: nil))
        #expect(env.coord.state.activeWorkspace[1] == env.ws3)
    }

    // Review #6 (Coordinator): applySettings preserves cross-workspace focus recency for subsequent Dock activation.
    @Test func applySettingsPreservesCrossWorkspaceFocusRecencyForDockActivation() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        SettingsStore.demo = try JSONDecoder().decode(
            StoredSettings.self,
            from: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"},{"name":"Three"}]}"#.utf8)
        )

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2001, pid: 9001)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2002, pid: 9001)

        // Focus 2001 (ws1), then 2002 (ws2), then move to ws3 (no 9001 windows).
        _ = env.coord.state.noteFocus(WindowID(2001), now: Date(timeIntervalSince1970: 100))
        _ = env.coord.state.noteFocus(WindowID(2002), now: Date(timeIntervalSince1970: 101))
        _ = env.coord.state.switchTo(env.ws3, now: Date(timeIntervalSince1970: 102))
        await reconcileAndWait(env.coord)

        env.coord.applySettings()

        // Dock click with nil AX focus must still jump to ws2 (2002), not fall back to ws1 (2001).
        try await clickDock(env, target: .dockApp(pid: 9001, bundleID: nil))
        let activeAfter = env.coord.state.activeWorkspace[1].flatMap { env.coord.state.workspace($0)?.index }
        #expect(activeAfter == 2)
        #expect(env.coord.observedFocus == WindowID(2002))
    }

    @Test func toggleCloseActivatingMenuBarPanelSuppressesOffStageJumpAndRestoresActiveFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9101) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2101, pid: 9101)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2102, pid: 9102)
        _ = env.coord.state.focusWindow(WindowID(2102))
        await reconcileAndWait(env.coord, focus: WindowID(2102))
        env.coord.observedFocus = WindowID(2102)
        env.frontmost.value = 9102
        env.activatedCalls.value.removeAll()

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: 9101, bundleID: nil) : nil)
        }
        env.mousePoint.value = CGPoint(x: 1320, y: 16)

        // Click 1 opens popup (dialog owner becomes 9101, observedFocus nil).
        env.popupPIDs.value = [9101]
        env.frontmost.value = 9101
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: 9101)
        try await Task.sleep(for: .milliseconds(30))

        // Click 2 toggle-closes popup (hadPreClickPopup == true via observedDialogPID/popupPIDs).
        env.coord.mouseButton(down: true)
        env.popupPIDs.value = []
        env.coord.mouseButton(down: false)
        #expect(env.coord.lastMenuBarExtraClick?.hadPreClickPopup == true)

        // OS briefly focuses 9101's off-stage main window 2101 as the popup closes.
        env.coord.trackerWindowFocused(WindowID(2101))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedFocus == WindowID(2102))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.activatedCalls.value.contains(9102))
    }

    @Test func rapidDoubleClickOnNoPopupMenuBarIconSwitchesWorkspace() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        let aPID: pid_t = 9151
        let bPID: pid_t = 9152
        env.coord.probeMenuBarExtra = { pid, done in done(pid == aPID) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2151, pid: aPID)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2152, pid: bPID)
        _ = env.coord.state.focusWindow(WindowID(2152))
        await reconcileAndWait(env.coord, focus: WindowID(2152))
        env.coord.observedFocus = WindowID(2152)
        env.frontmost.value = bPID

        env.coord.tracker.delegate = env.coord
        env.coord.tracker.menuBarActivationGraceDelay = 0.25
        env.coord.menuBarExtraActivationDelay = 0.25
        env.coord.tracker.onScreenMenuBarPopups = { _ in [] }
        env.coord.tracker.isRecentMenuBarClick = {
            guard let clickedAt = env.coord.lastMenuBarClickTime else { return false }
            return clickedAt.duration(to: .now) < env.coord.menuBarClickWindow
        }
        env.coord.tracker.menuBarClickID = { env.coord.menuBarClickGeneration }
        env.coord.tracker.frontmostPID = { env.frontmost.value }
        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: aPID, bundleID: nil) : nil)
        }
        env.popupPIDs.value = []
        env.mousePoint.value = CGPoint(x: 1320, y: 16)

        // Click 1: no popup, A becomes frontmost and tracker defers focus for 250ms.
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        env.frontmost.value = aPID
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(2151), pid: aPID, allowMenuBarDefer: true) {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(2151), pid: aPID, allowMenuBarDefer: false) {}
        }
        #expect(env.coord.tracker.pendingMenuBarDeferPID == aPID)

        // Click 2 arrives 70ms later while still inside the 250ms defer window, still with no popup.
        try await Task.sleep(for: .milliseconds(70))
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        #expect(env.coord.lastMenuBarExtraClick?.hadPreClickPopup == false)

        env.coord.tracker.dispatchManagedWindowFocus(WindowID(2151), pid: aPID, allowMenuBarDefer: true) {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(2151), pid: aPID, allowMenuBarDefer: false) {}
        }
        try await Task.sleep(for: .milliseconds(320))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(2151))
    }

    @Test func toggleCloseRestoresSameAppVisibleWindowFocusAcrossWorkspaces() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        let appPID: pid_t = 9181
        env.coord.probeMenuBarExtra = { pid, done in done(pid == appPID) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2181, pid: appPID)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2182, pid: appPID)
        _ = env.coord.state.focusWindow(WindowID(2182))
        await reconcileAndWait(env.coord, focus: WindowID(2182))
        env.coord.observedFocus = WindowID(2182)
        env.frontmost.value = appPID
        env.activatedCalls.value.removeAll()

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: appPID, bundleID: nil) : nil)
        }
        env.mousePoint.value = CGPoint(x: 1320, y: 16)

        // Click 1 opens popup.
        env.popupPIDs.value = [appPID]
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: appPID)
        try await Task.sleep(for: .milliseconds(30))

        // Click 2 toggle-closes popup; OS briefly reports focus on W1 (ws1).
        env.coord.mouseButton(down: true)
        env.popupPIDs.value = []
        env.coord.mouseButton(down: false)
        #expect(env.coord.lastMenuBarExtraClick?.hadPreClickPopup == true)

        env.coord.trackerWindowFocused(WindowID(2181))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedFocus == WindowID(2182))
        #expect(env.coord.observedDialogPID == nil)
        #expect(env.activatedCalls.value.isEmpty)
    }

    @Test func delayedMenuBarPopupWithinGraceWindowStaysOnCurrentWorkspace() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        // Assert production defaults cover 150ms delayed popups (makeEnv overrides menuBarExtraActivationDelay to 0.05).
        let defaults = Coordinator(demo: true)
        defer { defaults.shutdown() }
        #expect(defaults.tracker.menuBarActivationGraceDelay >= 0.25)
        #expect(defaults.menuBarExtraActivationDelay >= 0.25)

        let display = env.coord.screens[0]
        let popupEntry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: CGWindowID(9921)),
            kCGWindowOwnerPID as String: NSNumber(value: pid_t(9201)),
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 1120, y: 36, width: 300, height: 340)) as NSDictionary,
        ]
        let showPopup = Box(false)
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.onScreenMenuBarPopups = { pid in
            guard pid == 9201, showPopup.value else { return [] }
            return ScreenWindows.onScreenMenuBarPopups(for: pid, windows: [popupEntry], displays: [display])
        }
        env.coord.tracker.isRecentMenuBarClick = { true }
        env.coord.tracker.frontmostPID = { 9201 }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2201, pid: 9201)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2202, pid: 9202)
        await reconcileAndWait(env.coord, focus: WindowID(2202))

        env.coord.tracker.dispatchManagedWindowFocus(WindowID(2201), pid: 9201, allowMenuBarDefer: true) {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(2201), pid: 9201, allowMenuBarDefer: false) {}
        }
        // Popup appears 150ms later (inside 0.25s grace window).
        try await Task.sleep(for: .milliseconds(150))
        showPopup.value = true
        try await Task.sleep(for: .milliseconds(150))
        #expect(env.coord.state.activeWorkspace[1] == env.ws2)
        #expect(env.coord.observedDialogPID == 9201)
        #expect(env.coord.observedFocus == nil)
    }

    // Finding #4: Closing A's non-activating popup while B is frontmost, then Cmd+Tab to A within 900ms,
    // must NOT be misclassified as toggle-close bounce that re-activates B.
    @Test func cmdTabAfterClosingNonActivatingMenuBarPopupDoesNotReactivatePreviousApp() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        let aPID: pid_t = 9301
        let bPID: pid_t = 9302
        env.coord.probeMenuBarExtra = { pid, done in done(pid == aPID) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2301, pid: aPID)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2302, pid: bPID)
        _ = env.coord.state.focusWindow(WindowID(2302))
        await reconcileAndWait(env.coord, focus: WindowID(2302))
        env.coord.observedFocus = WindowID(2302)
        env.frontmost.value = bPID
        env.activatedCalls.value.removeAll()

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: aPID, bundleID: nil) : nil)
        }
        env.mousePoint.value = CGPoint(x: 1320, y: 16)

        // B stays frontmost while A has a non-activating menu bar popup open.
        env.popupPIDs.value = [aPID]
        env.coord.mouseButton(down: true)
        env.popupPIDs.value = []
        env.coord.mouseButton(down: false)
        #expect(env.coord.lastMenuBarExtraClick?.hadPreClickPopup == true)
        #expect(env.coord.lastMenuBarExtraClick?.hadActivatingPreClickPopup == false)

        // 300ms later user Cmd+Tabs to A; focus arrives after 250ms tracker grace (~550ms < 900ms).
        try await Task.sleep(for: .milliseconds(300))
        env.frontmost.value = aPID
        env.coord.tracker.delegate = env.coord
        env.coord.tracker.menuBarActivationGraceDelay = 0.25
        env.coord.tracker.onScreenMenuBarPopups = { _ in [] }
        env.coord.tracker.isRecentMenuBarClick = {
            guard let clickedAt = env.coord.lastMenuBarClickTime else { return false }
            return clickedAt.duration(to: .now) < env.coord.menuBarClickWindow
        }
        env.coord.tracker.menuBarClickID = { env.coord.menuBarClickGeneration }
        env.coord.tracker.frontmostPID = { env.frontmost.value }
        env.coord.tracker.dispatchManagedWindowFocus(WindowID(2301), pid: aPID, allowMenuBarDefer: true) {
            env.coord.tracker.dispatchManagedWindowFocus(WindowID(2301), pid: aPID, allowMenuBarDefer: false) {}
        }
        try await Task.sleep(for: .milliseconds(320))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(2301))
        #expect(!env.activatedCalls.value.contains(bPID))
    }

    // Finding #5: Ordinary dialog setting observedDialogPID without a menu bar popup must NOT set hadPreClickPopup.
    @Test func ordinaryDialogDoesNotSetHadPreClickPopupOnMenuBarClick() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeEnv()
        defer { env.coord.shutdown() }
        let aPID: pid_t = 9401
        let bPID: pid_t = 9402
        env.coord.probeMenuBarExtra = { pid, done in done(pid == aPID) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2401, pid: aPID)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2402, pid: bPID)
        _ = env.coord.state.focusWindow(WindowID(2402))
        await reconcileAndWait(env.coord, focus: WindowID(2402))

        // Ordinary dialog owned by A sets observedDialogPID with NO menu bar popup open.
        env.coord.trackerFocusLeftManagedWindows(dialogOwnerPID: aPID)
        #expect(env.coord.observedDialogPID == aPID)
        #expect(env.coord.tracker.activeMenuBarPopupPID() == nil)
        env.popupPIDs.value = []

        env.resolverHandler.value = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: aPID, bundleID: nil) : nil)
        }
        env.mousePoint.value = CGPoint(x: 1320, y: 16)
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)
        #expect(env.coord.lastMenuBarExtraClick?.hadPreClickPopup == false)
        #expect(env.coord.lastMenuBarExtraClick?.hadActivatingPreClickPopup == false)

        // Clicking A's menu bar icon raises A's main window 2401 -> switches cleanly to ws1.
        env.frontmost.value = aPID
        env.coord.trackerWindowFocused(WindowID(2401))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.observedFocus == WindowID(2401))
    }
}
