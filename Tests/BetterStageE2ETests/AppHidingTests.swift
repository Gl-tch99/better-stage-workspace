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
}
