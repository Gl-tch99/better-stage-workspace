import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite("App-level hiding for off-stage windows", .serialized)
struct AppHidingTests {
    private func makeCoordinator() throws -> (
        coord: Coordinator,
        ws1: WorkspaceID,
        ws2: WorkspaceID,
        area: CGRect,
        hiddenCalls: Box<[pid_t]>,
        unhiddenCalls: Box<[pid_t]>
    ) {
        _ = NSApplication.shared
        let placer = WindowPlacer()
        placer.readEnhancedUI = { _, _ in false }
        placer.writeEnhancedUI = { _, _, _ in }
        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])

        let hiddenCalls = Box<[pid_t]>([])
        let unhiddenCalls = Box<[pid_t]>([])
        let osHidden = Box<Set<pid_t>>([])
        coord.stageHideVerifyDelay = 0.05
        coord.stageFocusRetryDelay = 0.05
        coord.hideApp = { pid in hiddenCalls.value.append(pid); osHidden.value.insert(pid); return true }
        coord.unhideApp = { pid in unhiddenCalls.value.append(pid); osHidden.value.remove(pid); return true }
        coord.activateApp = { _ in }
        coord.isAppHidden = { pid in osHidden.value.contains(pid) }
        coord.frontmostPID = { nil }
        coord.onScreenWindowsByPID = { [:] }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        let area = try #require(coord.state.availableFrame(for: disp.id))
        return (coord, wss[0].id, wss[1].id, area, hiddenCalls, unhiddenCalls)
    }

    private func registerWindow(_ coord: Coordinator, id: UInt32, pid: pid_t) {
        let wid = WindowID(id)
        let el = AXUIElementCreateApplication(pid)
        coord.tracker.registerElementForTesting(el, id: wid)
        _ = coord.state.assignNewWindow(.init(id: wid, pid: pid, bundleID: nil, frame: CGRect(x: 40, y: 60, width: 800, height: 600)), now: .distantPast)
    }

    private func reconcileAndWait(_ coord: Coordinator) async {
        await withCheckedContinuation { cont in
            coord.reconcileWindows(focus: nil) { cont.resume() }
        }
    }

    @Test func switchingWorkspacesHidesAndUnhidesOffStageAppsWithoutParking() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 1001, pid: 9101)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs.isEmpty)

        // Switch to empty ws2 -> pid 9101 is hidden via hideApp, not corner-parked.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9101])
        #expect(env.coord.stageHiddenPIDs == [9101])
        #expect(env.coord.supervisor.target(of: WindowID(1001)) == nil)
        #expect(env.coord.state.windows[WindowID(1001)]?.isAppHidden == false)

        // Switch back to ws1 -> pid 9101 is unhidden and placed at .shown.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.unhiddenCalls.value == [9101])
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .shown = env.coord.supervisor.target(of: WindowID(1001)) {
            // expected
        } else {
            Issue.record("Expected window 1001 to have .shown target after switching back")
        }
    }

    @Test func sameAppSpanningWorkspacesParksInactiveWindowInsteadOfHiding() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2001, pid: 9201)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2002, pid: 9201)

        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value.isEmpty)
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .parked = env.coord.supervisor.target(of: WindowID(2001)) {
            // expected
        } else {
            Issue.record("Expected window 2001 to fall back to .parked when same pid is visible on ws2")
        }
        #expect(env.coord.state.windows[WindowID(2001)]?.isMinimized == false)
    }

    @Test func secondaryDisplayUnmanagedWindowBlocksHidingAndFallsBackToParking() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        let main = env.coord.screens[0]
        let secondary = DisplayInfo(id: 2, name: "Sec", frame: CGRect(x: -1600, y: 0, width: 1600, height: 1000),
                                    visibleFrame: CGRect(x: -1600, y: 30, width: 1600, height: 970), isMain: false)
        env.coord.screens = [main, secondary]
        env.coord.onScreenWindowsByPID = {
            [9301: [(WindowID(9999), CGRect(x: -1200, y: 100, width: 600, height: 400))]]
        }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3001, pid: 9301)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)

        #expect(env.hiddenCalls.value.isEmpty)
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .parked = env.coord.supervisor.target(of: WindowID(3001)) {
            // expected
        } else {
            Issue.record("Expected window 3001 to be parked when pid has an unmanaged window on secondary display")
        }
    }

    @Test func hideReturningFalseStillTracksStageHiddenOnMacOS26() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let osHidden = Box<Set<pid_t>>([])
        env.coord.hideApp = { pid in env.hiddenCalls.value.append(pid); osHidden.value.insert(pid); return false }
        env.coord.unhideApp = { pid in env.unhiddenCalls.value.append(pid); osHidden.value.remove(pid); return false }
        env.coord.isAppHidden = { pid in osHidden.value.contains(pid) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 4000, pid: 9400)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)

        // macOS 26 fires didHide even though hide() returned false; must NOT mark isAppHidden = true.
        env.coord.trackerApplication(9400, hidden: true)
        try await Task.sleep(for: .milliseconds(90))
        #expect(env.coord.stageHiddenPIDs == [9400])
        #expect(env.coord.state.windows[WindowID(4000)]?.isAppHidden == false)
        #expect(env.coord.state.workspace(env.ws1)?.tree.contains(WindowID(4000)) == true)

        // Switching back to ws1 unhides and shows the window cleanly even when unhide() returns false.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.unhiddenCalls.value == [9400])
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        #expect(env.coord.state.windows[WindowID(4000)]?.isAppHidden == false)
        if case .shown = env.coord.supervisor.target(of: WindowID(4000)) {
            // expected
        } else {
            Issue.record("Expected window 4000 to have .shown target after switching back")
        }
    }

    @Test func refusedHideFallsBackToCornerParking() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        // App genuinely refuses to hide: isAppHidden stays false and didHide never arrives.
        env.coord.hideApp = { pid in env.hiddenCalls.value.append(pid); return false }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 4001, pid: 9401)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        try await Task.sleep(for: .milliseconds(120))

        #expect(env.hiddenCalls.value == [9401])
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .parked = env.coord.supervisor.target(of: WindowID(4001)) {
            // expected
        } else {
            Issue.record("Expected window 4001 to fall back to .parked when app fails to hide")
        }
    }

    @Test func staleDidHideAfterRapidSwitchBackDoesNotMarkAppHidden() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 4002, pid: 9402)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [9402])

        // Rapidly switch back to ws1 before the previous didHide notification arrives.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.unhiddenCalls.value == [9402])

        // Stale didHide arrives now: must NOT set isAppHidden = true, and re-unhides visible app.
        env.coord.trackerApplication(9402, hidden: true)
        #expect(env.coord.state.windows[WindowID(4002)]?.isAppHidden == false)
        #expect(env.unhiddenCalls.value.count == 2)
    }

    @Test func hideEchoDoesNotMarkIsAppHiddenWhileUserHideDoes() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 5001, pid: 9501)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 5002, pid: 9502)
        await reconcileAndWait(env.coord)

        // System didHide echo for stage-hidden pid 9501 must NOT mark isAppHidden or alter ws1 tree.
        env.coord.trackerApplication(9501, hidden: true)
        #expect(env.coord.state.windows[WindowID(5001)]?.isAppHidden == false)
        #expect(env.coord.state.workspace(env.ws1)?.tree.contains(WindowID(5001)) == true)

        // User Cmd+H on visible pid 9502 MUST mark isAppHidden and remove from ws2 tree.
        env.coord.trackerApplication(9502, hidden: true)
        #expect(env.coord.state.windows[WindowID(5002)]?.isAppHidden == true)
        #expect(env.coord.state.workspace(env.ws2)?.tree.contains(WindowID(5002)) == false)
    }

    @Test func externalUnhideSwitchesWorkspaceOnFocusAndFallsBackToParkingOnBounce() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.unhideGraceDelay = 0.05

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 6001, pid: 9601)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [9601])

        // Case A: Bounce (external unhide without focus right after hiding) -> falls back to parking instead of re-hiding.
        env.coord.trackerApplication(9601, hidden: false)
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        try await Task.sleep(for: .milliseconds(120))
        #expect(env.hiddenCalls.value.count == 1)
        if case .parked = env.coord.supervisor.target(of: WindowID(6001)) {
            // expected
        } else {
            Issue.record("Expected bounced window 6001 to fall back to .parked")
        }

        // Case B: Switch back to ws1, clear block, then hide on ws2, then external unhide + focus -> switches to ws1.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [9601])

        env.coord.trackerApplication(9601, hidden: false)
        env.coord.trackerWindowFocused(WindowID(6001))
        try await Task.sleep(for: .milliseconds(120))
        #expect(env.coord.state.activeWorkspace[1] == env.ws1)
        #expect(env.coord.stageHiddenPIDs.isEmpty)
    }

    @Test func switchingWorkspaceRefocusesTargetAfterUnhideAndOldAppHide() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let activated = Box<[pid_t]>([])
        let frontmost = Box<pid_t?>(654) // Simulate Finder stealing focus when old app hides
        env.coord.activateApp = { pid in activated.value.append(pid) }
        env.coord.frontmostPID = { frontmost.value }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 8001, pid: 9801)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 8002, pid: 9802)
        // Switch to ws1 first so 9802 gets stage-hidden.
        let t1 = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await withCheckedContinuation { cont in env.coord.reconcileWindows(focus: t1.focusWindow) { cont.resume() } }
        #expect(env.coord.stageHiddenPIDs == [9802])
        activated.value.removeAll()

        // Switch to ws2 (focusing 8002 / pid 9802): unhides + activates 9802 and hides 9801.
        let t2 = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await withCheckedContinuation { cont in env.coord.reconcileWindows(focus: t2.focusWindow) { cont.resume() } }
        #expect(activated.value == [9802])
        #expect(env.coord.pendingStageFocus?.window == WindowID(8002))

        // didUnhide arrives for 9802 -> re-applies focus now that app finished unhiding.
        env.coord.trackerApplication(9802, hidden: false)
        #expect(activated.value.count == 2)

        // didHide arrives for 9801 while Finder (654) is frontmost -> re-applies focus to 9802.
        env.coord.trackerApplication(9801, hidden: true)
        #expect(activated.value.count == 3)

        // Once focus is confirmed on 8002, pendingStageFocus clears and no further activations happen.
        frontmost.value = 9802
        env.coord.trackerWindowFocused(WindowID(8002))
        #expect(env.coord.pendingStageFocus == nil)
        try await Task.sleep(for: .milliseconds(90))
        #expect(activated.value.count == 3)
    }

    @Test func restoreAllWindowsUnhidesStageHiddenApps() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 7001, pid: 9701)
        registerWindow(env.coord, id: 7002, pid: 9702)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 7003, pid: 9702)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [9701])
        if case .parked = env.coord.supervisor.target(of: WindowID(7002)) {
            // expected
        } else {
            Issue.record("Expected same-PID off-stage window 7002 to be parked before restore")
        }

        env.coord.restoreAllWindows()
        #expect(env.unhiddenCalls.value == [9701])
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .shown(let expectedFrame) = env.coord.supervisor.target(of: WindowID(7002)) {
            #expect(expectedFrame == env.coord.state.placedFrame(of: WindowID(7002)))
        } else {
            Issue.record("Expected restoreAllWindows to unpark window 7002 back to .shown")
        }
    }

    @Test func recoveryStorePersistsStageHiddenPIDsAndDecodesLegacySnapshots() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-recovery-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let store = RecoveryStore(url: tempURL)

        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 770), isMain: true)
        var state = WorkspaceState(config: cfg, displays: [disp])
        _ = state.assignNewWindow(.init(id: WindowID(1), pid: 400, bundleID: nil, frame: disp.visibleFrame), now: .distantPast)

        store.save(state, stageHiddenPIDs: [400, 300])
        let loaded = store.load()
        #expect(loaded.stageHiddenPIDs == [300, 400])

        let legacyJSON = #"{"windows":[{"windowID":1,"pid":400,"workspaceIndex":1,"x":0,"y":30,"width":1200,"height":770,"floating":false}],"layouts":[]}"#
        try Data(legacyJSON.utf8).write(to: tempURL, options: .atomic)
        let legacyLoaded = store.load()
        #expect(legacyLoaded.windows.count == 1)
        #expect(legacyLoaded.stageHiddenPIDs == nil)
    }

    @Test func shutdownWaitsForInFlightEnhancedUIRestoreAndBlocksPostShutdownHides() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        final class EnhancedUIState: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Bool] = []
            private var falseWritten = false

            func record(_ enabled: Bool) {
                lock.withLock {
                    values.append(enabled)
                    if !enabled { falseWritten = true }
                }
            }
            var hasWrittenFalse: Bool { lock.withLock { falseWritten } }
            var recorded: [Bool] { lock.withLock { values } }
        }

        _ = NSApplication.shared
        let placer = WindowPlacer()
        let uiState = EnhancedUIState()
        placer.readEnhancedUI = { _, _ in true }
        placer.writeEnhancedUI = { _, _, enabled in
            uiState.record(enabled)
            if !enabled { Thread.sleep(forTimeInterval: 0.12) }
        }

        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])
        let hiddenCalls = Box<[pid_t]>([])
        coord.hideApp = { pid in hiddenCalls.value.append(pid); return true }
        coord.unhideApp = { _ in true }
        coord.activateApp = { _ in }
        coord.isAppHidden = { _ in false }
        coord.frontmostPID = { nil }
        coord.onScreenWindowsByPID = { [:] }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        _ = coord.state.switchTo(wss[0].id, now: .distantPast)
        registerWindow(coord, id: 9801, pid: 9801)
        _ = coord.state.switchTo(wss[1].id, now: .distantPast)
        registerWindow(coord, id: 9802, pid: 9802)

        coord.reconcileWindows(focus: nil)
        let deadline = ContinuousClock.now + .seconds(2)
        while !uiState.hasWrittenFalse, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(uiState.hasWrittenFalse)

        coord.shutdown()
        #expect(uiState.recorded == [false, true])

        try await Task.sleep(for: .milliseconds(120))
        #expect(hiddenCalls.value.isEmpty)
        #expect(coord.stageHiddenPIDs.isEmpty)
    }

    @Test func shutdownRestoresParkedWindowWhoseQueuedShowWasCancelledByDrain() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        final class RaceRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var writes: [pid_t: [Bool]] = [:]
            private var frames: [WindowID: CGRect] = [:]
            private var armOccupy = false
            private var occupyStarted = false

            func arm() {
                lock.withLock {
                    writes.removeAll()
                    occupyStarted = false
                    armOccupy = true
                }
            }
            func recordWrite(_ pid: pid_t, _ enabled: Bool) -> Bool {
                lock.withLock {
                    writes[pid, default: []].append(enabled)
                    if armOccupy && pid == 9901 && !enabled {
                        occupyStarted = true
                        return true
                    }
                    return false
                }
            }
            var isOccupyStarted: Bool { lock.withLock { occupyStarted } }
            func writesFor(_ pid: pid_t) -> [Bool] { lock.withLock { writes[pid] ?? [] } }
            func setFrame(_ id: WindowID, _ frame: CGRect) { lock.withLock { frames[id] = frame } }
            func frameFor(_ id: WindowID) -> CGRect? { lock.withLock { frames[id] } }
        }

        _ = NSApplication.shared
        let placer = WindowPlacer()
        let rec = RaceRecorder()
        placer.readEnhancedUI = { _, _ in true }
        placer.writeEnhancedUI = { pid, _, enabled in
            if rec.recordWrite(pid, enabled) { Thread.sleep(forTimeInterval: 0.12) }
        }

        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])
        let hiddenCalls = Box<[pid_t]>([])
        coord.hideApp = { pid in hiddenCalls.value.append(pid); return true }
        coord.unhideApp = { _ in true }
        coord.activateApp = { _ in }
        coord.isAppHidden = { _ in false }
        coord.frontmostPID = { nil }
        coord.onScreenWindowsByPID = { [:] }
        coord.readWindowFrame = { id, _ in rec.frameFor(id) }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        let winB = WindowID(9902), winA = WindowID(9901), winB2 = WindowID(9903)
        _ = coord.state.switchTo(wss[0].id, now: .distantPast)
        registerWindow(coord, id: winB.rawValue, pid: 9902)
        _ = coord.state.switchTo(wss[1].id, now: .distantPast)
        registerWindow(coord, id: winA.rawValue, pid: 9901)
        registerWindow(coord, id: winB2.rawValue, pid: 9902)

        await reconcileAndWait(coord)
        if case .parked(let parkedOrigin) = coord.supervisor.target(of: winB) {
            rec.setFrame(winB, CGRect(origin: parkedOrigin, size: CGSize(width: 800, height: 600)))
        } else {
            Issue.record("Expected B to be parked on ws2")
        }

        // Occupy placer.queue with an in-flight batch for pid 9901 (A).
        rec.arm()
        let movedA = CGRect(x: 50, y: 70, width: 700, height: 500)
        coord.supervisor.apply([.init(id: winA, pid: 9901, element: AXUIElementCreateApplication(9901), target: .shown(movedA), followup: .none)], focus: nil)
        let deadline = ContinuousClock.now + .seconds(2)
        while !rec.isOccupyStarted, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(rec.isOccupyStarted)

        // Switch back to ws1 while A occupies placer.queue: supervisor.target(B) flips to .shown immediately,
        // while B's actual .show sits queued behind A and B's physical frame is still parked.
        _ = coord.state.switchTo(wss[0].id, now: .distantPast)
        coord.reconcileWindows(focus: winB)
        let expectedBFrame = try #require(coord.state.placedFrame(of: winB))
        #expect(coord.supervisor.target(of: winB) == .shown(expectedBFrame))

        // Immediately shutdown: drain() cancels queued .show, then restoreAllWindows() sees B still parked and unparks it via applyNow.
        coord.shutdown()
        #expect(rec.writesFor(9901) == [false, true])
        #expect(coord.supervisor.target(of: winB) == .shown(expectedBFrame))
        let bWrites = rec.writesFor(9902)
        #expect(bWrites.last == true)
        #expect(bWrites.filter { !$0 }.count == bWrites.filter { $0 }.count)

        try await Task.sleep(for: .milliseconds(120))
        #expect(hiddenCalls.value.isEmpty)
        #expect(coord.stageHiddenPIDs.isEmpty)
    }

    @Test func shutdownRestoresInvalidatedWindowAfterInFlightParkFinishes() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        final class ParkRaceRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var writes: [Bool] = []
            private var frame = CGRect(x: 40, y: 60, width: 800, height: 600)
            private var startedFirst = false

            func handleWrite(_ enabled: Bool) -> Bool {
                lock.withLock {
                    writes.append(enabled)
                    if !enabled && !startedFirst {
                        startedFirst = true
                        return true
                    }
                    return false
                }
            }
            var hasStartedFirst: Bool { lock.withLock { startedFirst } }
            var recordedWrites: [Bool] { lock.withLock { writes } }
            func setFrame(_ f: CGRect) { lock.withLock { frame = f } }
            func getFrame() -> CGRect { lock.withLock { frame } }
        }

        _ = NSApplication.shared
        let placer = WindowPlacer()
        let rec = ParkRaceRecorder()
        let parkedCorner = CGRect(x: 1599, y: 999, width: 800, height: 600)
        placer.readEnhancedUI = { _, _ in true }
        placer.writeEnhancedUI = { _, _, enabled in
            let shouldSleep = rec.handleWrite(enabled)
            if shouldSleep {
                Thread.sleep(forTimeInterval: 0.12)
                rec.setFrame(parkedCorner)
            }
        }

        let coord = Coordinator(demo: true, placer: placer)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        coord.screens = [disp]
        coord.state = WorkspaceState(config: cfg, displays: [disp])
        coord.hideApp = { _ in true }
        coord.unhideApp = { _ in true }
        coord.activateApp = { _ in }
        coord.isAppHidden = { _ in false }
        coord.frontmostPID = { nil }
        coord.onScreenWindowsByPID = { [:] }
        coord.readWindowFrame = { id, _ in id == WindowID(9911) ? rec.getFrame() : nil }

        let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
        let winC = WindowID(9911), winC2 = WindowID(9912)
        _ = coord.state.switchTo(wss[0].id, now: .distantPast)
        registerWindow(coord, id: winC.rawValue, pid: 9911)
        let expectedCFrame = try #require(coord.state.placedFrame(of: winC))
        _ = coord.state.switchTo(wss[1].id, now: .distantPast)
        registerWindow(coord, id: winC2.rawValue, pid: 9911)

        coord.reconcileWindows(focus: nil)
        let deadline = ContinuousClock.now + .seconds(2)
        while !rec.hasStartedFirst, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(rec.hasStartedFirst)

        // Invalidate target(winC) -> nil while the .park operation is still in flight and frame is not yet parked.
        coord.supervisor.invalidate(winC)
        #expect(coord.supervisor.target(of: winC) == nil)

        coord.shutdown()
        #expect(coord.supervisor.target(of: winC) == .shown(expectedCFrame))
        let cWrites = rec.recordedWrites
        #expect(cWrites.last == true)
        #expect(cWrites.filter { !$0 }.count == cWrites.filter { $0 }.count)
    }

    @Test func menuBarExtraAppUsesCornerParkingInsteadOfStageHiding() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        // PID 9250 exposes a menu bar extra; PID 9251 does not.
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9250) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2501, pid: 9250)
        registerWindow(env.coord, id: 2502, pid: 9251)
        await reconcileAndWait(env.coord)

        // Switching to ws2 parks 9250 (no hideApp) and stage-hides 9251.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9251])
        #expect(env.coord.stageHiddenPIDs == [9251])
        if case .parked = env.coord.supervisor.target(of: WindowID(2501)) {
            // expected
        } else {
            Issue.record("Expected menu-bar-extra app window 2501 to be corner-parked instead of stage-hidden")
        }

        // Switching back restores 9250 to .shown and unhides 9251.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.unhiddenCalls.value == [9251])
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .shown = env.coord.supervisor.target(of: WindowID(2501)) {
            // expected
        } else {
            Issue.record("Expected window 2501 to return to .shown on ws1")
        }

        // Back to ws2 -> restoreAllWindows unparks 2501 and unhides 9251.
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        env.coord.restoreAllWindows()
        #expect(env.coord.stageHiddenPIDs.isEmpty)
        if case .shown(let expected) = env.coord.supervisor.target(of: WindowID(2501)) {
            #expect(expected == env.coord.state.placedFrame(of: WindowID(2501)))
        } else {
            Issue.record("Expected restoreAllWindows to unpark menu-bar-extra window 2501")
        }
    }

    @Test func menuBarExtraAppParksSafelyWithTallFlanksAndFallsBackToHideWhenSurrounded() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        let left = DisplayInfo(id: 2, name: "L", frame: CGRect(x: -1000, y: -400, width: 1000, height: 1800),
                               visibleFrame: CGRect(x: -1000, y: -400, width: 1000, height: 1800), isMain: false)
        let right = DisplayInfo(id: 3, name: "R", frame: CGRect(x: 1600, y: -400, width: 1000, height: 1800),
                                visibleFrame: CGRect(x: 1600, y: -400, width: 1000, height: 1800), isMain: false)
        env.coord.screens = [main, left, right]
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9260) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2601, pid: 9260)
        // Float with 800x600 size (matches review #2).
        _ = env.coord.state.toggleFloat()
        _ = env.coord.state.updateFrame(WindowID(2601), to: CGRect(x: 200, y: 200, width: 800, height: 600), constrain: false)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)

        #expect(env.hiddenCalls.value.isEmpty)
        if case .parked(let origin) = env.coord.supervisor.target(of: WindowID(2601)) {
            let parkedRect = CGRect(origin: origin, size: CGSize(width: 800, height: 600))
            #expect(ParkingGeometry.looksParked(parkedRect, displays: env.coord.screenFrames))
            #expect(left.frame.intersection(parkedRect).isNull || left.frame.intersection(parkedRect).isEmpty)
            #expect(right.frame.intersection(parkedRect).isNull || right.frame.intersection(parkedRect).isEmpty)
        } else {
            Issue.record("Expected safe corner/edge park for 800x600 window with tall flanking displays")
        }

        // Surrounded on all 4 sides -> safeParkedOrigin is nil, so fall back to stage-hiding.
        let top = DisplayInfo(id: 4, name: "T", frame: CGRect(x: 0, y: -800, width: 1600, height: 800),
                              visibleFrame: CGRect(x: 0, y: -800, width: 1600, height: 800), isMain: false)
        let bottom = DisplayInfo(id: 5, name: "B", frame: CGRect(x: 0, y: 1000, width: 1600, height: 800),
                                 visibleFrame: CGRect(x: 0, y: 1000, width: 1600, height: 800), isMain: false)
        env.coord.screens = [main, left, right, top, bottom]
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9260])
        #expect(env.coord.stageHiddenPIDs == [9260])
    }

    @Test func restoreAllWindowsRestoresPossiblyParkedWindowEvenWhenNotLooksParked() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9265) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2651, pid: 9265)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        let expected = try #require(env.coord.state.placedFrame(of: WindowID(2651)))

        // Simulate macOS clamping the parked window onto a display edge so looksParked returns false.
        env.coord.readWindowFrame = { _, _ in CGRect(x: 1200, y: 800, width: 800, height: 600) }
        env.coord.restoreAllWindows()
        #expect(env.coord.supervisor.target(of: WindowID(2651)) == .shown(expected))
    }

    @Test func menuBarExtraProbeRunsAsynchronouslyAndDropsStaleCompletions() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let savedCompletions = Box<[(@MainActor (Bool) -> Void)]>([])
        env.coord.probeMenuBarExtra = { _, done in
            savedCompletions.value.append(done)
        }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2701, pid: 9270)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)

        // reconcileWindows returns immediately without blocking on the async probe.
        await reconcileAndWait(env.coord)
        #expect(savedCompletions.value.count == 1)
        let staleProbe = savedCompletions.value[0]

        // Confirmed menu bar click caches true and invalidates the in-flight probe.
        env.coord.resolveSystemClick = { _, kind, completion in
            completion(kind == .menuBar ? .menuBarExtra(rawPID: 9270, bundleID: nil) : nil)
        }
        env.coord.currentMousePoint = { CGPoint(x: 1200, y: 16) }
        env.coord.mouseButton(down: true)
        env.coord.mouseButton(down: false)

        // Stale false result arrives after confirmed click -> must NOT overwrite cache.
        staleProbe(false)
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        env.hiddenCalls.value.removeAll()
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value.isEmpty)
        if case .parked = env.coord.supervisor.target(of: WindowID(2701)) {
            // expected
        } else {
            Issue.record("Expected stale false probe completion not to overwrite confirmed menu bar extra")
        }

        // Fresh probe after dropIcon ignores stale completion from before drop.
        env.coord.dropIcon(ifUnusedBy: 9270)
        env.coord.trackerWindowDestroyed(WindowID(2701))
        env.coord.dropIcon(ifUnusedBy: 9270)
        savedCompletions.value.removeAll()
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2702, pid: 9270)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(savedCompletions.value.count == 1)
        let oldAfterDrop = savedCompletions.value[0]
        env.coord.dropIcon(ifUnusedBy: 9270)
        oldAfterDrop(true)
        env.hiddenCalls.value.removeAll()
        env.coord.trackerWindowDestroyed(WindowID(2702))
        env.coord.dropIcon(ifUnusedBy: 9270)
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2703, pid: 9270)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9270])
    }

    @Test func focusNotificationDoesNotClearBounceBackoffAfterMenuBarUnhide() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.unhideGraceDelay = 0.05
        let front = Box<pid_t?>(9281)
        env.coord.frontmostPID = { front.value }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2801, pid: 9280)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2802, pid: 9281)
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9280])

        // Menu bar click followed immediately by background unhide of A while B remains frontmost.
        env.coord.lastMenuBarClickTime = .now
        env.coord.trackerApplication(9280, hidden: false)
        try await Task.sleep(for: .milliseconds(120))
        #expect(env.hiddenCalls.value == [9280])
        #expect(env.coord.stageHideBlockedUntil[9280] != nil)

        // Focus notification for B must NOT clear A's 10s bounce backoff.
        env.coord.observedFocus = WindowID(2802)
        env.coord.trackerWindowFocused(WindowID(2802))
        try await Task.sleep(for: .milliseconds(60))
        #expect(env.hiddenCalls.value == [9280])
        #expect(env.coord.stageHideBlockedUntil[9280] != nil)
    }

    @Test func backgroundUnhideAfterRecentMenuBarClickRehidesOnceHoldExpires() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.unhideGraceDelay = 0.06
        let front = Box<pid_t?>(9291)
        env.coord.frontmostPID = { front.value }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 2901, pid: 9290)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 2902, pid: 9291)
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9290])

        // A has been stage-hidden for 2s (> 1.5s bounce window).
        env.coord.stageHideTime[9290] = .now - .seconds(2)
        env.coord.lastMenuBarClickTime = .now
        env.coord.trackerApplication(9290, hidden: false)
        // Immediately after unhide, A is held parked (not yet re-hidden).
        #expect(env.hiddenCalls.value == [9290])
        #expect(env.coord.menuBarUnhideHoldPIDs.contains(9290))

        // After hold expires with no popup and B still frontmost, A is re-hidden cleanly.
        try await Task.sleep(for: .milliseconds(150))
        #expect(env.hiddenCalls.value == [9290, 9290])
        #expect(env.coord.stageHiddenPIDs.contains(9290))
        #expect(!env.coord.menuBarUnhideHoldPIDs.contains(9290))
    }

    // Finding #1: Parked foreground menu-bar-extra app on switch to empty workspace relinquishes focus.
    @Test func switchingForegroundMenuBarExtraAppToEmptyWorkspaceRelinquishesFocus() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let front = Box<pid_t?>(9301)
        let relinquished = Box<[pid_t]>([])
        env.coord.frontmostPID = { front.value }
        env.coord.relinquishFocusFromParkedApp = { pid in relinquished.value.append(pid) }
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9301) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3101, pid: 9301)
        _ = env.coord.state.focusWindow(WindowID(3101))
        env.coord.observedFocus = WindowID(3101)
        await reconcileAndWait(env.coord)

        // Switch to empty ws2 -> A is parked, observedFocus cleared, and focus is relinquished.
        let tEmpty = env.coord.state.switchTo(env.ws2, now: .distantPast)
        #expect(tEmpty.focusWindow == nil)
        await withCheckedContinuation { cont in env.coord.reconcileWindows(focus: tEmpty.focusWindow) { cont.resume() } }
        #expect(env.hiddenCalls.value.isEmpty)
        if case .parked = env.coord.supervisor.target(of: WindowID(3101)) {
            // expected
        } else {
            Issue.record("Expected menu-bar-extra window 3101 to be parked on empty ws2")
        }
        #expect(env.coord.observedFocus == nil)
        #expect(relinquished.value == [9301])

        // If A has an open dialog/popup (observedDialogPID == 9301), do NOT relinquish focus.
        relinquished.value.removeAll()
        env.coord.observedDialogPID = 9301
        await reconcileAndWait(env.coord)
        #expect(relinquished.value.isEmpty)
        env.coord.observedDialogPID = nil

        // If target workspace has another visible app B, do NOT call relinquishFocusFromParkedApp.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(env.coord)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 3102, pid: 9302)
        let tWithB = env.coord.state.focusWindow(WindowID(3102))
        front.value = 9301
        await withCheckedContinuation { cont in env.coord.reconcileWindows(focus: tWithB.focusWindow) { cont.resume() } }
        #expect(relinquished.value.isEmpty)
    }

    // Finding #2: Parking safety check and parkedOrigin use real physical window size across repeated reconciles.
    @Test func repeatedReconcileUsesRealWindowSizeForParkingAcrossTallFlanks() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        let left = DisplayInfo(id: 2, name: "L", frame: CGRect(x: -1000, y: -400, width: 1000, height: 1800),
                               visibleFrame: CGRect(x: -1000, y: -400, width: 1000, height: 1800), isMain: false)
        let right = DisplayInfo(id: 3, name: "R", frame: CGRect(x: 1600, y: -400, width: 1000, height: 1800),
                                visibleFrame: CGRect(x: 1600, y: -400, width: 1000, height: 1800), isMain: false)
        env.coord.screens = [main, left, right]
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9311) }

        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"}]}"#.utf8)).config
        env.coord.state = WorkspaceState(config: cfg, displays: [main])
        let wss = env.coord.state.workspaces(on: main.id).sorted { $0.index < $1.index }

        // Put window A (width 1572) alone on ws1 so its real physical width is 1572.
        _ = env.coord.state.switchTo(wss[0].id, now: .distantPast)
        registerWindow(env.coord, id: 3201, pid: 9311)
        await reconcileAndWait(env.coord)
        let realSize = try #require(env.coord.supervisor.frame(of: WindowID(3201))?.size)
        #expect(abs(realSize.width - 1572) <= 2)

        // Put window B on ws2, then move A into inactive 2-column BSP ws2 (its tiled target width drops to ~782).
        _ = env.coord.state.switchTo(wss[1].id, now: .distantPast)
        registerWindow(env.coord, id: 3202, pid: 9312)
        await reconcileAndWait(env.coord)
        _ = env.coord.state.moveWindow(WindowID(3201), to: wss[1].id, now: .distantPast)
        _ = env.coord.state.switchTo(wss[0].id, now: .distantPast)

        // Reconcile twice in a row: parked origin must stay at x == 14 using real width 1572,
        // NOT shift to x == 409 using inactive BSP cell width ~782.
        for pass in 1...2 {
            await reconcileAndWait(env.coord)
            #expect(!env.hiddenCalls.value.contains(9311))
            if case .parked(let origin) = env.coord.supervisor.target(of: WindowID(3201)) {
                let expected = ParkingGeometry.parkedOrigin(windowSize: realSize, display: main.frame, allDisplays: env.coord.screenFrames)
                #expect(abs(origin.x - expected.x) <= 2, "pass \(pass): expected x \(expected.x), got \(origin.x)")
                let parkedRect = CGRect(origin: origin, size: realSize)
                #expect(left.frame.intersection(parkedRect).isNull || left.frame.intersection(parkedRect).isEmpty)
                #expect(right.frame.intersection(parkedRect).isNull || right.frame.intersection(parkedRect).isEmpty)
            } else {
                Issue.record("pass \(pass): expected window 3201 to stay safely parked")
            }
        }
    }

    // Finding #3: Parking .giveUp falls back to stage-hiding when eligible, while respecting same-PID visible windows.
    @Test func parkingGiveUpFallsBackToHideAndRespectsSamePIDVisibleWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.probeMenuBarExtra = { pid, done in done(pid == 9321 || pid == 9322) }

        // Case A: Single-window menu-bar-extra app refuses parking 5 times -> falls back to hideApp.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3301, pid: 9321)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        guard case .parked(let parkedOrigin) = env.coord.supervisor.target(of: WindowID(3301)) else {
            Issue.record("Expected 3301 to be parked initially")
            return
        }
        let elA = try #require(env.coord.tracker.element(for: WindowID(3301)))
        let reqA = PlacementSupervisor.Request(id: WindowID(3301), pid: 9321, element: elA, target: .parked(parkedOrigin), followup: .check)
        env.coord.supervisor.displays = { env.coord.screenFrames }
        let tokenA = env.coord.supervisor.seedEpisodeForTest(reqA, answered: true)
        let clampedFrame = CGRect(x: 40, y: 60, width: 800, height: 600)
        for attempt in 0..<PlacementCheck.delays.count {
            env.coord.supervisor.judgeBatch([WindowID(3301): tokenA], frames: [WindowID(3301): clampedFrame], now: Date(timeIntervalSince1970: Double(attempt)))
        }
        #expect(env.coord.parkFailedPIDs.contains(9321))
        #expect(env.hiddenCalls.value == [9321])
        #expect(env.coord.stageHiddenPIDs.contains(9321))

        // Subsequent reconcile keeps 9321 hidden instead of retrying parking.
        await reconcileAndWait(env.coord)
        #expect(env.hiddenCalls.value == [9321])
        #expect(env.coord.stageHiddenPIDs.contains(9321))

        // Case B: App with a visible sibling window on active ws2 must NOT be hidden after .giveUp.
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3302, pid: 9322)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 3303, pid: 9322)
        await reconcileAndWait(env.coord)
        guard case .parked(let parkedOriginB) = env.coord.supervisor.target(of: WindowID(3302)) else {
            Issue.record("Expected 3302 to be parked initially")
            return
        }
        let elB = try #require(env.coord.tracker.element(for: WindowID(3302)))
        let reqB = PlacementSupervisor.Request(id: WindowID(3302), pid: 9322, element: elB, target: .parked(parkedOriginB), followup: .check)
        let tokenB = env.coord.supervisor.seedEpisodeForTest(reqB, answered: true)
        for attempt in 0..<PlacementCheck.delays.count {
            env.coord.supervisor.judgeBatch([WindowID(3302): tokenB], frames: [WindowID(3302): clampedFrame], now: Date(timeIntervalSince1970: Double(attempt)))
        }
        #expect(!env.coord.stageHiddenPIDs.contains(9322))
        #expect(env.hiddenCalls.value == [9321])
    }

    // Finding #7: Async positive menu bar extra probe recomputes hidden -> parked without stealing focus.
    @Test func asyncMenuBarExtraProbePositiveResultRecomputesHiddenToParkedSafely() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let pendingProbes = Box<[pid_t: [@MainActor (Bool) -> Void]]>([:])
        env.coord.probeMenuBarExtra = { pid, done in
            pendingProbes.value[pid, default: []].append(done)
        }
        let activated = Box<[pid_t]>([])
        env.coord.activateApp = { pid in activated.value.append(pid) }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3401, pid: 9341)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 3402, pid: 9342)
        await reconcileAndWait(env.coord)

        // Initially unknown -> stage-hidden.
        #expect(env.coord.stageHiddenPIDs == [9341])
        let probe9341 = try #require(pendingProbes.value[9341]?.first)

        // Simulate an active focus transition on ws2 (must not be disturbed by recompute).
        env.coord.stageFocusRetryDelay = 1.0
        _ = env.coord.state.focusWindow(WindowID(3402))
        env.coord.pendingStageFocus = (window: WindowID(3402), pid: 9342, since: .now)
        activated.value.removeAll()

        // Async probe returns positive -> controlled recompute unhides and parks 9341 without activating 9341.
        probe9341(true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(env.unhiddenCalls.value == [9341])
        #expect(!env.coord.stageHiddenPIDs.contains(9341))
        if case .parked = env.coord.supervisor.target(of: WindowID(3401)) {
            // expected
        } else {
            Issue.record("Expected 9341 window 3401 to switch from hidden to parked after async positive probe")
        }
        #expect(!activated.value.contains(9341))
        #expect(env.coord.pendingStageFocus?.window == WindowID(3402))

        // Positive probe when window cannot be safely parked (surrounded on all 4 sides) must NOT unhide.
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
        let left = DisplayInfo(id: 2, name: "L", frame: CGRect(x: -1000, y: -400, width: 1000, height: 1800),
                               visibleFrame: CGRect(x: -1000, y: -400, width: 1000, height: 1800), isMain: false)
        let right = DisplayInfo(id: 3, name: "R", frame: CGRect(x: 1600, y: -400, width: 1000, height: 1800),
                                visibleFrame: CGRect(x: 1600, y: -400, width: 1000, height: 1800), isMain: false)
        let top = DisplayInfo(id: 4, name: "T", frame: CGRect(x: 0, y: -800, width: 1600, height: 800),
                              visibleFrame: CGRect(x: 0, y: -800, width: 1600, height: 800), isMain: false)
        let bottom = DisplayInfo(id: 5, name: "B", frame: CGRect(x: 0, y: 1000, width: 1600, height: 800),
                                 visibleFrame: CGRect(x: 0, y: 1000, width: 1600, height: 800), isMain: false)
        env.coord.screens = [main, left, right, top, bottom]
        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3403, pid: 9343)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs.contains(9343))
        let unhideCountBefore = env.unhiddenCalls.value.count
        let probe9343 = try #require(pendingProbes.value[9343]?.first)
        probe9343(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(env.coord.stageHiddenPIDs.contains(9343))
        #expect(env.unhiddenCalls.value.count == unhideCountBefore)
    }

    // Finding #8: menuBarUnhideHoldPIDs is released both by proactive recheck and on reconcile after popup vanishes.
    @Test func menuBarUnhideHoldReleasesAndRehidesAfterPopupVanishesWithoutFocusEvent() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        env.coord.unhideGraceDelay = 0.04
        env.coord.menuBarUnhideHoldRecheckInterval = 0.05
        let front = Box<pid_t?>(9352)
        let popupOpen = Box<Bool>(true)
        env.coord.frontmostPID = { front.value }
        env.coord.hasAnyMenuBarPopup = { _, _ in popupOpen.value }

        _ = env.coord.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(env.coord, id: 3501, pid: 9351)
        _ = env.coord.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(env.coord, id: 3502, pid: 9352)
        await reconcileAndWait(env.coord)
        #expect(env.coord.stageHiddenPIDs == [9351])

        // A hidden > 1.5s; helper popup unhides A while B stays frontmost.
        env.coord.stageHideTime[9351] = .now - .seconds(2)
        env.coord.lastMenuBarClickTime = .now
        env.coord.trackerApplication(9351, hidden: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.menuBarUnhideHoldPIDs.contains(9351))
        #expect(env.coord.stageHideDeferredPIDs.contains(9351))
        #expect(env.hiddenCalls.value == [9351])

        // Popup disappears silently with no focus event -> proactive recheck releases hold and re-hides A.
        popupOpen.value = false
        try await Task.sleep(for: .milliseconds(120))
        #expect(!env.coord.menuBarUnhideHoldPIDs.contains(9351))
        #expect(!env.coord.stageHideDeferredPIDs.contains(9351))
        #expect(env.coord.stageHiddenPIDs.contains(9351))
        #expect(env.hiddenCalls.value == [9351, 9351])

        // Also verify manual reconcile after >12s clears hold immediately even if timer is long.
        env.coord.menuBarUnhideHoldRecheckInterval = 10
        popupOpen.value = true
        env.coord.stageHideTime[9351] = .now - .seconds(2)
        env.coord.lastMenuBarClickTime = .now
        env.coord.trackerApplication(9351, hidden: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(env.coord.menuBarUnhideHoldPIDs.contains(9351))

        popupOpen.value = false
        env.coord.lastMenuBarClickTime = .now - .seconds(12)
        env.coord.deferredUnhideChecks.removeValue(forKey: 9351)?.cancel()
        await reconcileAndWait(env.coord)
        #expect(!env.coord.menuBarUnhideHoldPIDs.contains(9351))
        #expect(!env.coord.stageHideDeferredPIDs.contains(9351))
        #expect(env.coord.stageHiddenPIDs.contains(9351))
    }

    // Round 2 #1: Rapid double select(emptyWS) preserves parked focus handoff without deferring.
    @Test(arguments: [false, true])
    func rapidDoubleSelectEmptyWorkspaceStillRelinquishesFocusWithoutDeferring(focusEcho: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let c = env.coord
        let handoffs = Box<[pid_t]>([])
        let front = Box<pid_t?>(9411)
        c.frontmostPID = { front.value }
        c.relinquishFocusFromParkedApp = { handoffs.value.append($0) }
        c.probeMenuBarExtra = { _, done in done(true) }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4101, pid: 9411)
        _ = c.state.focusWindow(WindowID(4101))
        c.observedFocus = WindowID(4101)
        await reconcileAndWait(c)

        c.select(env.ws2)
        if focusEcho {
            c.trackerWindowFocused(WindowID(4101))
            #expect(c.observedFocus == nil)
        }
        c.select(env.ws2)
        try await Task.sleep(for: .milliseconds(250))
        #expect(c.state.activeWorkspace[1] == env.ws2)
        #expect(!c.supervisor.isPlacing(WindowID(4101)))
        #expect(handoffs.value == [9411])
        #expect(!c.stageHideDeferredPIDs.contains(9411))

        // Switching back to ws1 immediately after select(ws2) cancels pending handoff and does not steal focus.
        handoffs.value.removeAll()
        c.select(env.ws2)
        c.select(env.ws1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.state.activeWorkspace[1] == env.ws1)
        #expect(handoffs.value.isEmpty)
    }

    @Test func focusingUnmanagedWindowOfSameAppCancelsInFlightHandoff() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let env = try makeCoordinator()
        let c = env.coord
        defer { c.shutdown() }
        let id = WindowID(4101)
        let liveFocus = Box<WindowID?>(id)
        let handoffs = Box<[pid_t]>([])
        c.frontmostPID = { 9411 }
        c.focusedManagedWindowForPID = { _ in liveFocus.value }
        c.relinquishFocusFromParkedApp = { handoffs.value.append($0) }
        c.probeMenuBarExtra = { _, done in done(true) }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: id.rawValue, pid: 9411)
        _ = c.state.focusWindow(id)
        c.observedFocus = id
        await reconcileAndWait(c)

        _ = c.state.switchTo(env.ws2, now: Date())
        await withCheckedContinuation { done in
            c.reconcileWindows(focus: nil) { done.resume() }
            #expect(c.supervisor.isPlacing(id))
            liveFocus.value = nil
            c.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        }
        #expect(handoffs.value.isEmpty)
    }

    @Test(arguments: [false, true])
    func parkingPreservesExpandedSizeAcrossReconciles(restoreFloat: Bool) async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        let env = try makeCoordinator()
        let c = env.coord
        defer { c.shutdown() }
        let left = CGRect(x: -1000, y: -400, width: 1000, height: 1800)
        let right = CGRect(x: 1600, y: -400, width: 1000, height: 1800)
        c.screens += [
            DisplayInfo(id: 2, name: "L", frame: left, visibleFrame: left, isMain: false),
            DisplayInfo(id: 3, name: "R", frame: right, visibleFrame: right, isMain: false),
        ]
        c.probeMenuBarExtra = { _, done in done(true) }
        let id = WindowID(5101)
        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: id.rawValue, pid: 9511)
        registerWindow(c, id: 5102, pid: 9512)
        _ = c.state.updateFrame(id, to: env.area, constrain: false)
        await reconcileAndWait(c)
        let small = try #require(c.supervisor.frame(of: id))
        let request = try #require(c.placementRequest(for: id))
        let token = c.supervisor.seedEpisodeForTest(request)
        c.supervisor.judgeBatch([id: token], frames: [id: small])
        #expect(c.supervisor.knownSize(of: id) == small.size)

        if restoreFloat { _ = c.state.setLayout(.float) }
        else { _ = c.state.removeWindow(WindowID(5102), now: .distantPast) }
        await reconcileAndWait(c)
        let expanded = try #require(c.supervisor.frame(of: id))
        #expect(expanded.width > small.width)
        _ = c.state.switchTo(env.ws2, now: .distantPast)
        for pass in 1...2 {
            await reconcileAndWait(c)
            guard case .parked(let origin) = c.supervisor.target(of: id) else {
                Issue.record("Expected the expanded window to stay parked")
                return
            }
            let parked = CGRect(origin: origin, size: expanded.size)
            #expect(ParkingGeometry.looksParked(parked, displays: c.screenFrames), "pass \(pass)")
            #expect(!right.intersects(parked) && !left.intersects(parked))
        }

        // If the app refused the expansion, its next measured size supersedes the estimate.
        let park = try #require(c.placementRequest(for: id))
        guard case .parked(let origin) = park.target else { return }
        let parkToken = c.supervisor.seedEpisodeForTest(park)
        c.supervisor.judgeBatch([id: parkToken], frames: [id: CGRect(origin: origin, size: small.size)])
        #expect(c.supervisor.hasMeasuredSize(of: id))
        #expect(c.supervisor.knownSize(of: id) == small.size)
    }

    // Round 2 #2: Measured size wins over planned .shown tile size during in-flight resize when parking.
    @Test func parkingDuringInFlightResizeUsesMeasuredSizeNotPlannedTileSize() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let c = env.coord
        let left = CGRect(x: -1000, y: -400, width: 1000, height: 1800)
        let right = CGRect(x: 1600, y: -400, width: 1000, height: 1800)
        c.screens += [
            DisplayInfo(id: 2, name: "L", frame: left, visibleFrame: left, isMain: false),
            DisplayInfo(id: 3, name: "R", frame: right, visibleFrame: right, isMain: false),
        ]
        c.probeMenuBarExtra = { pid, cb in cb(pid == 9412) }

        let id = WindowID(4102)
        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4102, pid: 9412)
        await reconcileAndWait(c)
        let real = try #require(c.supervisor.frame(of: id))
        #expect(abs(real.width - 1572) <= 2)

        registerWindow(c, id: 4103, pid: 9413)
        await reconcileAndWait(c)
        let req = try #require(c.placementRequest(for: id))
        let token = c.supervisor.seedEpisodeForTest(req, answered: true)
        c.supervisor.judgeBatch([id: token], frames: [id: real])
        #expect(c.supervisor.knownSize(of: id) == real.size)

        _ = c.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(c)
        guard case .parked(let origin) = c.supervisor.target(of: id) else {
            Issue.record("Expected window 4102 to be parked")
            return
        }
        let parked = CGRect(origin: origin, size: real.size)
        #expect(ParkingGeometry.looksParked(parked, displays: c.screenFrames))
        #expect(left.intersection(parked).isNull || left.intersection(parked).isEmpty)
        #expect(right.intersection(parked).isNull || right.intersection(parked).isEmpty)
    }

    // Round 2 #3: Background focus echoes on B keep A's active menu bar unhide hold intact until popup closes.
    @Test func menuBarUnhideHoldSurvivesBackgroundFocusEchoAndReleasesAfterPopupCloses() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let c = env.coord
        let popupOpen = Box(true)
        c.unhideGraceDelay = 0.04
        c.menuBarUnhideHoldRecheckInterval = 0.05
        c.frontmostPID = { 9415 }
        c.hasAnyMenuBarPopup = { _, _ in popupOpen.value }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4104, pid: 9414)
        _ = c.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(c, id: 4105, pid: 9415)
        _ = c.state.focusWindow(WindowID(4105))
        c.observedFocus = WindowID(4105)
        await reconcileAndWait(c)

        c.stageHideTime[9414] = .now - .seconds(2)
        c.lastMenuBarClickTime = .now
        c.trackerApplication(9414, hidden: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(c.menuBarUnhideHoldPIDs.contains(9414))

        // Focus echo on B while popup is still open must NOT clear hold or re-hide A.
        c.trackerWindowFocused(WindowID(4105))
        try await Task.sleep(for: .milliseconds(100))
        #expect(c.menuBarUnhideHoldPIDs.contains(9414))
        #expect(env.hiddenCalls.value == [9414])

        // Once popup closes, hold releases and A is re-hidden cleanly.
        popupOpen.value = false
        c.trackerWindowFocused(WindowID(4105))
        try await Task.sleep(for: .milliseconds(80))
        #expect(!c.menuBarUnhideHoldPIDs.contains(9414))
        #expect(c.stageHiddenPIDs.contains(9414))
        #expect(env.hiddenCalls.value == [9414, 9414])
    }

    // Round 2 #4: Focused native fullscreen window must not lose focus when sibling window is parked.
    @Test func switchingToEmptyWorkspacePreservesFocusedNativeFullscreenWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let c = env.coord
        let handoffs = Box<[pid_t]>([])
        c.frontmostPID = { 9416 }
        c.relinquishFocusFromParkedApp = { handoffs.value.append($0) }
        c.focusedManagedWindowForPID = { _ in WindowID(4106) }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4106, pid: 9416)
        registerWindow(c, id: 4107, pid: 9416)
        c.state.setFullscreen(WindowID(4106), true)
        await reconcileAndWait(c)
        c.observedFocus = WindowID(4106)

        _ = c.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(c)
        #expect(env.hiddenCalls.value.isEmpty)
        #expect(handoffs.value.isEmpty)
        #expect(c.observedFocus == WindowID(4106))
    }

    // Round 2 #7: Destroying a park-failed window clears failure state for healthy sibling windows.
    @Test func destroyingParkFailedWindowClearsFailureForHealthySiblingWindow() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let c = env.coord
        c.probeMenuBarExtra = { _, cb in cb(true) }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4221, pid: 9431)
        _ = c.state.switchTo(env.ws2, now: .distantPast)
        registerWindow(c, id: 4222, pid: 9431)
        await reconcileAndWait(c)

        let id = WindowID(4221)
        let req = try #require(c.placementRequest(for: id))
        let token = c.supervisor.seedEpisodeForTest(req, answered: false)
        for _ in PlacementCheck.delays {
            c.supervisor.judgeBatch([id: token], frames: [:])
        }
        #expect(c.parkFailedWindowIDs.contains(id))
        #expect(c.parkFailedPIDs.contains(9431))

        c.trackerWindowDestroyed(id)
        _ = c.state.switchTo(env.ws1, now: .distantPast)
        await reconcileAndWait(c)
        #expect(!c.parkFailedWindowIDs.contains(id))
        #expect(!c.parkFailedPIDs.contains(9431))
        #expect(env.hiddenCalls.value.isEmpty)
        if case .parked = c.supervisor.target(of: WindowID(4222)) {
            // expected
        } else {
            Issue.record("Expected healthy sibling window 4222 to remain parked")
        }
    }

    // Round 2 #8: Async menu bar probe callback never calls synchronous main-thread AX frame reads.
    @Test func asyncMenuBarProbeDoesNotCallSynchronousMainThreadAXFrameRead() async throws {
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let env = try makeCoordinator()
        defer { env.coord.shutdown() }
        let c = env.coord
        let callback = Box<(@MainActor (Bool) -> Void)?>(nil)
        c.probeMenuBarExtra = { _, done in callback.value = done }
        let reads = Box(0)
        c.readWindowFrame = { _, _ in
            if Thread.isMainThread { reads.value += 1 }
            return nil
        }

        _ = c.state.switchTo(env.ws1, now: .distantPast)
        registerWindow(c, id: 4201, pid: 9421)
        _ = c.state.switchTo(env.ws2, now: .distantPast)
        await reconcileAndWait(c)
        #expect(c.stageHiddenPIDs.contains(9421))

        let cb = try #require(callback.value)
        cb(true)
        #expect(reads.value == 0)
    }
}
