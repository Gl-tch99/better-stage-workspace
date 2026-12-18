import AppKit
import ApplicationServices
import QuartzCore
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite(.serialized)
struct TileFocusContainerTests {
    private func makeLiveCoordinator(tempDir: URL, innerGap: Double = 8) throws -> Coordinator {
        let json = """
        {
          "workspaces": [ { "name": "Code", "layout": "tiles" }, { "name": "Deck", "layout": "deck" } ],
          "gaps": { "outer": 12, "inner": \(innerGap) },
          "container": { "style": "glass", "opacity": 0.16, "blur": 1.0 }
        }
        """
        let stored = try JSONDecoder().decode(StoredSettings.self, from: Data(json.utf8))
        SettingsStore.demo = stored
        let coord = Coordinator(demo: false, recovery: RecoveryStore(url: tempDir.appendingPathComponent("recovery.json")))
        coord.trackingStarted = true
        coord.setUpStage()
        coord.applyTheme()
        return coord
    }

    @Test func focusContainerTracksFocusSwitchesAndEdgeCases() throws {
        let savedDemo = SettingsStore.demo
        let savedContainer = StageAppearance.shared.container
        let savedTheme = StageAppearance.shared.theme
        let savedRT = StageAppearance.shared.reduceTransparency
        let savedHC = StageAppearance.shared.increaseContrast
        let savedOnChange = StageAppearance.shared.onChange
        let savedOnContainerChange = StageAppearance.shared.onContainerChange
        defer {
            SettingsStore.demo = savedDemo
            StageAppearance.shared.container = savedContainer
            StageAppearance.shared.theme = savedTheme
            StageAppearance.shared.reduceTransparency = savedRT
            StageAppearance.shared.increaseContrast = savedHC
            StageAppearance.shared.onChange = savedOnChange
            StageAppearance.shared.onContainerChange = savedOnContainerChange
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-tile-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coord = try makeLiveCoordinator(tempDir: tempDir)
        defer { coord.shutdown() }

        let main = try #require(coord.state.mainDisplay)
        let display = try #require(coord.state.display(main))
        let visible = display.visibleFrame
        let area = try #require(coord.state.availableFrame(for: main))
        let wsID = try #require(coord.state.activeWorkspace[main])
        let w1 = WindowID(101), w2 = WindowID(102), wFloat = WindowID(103)

        _ = coord.state.assignNewWindow(.init(id: w1, pid: 5001, bundleID: nil, frame: area), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w2, pid: 5002, bundleID: nil, frame: area), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: wFloat, pid: 5003, bundleID: nil, frame: CGRect(x: area.minX + 40, y: area.minY + 40, width: 320, height: 220), isResizable: false), now: .distantPast)

        let placed = coord.state.placedFrames(in: wsID)
        let f1 = try #require(placed[w1])
        // Simulate a grid-snapped shorter window for w2 (20pt shorter at bottom).
        let f2Snapped = CGRect(x: try #require(placed[w2]).minX, y: try #require(placed[w2]).minY,
                               width: try #require(placed[w2]).width, height: try #require(placed[w2]).height - 20)
        coord.resolveDimFrames = { ids in
            var out: [WindowID: CGRect] = [:]
            for id in ids {
                if id == w1 { out[id] = f1 }
                else if id == w2 { out[id] = f2Snapped }
            }
            return out
        }

        // 1. Focus w1 -> container visible and aligns around f1.
        coord.observedFocus = w1
        _ = coord.state.noteFocus(w1, now: .distantPast)
        coord.refreshStage(animated: false)
        let local1 = try #require(coord.stage.workspaceSurface.focusContainerFrame)
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)
        let ax1 = CGRect(x: visible.minX + local1.minX, y: visible.maxY - local1.maxY, width: local1.width, height: local1.height)
        #expect(ax1.contains(f1))
        #expect(abs((f1.minX - ax1.minX) - StageGeometry.focusedTilePadding) < 0.01)

        // 2. Focus w2 -> container follows w2 and aligns symmetrically to snapped real CG frame.
        coord.observedFocus = w2
        _ = coord.state.noteFocus(w2, now: .distantPast)
        coord.refreshFocusOnly()
        let local2 = try #require(coord.stage.workspaceSurface.focusContainerFrame)
        let ax2 = CGRect(x: visible.minX + local2.minX, y: visible.maxY - local2.maxY, width: local2.width, height: local2.height)
        #expect(ax2.contains(f2Snapped))
        #expect(abs((ax2.maxY - f2Snapped.maxY) - StageGeometry.focusedTilePadding) < 0.01)

