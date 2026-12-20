import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

@Suite("Zoom state machine & config")
struct ZoomStateTests {
    private let disp = DisplayInfo(id: 1, name: "Main", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                   visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)

    private func makeState(layout: String = "tiles") throws -> (WorkspaceState, WorkspaceID, WorkspaceID, CGRect) {
        let cfg = try ConfigLoader.resolve(data: Data(#"{"dimInactiveWindows":true,"workspaces":[{"name":"One","layout":"\#(layout)"},{"name":"Two","layout":"tiles"}]}"#.utf8)).config
        let state = WorkspaceState(config: cfg, displays: [disp])
        let ws1 = state.workspaces[0].id, ws2 = state.workspaces[1].id
        let area = try #require(state.area(of: ws1))
        return (state, ws1, ws2, area)
    }

    private func add(_ state: inout WorkspaceState, id: UInt32, pid: pid_t, bundleID: String? = nil, frame: CGRect = CGRect(x: 50, y: 50, width: 600, height: 400)) {
        _ = state.assignNewWindow(.init(id: WindowID(id), pid: pid, bundleID: bundleID, frame: frame), now: .distantPast)
    }

    @Test func singleWindowDeckAndFreeAreNoOps() throws {
        var (tiles, ws1, _, _) = try makeState(layout: "tiles")
        add(&tiles, id: 1, pid: 101)
        #expect(!tiles.canToggleZoom(in: ws1, allowFallback: true))
        #expect(tiles.perform(.toggleZoom, now: .distantPast) == .none)
        #expect(!tiles.isZoomed(ws1))

        var (deck, dws, _, _) = try makeState(layout: "deck")
        add(&deck, id: 1, pid: 101); add(&deck, id: 2, pid: 102)
        #expect(!deck.canToggleZoom(in: dws, allowFallback: true))
        #expect(deck.perform(.toggleZoom, now: .distantPast) == .none)

        var (free, fws, _, _) = try makeState(layout: "free")
        add(&free, id: 1, pid: 101); add(&free, id: 2, pid: 102)
        #expect(!free.canToggleZoom(in: fws, allowFallback: true))
        #expect(free.perform(.toggleZoom, now: .distantPast) == .none)
    }

    @Test func zoomFillsAvailableFrameAndUnzoomRestoresExactCells() throws {
        var (state, ws1, _, area) = try makeState()
        add(&state, id: 1, pid: 101); add(&state, id: 2, pid: 102)
        _ = state.focusWindow(WindowID(1))
        let beforeFrames = state.placedFrames(in: ws1)
        let beforeTree = try #require(state.workspace(ws1)?.tree)

        let tIn = state.perform(.toggleZoom, now: Date())
        #expect(tIn.layoutChanged && tIn.focusWindow == WindowID(1))
        #expect(state.isZoomed(ws1))
        #expect(state.zoomedWindow(in: ws1) == WindowID(1))
        #expect(state.tuckedTiledWindows(in: ws1) == [WindowID(2)])
        #expect(state.placedFrame(of: WindowID(1)) == area)
        #expect(state.placedFrame(of: WindowID(2)) == beforeFrames[WindowID(2)])
        #expect(state.isVisible(WindowID(1)) && !state.isVisible(WindowID(2)))
        #expect(state.windowsToDim().isEmpty)
        #expect(state.focusedTiledWindow(in: ws1, focus: WindowID(1)) == nil)

        let plan = state.placementPlan()
        #expect(plan.first { $0.id == WindowID(1) }?.frame == area)
        #expect(plan.first { $0.id == WindowID(1) }?.isVisible == true)
        #expect(plan.first { $0.id == WindowID(2) }?.isVisible == false)

        let tOut = state.perform(.toggleZoom, now: Date())
        #expect(tOut.layoutChanged && tOut.focusWindow == WindowID(1))
        #expect(!state.isZoomed(ws1))
        #expect(state.workspace(ws1)?.tree == beforeTree)
        #expect(state.placedFrames(in: ws1) == beforeFrames)
        #expect(state.isVisible(WindowID(1)) && state.isVisible(WindowID(2)))
    }

    @Test func focusingPeerOrDirectionalNeighborExitsZoomWhileDeadEndStaysZoomed() throws {
        var (state, ws1, _, _) = try makeState()
        add(&state, id: 1, pid: 101); add(&state, id: 2, pid: 102)
        _ = state.focusWindow(WindowID(1))
        let f1 = try #require(state.placedFrame(of: WindowID(1)))
        let f2 = try #require(state.placedFrame(of: WindowID(2)))
        let neighborDir: Direction = f2.midX > f1.midX ? .right : .left
        let deadEndDir: Direction = f2.midX > f1.midX ? .left : .right

        _ = state.perform(.toggleZoom, now: .distantPast)
        #expect(state.perform(.focus(deadEndDir), now: .distantPast) == .none)
        #expect(state.isZoomed(ws1))

        let tf = state.perform(.focus(neighborDir), now: .distantPast)
        #expect(tf.layoutChanged && tf.focusWindow == WindowID(2))
        #expect(!state.isZoomed(ws1))

        // Focus peer directly exits zoom.
        _ = state.toggleZoom(target: WindowID(2), now: .distantPast)
        #expect(state.zoomedWindow(in: ws1) == WindowID(2))
        let direct = state.focusWindow(WindowID(1))
        #expect(direct.layoutChanged)
        #expect(!state.isZoomed(ws1))

        // noteFocus after echo window exits zoom.
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        _ = state.toggleZoom(target: WindowID(1), now: now)
        #expect(state.noteFocus(WindowID(2), now: now.addingTimeInterval(0.2)) == .none)
        #expect(state.isZoomed(ws1))
        state.clearFocusEcho(for: 102)
        #expect(state.noteFocus(WindowID(2), now: now.addingTimeInterval(0.2)).layoutChanged)
        #expect(!state.isZoomed(ws1))
    }

    @Test func floatingWindowsPreserveZoomWhileNewTiledWindowsExitZoom() throws {
        var (state, ws1, ws2, _) = try makeState()
        add(&state, id: 1, pid: 101); add(&state, id: 2, pid: 102)
        _ = state.assignNewWindow(.init(id: WindowID(3), pid: 103, bundleID: nil, frame: CGRect(x: 200, y: 200, width: 320, height: 240), isResizable: false), now: .distantPast)
        #expect(state.windows[WindowID(3)]?.isFloating == true)

        _ = state.focusWindow(WindowID(1))
        _ = state.perform(.toggleZoom, now: .distantPast)
        #expect(state.isVisible(WindowID(3)))
        #expect(state.focusWindow(WindowID(3)).focusWindow == WindowID(3))
        #expect(state.isZoomed(ws1))
        #expect(state.windowsToDim(focusedWindow: WindowID(3)) == [WindowID(1)])

        // New floating window preserves zoom.
        _ = state.assignNewWindow(.init(id: WindowID(4), pid: 104, bundleID: nil, frame: CGRect(x: 250, y: 250, width: 300, height: 200), isResizable: false), now: .distantPast)
        #expect(state.isZoomed(ws1))

        // New tiled window exits zoom.
        let newTiled = state.assignNewWindow(.init(id: WindowID(5), pid: 105, bundleID: nil, frame: CGRect(x: 80, y: 80, width: 500, height: 400)), now: .distantPast)
        #expect(newTiled.layoutChanged)
        #expect(!state.isZoomed(ws1))

        // Moving a tiled window into a zoomed workspace exits zoom.
        _ = state.switchTo(ws2, now: .distantPast)
        add(&state, id: 6, pid: 106)
        _ = state.switchTo(ws1, now: .distantPast)
        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        #expect(state.isZoomed(ws1))
        _ = state.moveWindow(WindowID(6), to: ws1, now: .distantPast)
        #expect(!state.isZoomed(ws1))
    }

    @Test func zoomPersistsAcrossWorkspaceSwitchAndHandlesSuspensionAndClosing() throws {
        var (state, ws1, ws2, _) = try makeState()
        add(&state, id: 1, pid: 101); add(&state, id: 2, pid: 102); add(&state, id: 3, pid: 103)
        _ = state.focusWindow(WindowID(1))
        _ = state.perform(.toggleZoom, now: .distantPast)

        // Switching away and back preserves zoom and focuses zoomed window.
        _ = state.switchTo(ws2, now: .distantPast)
        #expect(state.isZoomed(ws1))
        let back = state.switchTo(ws1, now: .distantPast)
        #expect(back.focusWindow == WindowID(1))
        #expect(state.isZoomed(ws1))

        // switchToWindow on tucked peer exits zoom.
        _ = state.switchTo(ws2, now: .distantPast)
        let jump = state.switchToWindow(WindowID(2), now: .distantPast)
        #expect(jump.focusWindow == WindowID(2))
        #expect(!state.isZoomed(ws1))

        // Removing 1 of 3 peers keeps zoom; removing 1 of 2 clears zoom.
        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        _ = state.removeWindow(WindowID(3), now: .distantPast)
        #expect(state.isZoomed(ws1))
        _ = state.removeWindow(WindowID(2), now: .distantPast)
        #expect(!state.isZoomed(ws1))

        // Re-add peer; minimizing / hiding / fullscreening / floating zoomed window clears zoom.
        add(&state, id: 4, pid: 104)
        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        state.setMinimized(WindowID(1), true)
        #expect(!state.isZoomed(ws1))
        state.setMinimized(WindowID(1), false)

        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        state.setAppHidden(pid: 101, true)
        #expect(!state.isZoomed(ws1))
        state.setAppHidden(pid: 101, false)

        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        state.setFullscreen(WindowID(1), true)
        #expect(!state.isZoomed(ws1))
        state.setFullscreen(WindowID(1), false)

        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        _ = state.focusWindow(WindowID(1))
        _ = state.perform(.toggleFloat, now: .distantPast)
        #expect(!state.isZoomed(ws1))
        _ = state.perform(.toggleFloat, now: .distantPast)
        #expect(!state.isZoomed(ws1))

        // setLayout & clearAllZooms clear zoom; restoreLayout sanitizes invalid zoom.
        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        _ = state.perform(.setLayout(.stack), now: .distantPast)
        #expect(!state.isZoomed(ws1))
        _ = state.perform(.setLayout(.bsp), now: .distantPast)
        _ = state.toggleZoom(target: WindowID(1), now: .distantPast)
        state.clearAllZooms()
        #expect(!state.isZoomed(ws1))

        let tree = try #require(state.workspace(ws1)?.tree)
        state.restoreLayout(of: ws1, mode: .bsp, tree: tree, zoomedWindow: WindowID(999))
        #expect(!state.isZoomed(ws1))
    }

    @Test func configRoundTripsToggleZoomAndLeavesDefaultUnbound() throws {
        let def = try ConfigLoader.resolve(data: Data("{}".utf8))
        #expect(def.warnings.isEmpty)
        #expect(!def.config.hotkeys.contains { $0.command == .toggleZoom })

        let loaded = try ConfigLoader.resolve(data: Data(#"{"hotkeys":{"ctrl+opt+f":"toggle-zoom"}}"#.utf8))
        #expect(loaded.warnings.isEmpty)
        #expect(loaded.config.hotkeys == [HotkeyBinding(combo: try #require(KeyCombo(parsing: "ctrl+opt+f")), command: .toggleZoom)])
        #expect(ConfigLoader.text(for: .toggleZoom, workspaces: loaded.config.workspaces) == "toggle-zoom")
        #expect(ConfigLoader.hotkeyEntries(for: loaded.config.hotkeys, workspaces: loaded.config.workspaces) == ["ctrl+alt+f": "toggle-zoom"])
    }

    @Test func zoomExitPathsClearZoomEchoWhilePreservingMoveAndRouteEcho() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 2000)

        // Exact Issue 1 repro: zoom A -> focus B exits zoom -> noteFocus(C) at +0.4s succeeds -> moveFocusedWindow moves C, not B.
        var (state, ws1, ws2, _) = try makeState()
        add(&state, id: 1, pid: 101); add(&state, id: 2, pid: 102); add(&state, id: 3, pid: 103)
        _ = state.focusWindow(WindowID(1))
        _ = state.toggleZoom(now: t0)
        #expect(state.isFocusEcho(WindowID(3), now: t0.addingTimeInterval(0.4)))
        let exitByFocus = state.focusWindow(WindowID(2))
        #expect(exitByFocus.layoutChanged && !state.isZoomed(ws1))
        #expect(!state.isFocusEcho(WindowID(3), now: t0.addingTimeInterval(0.4)))
        let focusC = state.noteFocus(WindowID(3), now: t0.addingTimeInterval(0.4))
        #expect(state.focusedWindow == WindowID(3))
        #expect(focusC.focusDisplay == disp.id)
        _ = state.moveFocusedWindow(to: ws2, now: t0.addingTimeInterval(0.45))
        #expect(state.windows[WindowID(3)]?.workspace == ws2)
        #expect(state.windows[WindowID(2)]?.workspace == ws1)
        // Non-zoom move echo on window 3 is still active!
        #expect(state.isFocusEcho(WindowID(3), now: t0.addingTimeInterval(0.55)))

        // Non-zoom echo from moveWindow / assignNewWindow routing survives zoom exit.
        let routedCfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One","layout":"tiles"},{"name":"Two","layout":"tiles"}],"appRules":[{"bundleId":"com.example.bg","workspace":"Two"}]}"#.utf8)).config
        var rState = WorkspaceState(config: routedCfg, displays: [disp])
        let rws1 = rState.workspaces[0].id
        _ = rState.assignNewWindow(.init(id: WindowID(10), pid: 201, bundleID: nil, frame: CGRect(x: 40, y: 40, width: 600, height: 400)), now: t0)
        _ = rState.assignNewWindow(.init(id: WindowID(11), pid: 202, bundleID: nil, frame: CGRect(x: 40, y: 40, width: 600, height: 400)), now: t0)
        _ = rState.assignNewWindow(.init(id: WindowID(12), pid: 203, bundleID: "com.example.bg", frame: CGRect(x: 40, y: 40, width: 600, height: 400)), now: t0)
        _ = rState.switchTo(rws1, now: t0)
        _ = rState.focusWindow(WindowID(10))
        _ = rState.toggleZoom(now: t0)
        _ = rState.focusWindow(WindowID(11))
        #expect(rState.isFocusEcho(WindowID(12), now: t0.addingTimeInterval(0.4)))

        // Move a window into a zoomed workspace: its own move echo stays intact while peer zoom echo clears.
        var (mState, mws1, mws2, _) = try makeState()
        add(&mState, id: 20, pid: 301); add(&mState, id: 21, pid: 302); add(&mState, id: 22, pid: 303)
        _ = mState.switchTo(mws2, now: t0)
        add(&mState, id: 23, pid: 304)
        _ = mState.switchTo(mws1, now: t0)
        _ = mState.focusWindow(WindowID(20))
        _ = mState.toggleZoom(now: t0)
        _ = mState.moveWindow(WindowID(23), to: mws1, now: t0)
        #expect(!mState.isZoomed(mws1))
        #expect(!mState.isFocusEcho(WindowID(21), now: t0.addingTimeInterval(0.4)))
        #expect(!mState.isFocusEcho(WindowID(22), now: t0.addingTimeInterval(0.4)))
        #expect(mState.isFocusEcho(WindowID(23), now: t0.addingTimeInterval(0.4)))

        // All other zoom-exit paths clear peer zoomEchoUntil at +0.4s.
        let exitPaths: [(String, (inout WorkspaceState, WorkspaceID) -> Void)] = [
            ("directionalFocus", { s, _ in
                let f1 = s.placedFrame(of: WindowID(1))!, f2 = s.placedFrame(of: WindowID(2))!
                _ = s.perform(.focus(f2.midX > f1.midX ? .right : .left), now: t0)
            }),
            ("assignNewWindow", { s, _ in
                _ = s.assignNewWindow(.init(id: WindowID(99), pid: 999, bundleID: nil, frame: CGRect(x: 40, y: 40, width: 500, height: 400)), now: t0)
            }),
            ("removeWindow", { s, _ in _ = s.removeWindow(WindowID(1), now: t0) }),
            ("setMinimized", { s, _ in _ = s.setMinimized(WindowID(1), true, now: t0) }),
            ("setAppHidden", { s, _ in s.setAppHidden(pid: 101, true) }),
            ("setFullscreen", { s, _ in s.setFullscreen(WindowID(1), true) }),
            ("toggleFloat", { s, _ in _ = s.focusWindow(WindowID(1)); _ = s.perform(.toggleFloat, now: t0) }),
            ("setLayout", { s, _ in _ = s.perform(.setLayout(.stack), now: t0) }),
            ("restoreLayout", { s, ws in
                let tree = s.workspace(ws)!.tree
                s.restoreLayout(of: ws, mode: .bsp, tree: tree, zoomedWindow: nil)
            }),
            ("clearAllZooms", { s, _ in s.clearAllZooms() }),
        ]
        for (label, exitAction) in exitPaths {
            var (s, sws, _, _) = try makeState()
            add(&s, id: 1, pid: 101); add(&s, id: 2, pid: 102); add(&s, id: 3, pid: 103)
            _ = s.focusWindow(WindowID(1))
            _ = s.toggleZoom(now: t0)
            #expect(s.isFocusEcho(WindowID(3), now: t0.addingTimeInterval(0.4)), "setup failed for \(label)")
            exitAction(&s, sws)
            #expect(!s.isZoomed(sws), "expected exit for \(label)")
            #expect(!s.isFocusEcho(WindowID(3), now: t0.addingTimeInterval(0.4)), "stale zoomEchoUntil after \(label)")
        }
    }

    @Test func explicitRestoreKeepsEarlierMoveEchoForTheSamePeer() throws {
        var (state, one, two, _) = try makeState()
        add(&state, id: 1, pid: 101)
        add(&state, id: 2, pid: 102)
        let peer = WindowID(2), start = Date(timeIntervalSinceReferenceDate: 3000)
        _ = state.moveWindow(peer, to: two, now: start)
        _ = state.moveWindow(peer, to: one, now: start)
        _ = state.toggleZoom(target: WindowID(1), now: start.addingTimeInterval(0.2))
        _ = state.toggleZoom(now: start.addingTimeInterval(0.3))
        #expect(!state.isZoomed(one))
        #expect(state.isFocusEcho(peer, now: start.addingTimeInterval(0.4)))
        #expect(!state.isFocusEcho(peer, now: start.addingTimeInterval(0.7)))
    }

    @Test func setSplitRatioIsBlockedWhileZoomed() throws {
        var (state, ws1, _, _) = try makeState()
        add(&state, id: 1, pid: 101); add(&state, id: 2, pid: 102)
        let split = try #require(state.splits(in: ws1).first)
        let treeBefore = try #require(state.workspace(ws1)?.tree)

        _ = state.focusWindow(WindowID(1))
        _ = state.toggleZoom(now: .distantPast)
        let changed = state.setSplitRatio(in: ws1, at: split.path, to: 0.189, from: treeBefore)
        #expect(!changed)
        #expect(state.workspace(ws1)?.tree == treeBefore)
    }
}