        // 3. Dialog owned by w2's pid keeps focus container on w2; focus outside hides it.
        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: 5002)
        coord.refreshFocusOnly()
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)

        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        coord.refreshFocusOnly()
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)

        // Restore focus to w2, then focus floating window wFloat -> hidden.
        coord.observedFocus = w2
        _ = coord.state.noteFocus(w2, now: .distantPast)
        coord.refreshFocusOnly()
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)

        coord.observedFocus = wFloat
        _ = coord.state.noteFocus(wFloat, now: .distantPast)
        coord.refreshFocusOnly()
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)

        // Restore w2, open/close Overview -> hidden while open, restored on close.
        coord.observedFocus = w2
        _ = coord.state.noteFocus(w2, now: .distantPast)
        coord.refreshFocusOnly()
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)

        coord.openOverview()
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)
        coord.closeOverview()
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)

        // Dragging a tile hides container during interaction, then restoring clears it back in.
        coord.interaction = .init(window: w2, start: f2Snapped, grab: CGPoint(x: f2Snapped.midX, y: f2Snapped.midY), tree: nil, lastFrame: f2Snapped)
        coord.updateTileFocusHighlight(animated: false)
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)
        coord.interaction = nil
        coord.updateTileFocusHighlight(animated: false)
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)

        // Switching to Deck layout hides container.
        _ = coord.state.setLayout(.stack)
        coord.refreshStage(animated: false)
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)
    }

    @Test func transparentOuterContainerKeepsBackdropAliveOnlyWhileFocusContainerVisible() throws {
        let savedDemo = SettingsStore.demo
        let savedContainer = StageAppearance.shared.container
        let savedRT = StageAppearance.shared.reduceTransparency
        let savedHC = StageAppearance.shared.increaseContrast
        let savedOnChange = StageAppearance.shared.onChange
        let savedOnContainerChange = StageAppearance.shared.onContainerChange
        defer {
            SettingsStore.demo = savedDemo
            StageAppearance.shared.container = savedContainer
            StageAppearance.shared.reduceTransparency = savedRT
            StageAppearance.shared.increaseContrast = savedHC
            StageAppearance.shared.onChange = savedOnChange
            StageAppearance.shared.onContainerChange = savedOnContainerChange
        }

        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-transp-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coord = try makeLiveCoordinator(tempDir: tempDir)
        defer { coord.shutdown() }

        let main = try #require(coord.state.mainDisplay)
        let area = try #require(coord.state.availableFrame(for: main))
        let wsID = try #require(coord.state.activeWorkspace[main])
        let w1 = WindowID(201), w2 = WindowID(202)
        _ = coord.state.assignNewWindow(.init(id: w1, pid: 6001, bundleID: nil, frame: area), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w2, pid: 6002, bundleID: nil, frame: area), now: .distantPast)
        let placed = coord.state.placedFrames(in: wsID)
        coord.resolveDimFrames = { ids in
            var out: [WindowID: CGRect] = [:]
            for id in ids { if let f = placed[id] { out[id] = f } }
            return out
        }
        coord.observedFocus = w1
        _ = coord.state.noteFocus(w1, now: .distantPast)
        coord.refreshStage(animated: false)

        let backdrop = try #require(app.windows.first {
            $0 is NSPanel && $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
                && $0.windowNumber != coord.stage.workspaceSurface.taskbarWindowNumber
        })
        let glass = try #require(backdrop.contentView?.subviews.compactMap { $0 as? WorkspaceGlassView }.first)
        let focusView = try #require(backdrop.contentView?.subviews.compactMap { $0 as? TileFocusContainerView }.first)
        #expect(focusView.hitTest(.zero) == nil)

        // Preview fully transparent outer container: outer glass hides, backdrop stays visible for focusView.
        coord.previewContainer(ContainerSettings(style: .glass, opacity: 0.0, blur: 0.0))
        #expect(glass.isHidden)
        #expect(!focusView.isHidden)
        #expect(backdrop.isVisible)

        // When focus leaves managed windows in transparent outer mode, backdrop orders out cleanly.
        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        coord.refreshFocusOnly()
        #expect(focusView.isHidden)
        #expect(!backdrop.isVisible)

        // Previewing regular/opaque/accessibility updates focusView styling without crashing or showing glass.
        coord.observedFocus = w2
        _ = coord.state.noteFocus(w2, now: .distantPast)
        coord.refreshFocusOnly()
        #expect(backdrop.isVisible)
        for (style, opacity, blur, rt, hc) in [
            (ContainerStyle.regular, 0.30, 0.65, false, false),
            (ContainerStyle.glass, 0.40, 0.0, false, true),
            (ContainerStyle.glass, 1.0, 0.0, true, true),
        ] {
            coord.stage.appearance.reduceTransparency = rt
            coord.stage.appearance.increaseContrast = hc
            coord.previewContainer(ContainerSettings(style: style, opacity: opacity, blur: blur))
            #expect(!focusView.isHidden)
            #expect(backdrop.isVisible)
        }
    }

    @Test func demoDesktopShowsAndUpdatesFocusContainer() throws {
        let savedDemo = SettingsStore.demo
        let savedContainer = StageAppearance.shared.container
        let savedOnChange = StageAppearance.shared.onChange
        let savedOnContainerChange = StageAppearance.shared.onContainerChange
        defer {
            SettingsStore.demo = savedDemo
            StageAppearance.shared.container = savedContainer
            StageAppearance.shared.onChange = savedOnChange
            StageAppearance.shared.onContainerChange = savedOnContainerChange
        }

        let coord = Coordinator(demo: true)
        coord.setUpStage()
        coord.applyTheme()
        coord.refreshStage(animated: false)
        defer { coord.shutdown() }

        let desktop = try #require(coord.stage.demoDesktop)
        let main = try #require(coord.state.mainDisplay)
        let wsID = try #require(coord.state.activeWorkspace[main])
        let tiled = coord.state.visibleTiledWindows(in: wsID)
        #expect(tiled.count >= 2)

        _ = coord.state.focusWindow(tiled[0])
        coord.refreshFocusOnly()
        let f0 = try #require(desktop.focusContainerFrame)

        _ = coord.state.focusWindow(tiled[1])
        coord.refreshFocusOnly()
        let f1 = try #require(desktop.focusContainerFrame)
        #expect(f0 != f1)
    }

    @Test func offSpaceOrParkedFocusedWindowHidesContainer() throws {
        let savedDemo = SettingsStore.demo
        defer { SettingsStore.demo = savedDemo }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-offspace-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coord = try makeLiveCoordinator(tempDir: tempDir)
        defer { coord.shutdown() }

        let main = try #require(coord.state.mainDisplay)
        let area = try #require(coord.state.availableFrame(for: main))
        let wsID = try #require(coord.state.activeWorkspace[main])
        let w1 = WindowID(301), w2 = WindowID(302)
        _ = coord.state.assignNewWindow(.init(id: w1, pid: 7001, bundleID: nil, frame: area), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w2, pid: 7002, bundleID: nil, frame: area), now: .distantPast)
        let placed = coord.state.placedFrames(in: wsID)
        let f1 = try #require(placed[w1])

        // 1. Focused window missing from onscreen CGWindowList (e.g. another macOS Space) -> hidden.
        coord.resolveDimFrames = { _ in [:] }
        coord.observedFocus = w1
        _ = coord.state.noteFocus(w1, now: .distantPast)
        coord.refreshStage(animated: false)
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)

        // 2. Focused window reports parked offscreen frame -> hidden.
        let parkedOrigin = ParkingGeometry.parkedOrigin(windowSize: f1.size, display: coord.screens[0].frame, allDisplays: coord.screenFrames)
        coord.resolveDimFrames = { _ in [w1: CGRect(origin: parkedOrigin, size: f1.size)] }
        coord.refreshFocusOnly()
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)

        // 3. Focused window appears onscreen (even if neighbor is off-space) -> visible at f1.
        coord.resolveDimFrames = { ids in ids.contains(w1) ? [w1: f1] : [:] }
        coord.refreshFocusOnly()
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)
    }

    @Test func inFlightPlacementUsesPlannedFrameInsteadOfStaleLiveFrame() async throws {
        let savedDemo = SettingsStore.demo
        defer { SettingsStore.demo = savedDemo }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-inflight-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let placer = WindowPlacer()
        let gate = DispatchSemaphore(value: 0)
        final class Flag: @unchecked Sendable {
            let lock = NSLock()
            var value = false
            func set() { lock.withLock { value = true } }
            func get() -> Bool { lock.withLock { value } }
        }
        let entered = Flag()
        placer.readEnhancedUI = { _, _ in
            entered.set()
            gate.wait()
            return false
        }
        let stored = try JSONDecoder().decode(StoredSettings.self, from: Data(#"{"workspaces":[{"name":"Code","layout":"tiles"}]}"#.utf8))
        SettingsStore.demo = stored
        let coord = Coordinator(demo: false, recovery: RecoveryStore(url: tempDir.appendingPathComponent("recovery.json")), placer: placer)
        coord.trackingStarted = true
        coord.setUpStage()
        coord.applyTheme()
        defer {
            gate.signal()
            coord.shutdown()
        }

        let main = try #require(coord.state.mainDisplay)
        let display = try #require(coord.state.display(main))
        let visible = display.visibleFrame
        let area = try #require(coord.state.availableFrame(for: main))
        let wsID = try #require(coord.state.activeWorkspace[main])
        let w1 = WindowID(401), w2 = WindowID(402)
        _ = coord.state.assignNewWindow(.init(id: w1, pid: 8001, bundleID: nil, frame: area), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w2, pid: 8002, bundleID: nil, frame: area), now: .distantPast)
        let placed = coord.state.placedFrames(in: wsID)
        let planned1 = try #require(placed[w1])
        let staleLive1 = try #require(placed[w2]) // Simulate pre-swap old screen frame

        coord.resolveDimFrames = { ids in
            var out: [WindowID: CGRect] = [:]
            for id in ids { out[id] = id == w1 ? staleLive1 : planned1 }
            return out
        }

        // Put w1 into in-flight placement via supervisor.
        let el = AXUIElementCreateSystemWide()
        let completed = NSLock()
        var didComplete = false
        coord.supervisor.apply([.init(id: w1, pid: 8001, element: el, target: .shown(planned1), followup: .none)], focus: nil) {
            completed.withLock { didComplete = true }
        }
        #expect(coord.supervisor.isPlacing(w1))
        let enteredDeadline = Date().addingTimeInterval(2.0)
        while !entered.get() && Date() < enteredDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        coord.observedFocus = w1
        _ = coord.state.noteFocus(w1, now: .distantPast)
        coord.refreshStage(animated: false)

        // Container must target planned1 (left half), NOT staleLive1 (right half).
        let local = try #require(coord.stage.workspaceSurface.focusContainerFrame)
        let ax = CGRect(x: visible.minX + local.minX, y: visible.maxY - local.maxY, width: local.width, height: local.height)
        #expect(ax.contains(planned1))
        #expect(!ax.contains(staleLive1))

        gate.signal()
        let deadline = Date().addingTimeInterval(3.0)
        while !completed.withLock({ didComplete }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!coord.supervisor.isPlacing(w1))
    }

    @Test func tileFocusContainerViewCancelsInFlightAnimationsAndDeduplicatesTargets() {
        let appearance = StageAppearance()
        let view = TileFocusContainerView(appearance: appearance)
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        parent.addSubview(view)
        let color = StageColor.palette[0]

        let r1 = CGRect(x: 20, y: 20, width: 400, height: 300)
        let r2 = CGRect(x: 440, y: 20, width: 400, height: 300)
        let r3 = CGRect(x: 20, y: 340, width: 400, height: 300)
        let r4 = CGRect(x: 440, y: 340, width: 400, height: 300)

        view.update(frame: r1, color: color, animated: false)
        #expect(!view.isHidden)
        #expect(view.targetFrame == r1)
        #expect(view.frame == r1)

        // Start animated move to r2, deduplicate identical target, then cancel with non-animated move to r3.
        view.update(frame: r2, color: color, animated: true)
        #expect(view.targetFrame == r2)
        view.update(frame: r2, color: color, animated: true)
        #expect(view.targetFrame == r2)

        view.update(frame: r3, color: color, animated: false)
        #expect(view.targetFrame == r3)
        #expect(view.frame == r3)

        // Start animated move to r4, then immediately hide -> target cleared and hidden.
        view.update(frame: r4, color: color, animated: true)
        view.update(frame: nil, color: color, animated: false)
        #expect(view.isHidden)
        #expect(view.targetFrame == nil)
    }

    @Test func settingsVisibilityCallbackTriggersFocusHighlightUpdate() throws {
        let savedDemo = SettingsStore.demo
        defer { SettingsStore.demo = savedDemo }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-settings-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coord = try makeLiveCoordinator(tempDir: tempDir)
        defer { coord.shutdown() }

        let main = try #require(coord.state.mainDisplay)
        let area = try #require(coord.state.availableFrame(for: main))
        let wsID = try #require(coord.state.activeWorkspace[main])
        let w1 = WindowID(501), w2 = WindowID(502)
        _ = coord.state.assignNewWindow(.init(id: w1, pid: 9001, bundleID: nil, frame: area), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w2, pid: 9002, bundleID: nil, frame: area), now: .distantPast)
        let placed = coord.state.placedFrames(in: wsID)
        coord.resolveDimFrames = { ids in
            var out: [WindowID: CGRect] = [:]
            for id in ids { if let f = placed[id] { out[id] = f } }
            return out
        }

        // Simulate focus initially recorded on w1, then lost while menu bar panel opened.
        _ = coord.state.noteFocus(w1, now: .distantPast)
        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        coord.refreshStage(animated: false)
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)
        #expect(coord.stage.settings.onVisibilityChange != nil)

        // When settings visibility callback fires while a dialog owner or active settings state provides reference, highlight refreshes.
        coord.observedDialogPID = 9001
        coord.stage.settings.onVisibilityChange?()
        #expect(coord.stage.workspaceSurface.isFocusContainerVisible)

        coord.observedDialogPID = nil
        coord.stage.settings.onVisibilityChange?()
        #expect(!coord.stage.workspaceSurface.isFocusContainerVisible)
    }

    @Test func demoDesktopCrossWorkspaceSwitchDoesNotAnimateFocusContainer() throws {
        let savedDemo = SettingsStore.demo
        let savedContainer = StageAppearance.shared.container
        let savedOnChange = StageAppearance.shared.onChange
        let savedOnContainerChange = StageAppearance.shared.onContainerChange
        defer {
            SettingsStore.demo = savedDemo
            StageAppearance.shared.container = savedContainer
            StageAppearance.shared.onChange = savedOnChange
            StageAppearance.shared.onContainerChange = savedOnContainerChange
        }

        let stored = try JSONDecoder().decode(StoredSettings.self, from: Data("""
        { "workspaces": [ { "name": "One", "layout": "tiles" }, { "name": "Two", "layout": "tiles" } ] }
        """.utf8))
        SettingsStore.demo = stored
        let coord = Coordinator(demo: true)
        coord.setUpStage()
        coord.applyTheme()
        defer { coord.shutdown() }

        let main = try #require(coord.state.mainDisplay)
        let area = try #require(coord.state.availableFrame(for: main))
        let ids = coord.state.workspaces(on: main).sorted { $0.index < $1.index }.map(\.id)
        let ws1 = ids[0], ws2 = ids[1]

        // Ensure both workspaces use tiles layout and have at least 2 tiled windows.
        _ = coord.state.switchTo(ws2, now: .distantPast)
        _ = coord.state.setLayout(.bsp)
        for i in 0..<2 {
            let id = WindowID(UInt32(910 + i))
            _ = coord.state.assignNewWindow(.init(id: id, pid: pid_t(9500 + i), bundleID: nil, frame: area), now: .distantPast)
        }
        _ = coord.state.switchTo(ws1, now: .distantPast)
        _ = coord.state.setLayout(.bsp)
        coord.refreshStage(animated: false)
        let desktop = try #require(coord.stage.demoDesktop)
        let f1 = try #require(desktop.focusContainerFrame)

        // Switching to ws2 with animated: true must snap immediately without cross-workspace slide lag.
        _ = coord.state.switchTo(ws2, now: .distantPast)
        coord.refreshStage(animated: true)
        let f2Target = try #require(desktop.focusContainerFrame)
        let f2View = try #require(desktop.focusContainerViewFrame)
        #expect(f2Target == f2View)
        _ = f1
    }
}
