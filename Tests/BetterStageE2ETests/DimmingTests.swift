import AppKit
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite(.serialized)
struct DimmerTests {
    @Test func reassignmentPoolsAndReusesWithoutChurn() {
        _ = NSApplication.shared
        let dimmer = Dimmer()
        defer { dimmer.removeAll() }

        let frames: [(WindowID, CGRect)] = (1...6).map { i in
            (WindowID(UInt32(i)), CGRect(x: CGFloat(i * 120), y: 100, width: 300, height: 300))
        }
        for step in 0..<24 {
            let focused = frames[step % 6].0
            var targets: [WindowID: CGRect] = [:]
            for (id, f) in frames where id != focused { targets[id] = f }
            dimmer.update(targets, focus: focused)
            #expect(dimmer.activeWindowIDs == Set(targets.keys))
            #expect(dimmer.activeOverlayCount == 5)
        }
        #expect(dimmer.createdOverlayCount <= 6)
    }

    @Test func nonAnimatedUpdateClearsActiveAndFadingOverlaysImmediately() {
        _ = NSApplication.shared
        let dimmer = Dimmer()
        defer { dimmer.removeAll() }

        let f1 = CGRect(x: 100, y: 100, width: 400, height: 300)
        let f2 = CGRect(x: 520, y: 100, width: 400, height: 300)
        dimmer.update([WindowID(1): f1, WindowID(2): f2], focus: WindowID(3), animated: false)
        #expect(dimmer.activeOverlayCount == 2)
        #expect(dimmer.pooledOverlayCount == 0)

        // Start an animated fade-out of window 2, then immediately force non-animated clear.
        dimmer.update([WindowID(1): f1], focus: WindowID(3), animated: true)
        #expect(dimmer.activeWindowIDs == [WindowID(1)])

        dimmer.update([:], focus: nil, animated: false)
        #expect(dimmer.activeOverlayCount == 0)
        #expect(dimmer.pooledOverlayCount == 2)
    }

    @Test func amountChangesUpdateActiveOverlaysImmediately() {
        _ = NSApplication.shared
        let dimmer = Dimmer()
        defer { dimmer.removeAll() }

        dimmer.amount = 0.22
        dimmer.update([WindowID(10): CGRect(x: 100, y: 100, width: 300, height: 300)], focus: WindowID(11), animated: false)
        #expect(abs((dimmer.overlayWindow(for: WindowID(10))?.alphaValue ?? 0) - 0.22) < 0.001)

        dimmer.amount = 0.45
        #expect(abs((dimmer.overlayWindow(for: WindowID(10))?.alphaValue ?? 0) - 0.45) < 0.001)
    }

    @Test func overlayRecolorsAcrossAppearanceChangesAndPoolReuse() throws {
        let app = NSApplication.shared
        let previousAppearance = app.appearance
        let dimmer = Dimmer()
        let frame = CGRect(x: 100, y: 100, width: 160, height: 120)
        let target = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        defer {
            dimmer.removeAll()
            target.orderOut(nil)
            app.appearance = previousAppearance
        }
        app.appearance = nil
        let systemIsDark = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let matchingAppearance = try #require(NSAppearance(named: systemIsDark ? .darkAqua : .aqua))
        let contrastingAppearance = try #require(NSAppearance(named: systemIsDark ? .aqua : .darkAqua))
        target.orderFrontRegardless()
        let id = WindowID(try #require(UInt32(exactly: target.windowNumber)))
        let targets = [id: ScreenSpace.toAX(target.frame)]
        let focus = WindowID(0)

        app.appearance = contrastingAppearance
        dimmer.amount = 0.37
        dimmer.update(targets, focus: focus, animated: false)
        let overlay = try #require(dimmer.overlayWindow(for: id))
        let content = try #require(overlay.contentView)
        func expectFill(isDark: Bool, at location: SourceLocation = #_sourceLocation) {
            overlay.displayIfNeeded()
            content.effectiveAppearance.performAsCurrentDrawingAppearance {
                let color: NSColor = isDark ? .black : .systemGray
                #expect(overlay.isVisible && content.layer?.backgroundColor == color.cgColor, sourceLocation: location)
            }
        }

        expectFill(isDark: !systemIsDark)
        app.appearance = matchingAppearance
        expectFill(isDark: systemIsDark)
        dimmer.update([:], focus: focus, animated: false)
        #expect(dimmer.pooledOverlayCount == 1 && !overlay.isVisible)
        app.appearance = contrastingAppearance
        dimmer.update(targets, focus: focus, animated: false)
        expectFill(isDark: !systemIsDark)
        #expect(dimmer.overlayWindow(for: id) === overlay && dimmer.createdOverlayCount == 1)
        #expect(abs(overlay.alphaValue - 0.37) < 0.001)
        app.appearance = nil
        expectFill(isDark: systemIsDark)
    }

    @Test func overlayWindowPropertiesAndUnclampedFrame() throws {
        _ = NSApplication.shared
        let dimmer = Dimmer()
        defer { dimmer.removeAll() }

        // Frame extending past the top menu bar / screen edges in AX coordinates.
        let oversizedAX = CGRect(x: -40, y: -20, width: 2400, height: 1400)
        dimmer.update([WindowID(42): oversizedAX], focus: WindowID(99), animated: false)

        let window = try #require(dimmer.overlayWindow(for: WindowID(42)))
        #expect(window.canBecomeKey == false)
        #expect(window.canBecomeMain == false)
        #expect(window.ignoresMouseEvents == true)
        #expect(window.hidesOnDeactivate == false)
        #expect(window.isMovable == false)
        #expect(window.collectionBehavior.contains(.transient))
        #expect(window.collectionBehavior.contains(.ignoresCycle))
        #expect(window.collectionBehavior.contains(.fullScreenNone))
        #expect(window.collectionBehavior.contains(.moveToActiveSpace))
        #expect(dimmer.overlayFrame(for: WindowID(42)) == ScreenSpace.toCocoa(oversizedAX))
    }
}

@MainActor
@Suite(.serialized)
struct DimmingCoordinatorTests {
    private func makeCoordinator(dimEnabled: Bool?, layout: String = "tiles") throws -> (Coordinator, URL) {
        _ = NSApplication.shared
        var stored = StoredSettings()
        stored.dimInactiveWindows = dimEnabled
        stored.dimAmount = 0.25
        stored.layout[orNew: .init()].defaultMode = layout
        stored.workspaces = [
            .init(name: "Code"),
            .init(name: "Research", layout: "deck"),
        ]
        SettingsStore.demo = stored

        let recoveryURL = FileManager.default.temporaryDirectory.appendingPathComponent("dim-test-\(UUID()).json")
        let coord = Coordinator(demo: false, recovery: RecoveryStore(url: recoveryURL))
        let display = DisplayInfo(
            id: 1, name: "Built-in",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970),
            isMain: true
        )
        coord.screens = [display]
        coord.state.updateDisplays([display])
        return (coord, recoveryURL)
    }

    private func populateTwoApps(_ coord: Coordinator) -> (w1: WindowID, w2: WindowID, f1: CGRect, f2: CGRect) {
        let f1 = CGRect(x: 12, y: 42, width: 780, height: 900)
        let f2 = CGRect(x: 800, y: 42, width: 788, height: 900)
        let w1 = WindowID(101)
        let w2 = WindowID(102)
        _ = coord.state.noteFocusedDisplay(1)
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w1, pid: 5001, bundleID: "app.one", frame: f1), now: Date())
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w2, pid: 5002, bundleID: "app.two", frame: f2), now: Date())
        coord.resolveDimFrames = { ids in
            var result: [WindowID: CGRect] = [:]
            if ids.contains(w1) { result[w1] = f1 }
            if ids.contains(w2) { result[w2] = f2 }
            return result
        }
        return (w1, w2, f1, f2)
    }

    @Test func defaultConfigProducesZeroOverlays() throws {
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        let (coord, url) = try makeCoordinator(dimEnabled: nil)
        defer {
            coord.shutdown()
            try? FileManager.default.removeItem(at: url)
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let (w1, _, _, _) = populateTwoApps(coord)
        coord.trackerWindowFocused(w1)
        coord.updateDimming(animated: false)

        #expect(coord.config.dim.enabled == false)
        #expect(coord.dimmer.activeOverlayCount == 0)
    }

    @Test func enabledDimDimsOtherAppAtLiveBoundsAndHandlesDialogsAndFocusLoss() throws {
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        let (coord, url) = try makeCoordinator(dimEnabled: true)
        defer {
            coord.shutdown()
            try? FileManager.default.removeItem(at: url)
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let (w1, w2, f1, f2) = populateTwoApps(coord)
        coord.trackerWindowFocused(w1)
        coord.updateDimming(animated: false)

        #expect(coord.dimmer.activeWindowIDs == [w2])
        #expect(coord.dimmer.overlayFrame(for: w2) == ScreenSpace.toCocoa(f2))

        // Focus moves to a sheet/dialog owned by app 5001: keep app 5001 bright and app 5002 dimmed.
        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: 5001)
        coord.updateDimming(animated: false)
        #expect(coord.dimmer.activeWindowIDs == [w2])

        // Focus moves to Desktop / Spotlight / unmanaged external display window: clear all overlays.
        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        coord.updateDimming(animated: false)
        #expect(coord.dimmer.activeOverlayCount == 0)

        // Focus returns to w2: w1 is dimmed at its live frame.
        coord.trackerWindowFocused(w2)
        coord.updateDimming(animated: false)
        #expect(coord.dimmer.activeWindowIDs == [w1])
        #expect(coord.dimmer.overlayFrame(for: w1) == ScreenSpace.toCocoa(f1))
    }

    @Test func overviewAndDeckFanSuppressOverlaysWhileOpen() throws {
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        let (coord, url) = try makeCoordinator(dimEnabled: true, layout: "deck")
        defer {
            coord.shutdown()
            try? FileManager.default.removeItem(at: url)
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let f1 = CGRect(x: 12, y: 66, width: 1576, height: 876)
        let f2 = CGRect(x: 12, y: 66, width: 1576, height: 876)
        let f3 = CGRect(x: 800, y: 120, width: 420, height: 300)
        let w1 = WindowID(201)
        let w2 = WindowID(202)
        let w3 = WindowID(203)
        _ = coord.state.noteFocusedDisplay(1)
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w1, pid: 6001, bundleID: "app.one", frame: f1), now: Date())
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w2, pid: 6002, bundleID: "app.two", frame: f2), now: Date())
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w3, pid: 6003, bundleID: "app.three", frame: f3, isResizable: false), now: Date())
        coord.resolveDimFrames = { ids in
            var result: [WindowID: CGRect] = [:]
            if ids.contains(w1) { result[w1] = f1 }
            if ids.contains(w2) { result[w2] = f2 }
            if ids.contains(w3) { result[w3] = f3 }
            return result
        }

        coord.trackerWindowFocused(w2)
        coord.updateDimming(animated: false)
        #expect(coord.dimmer.activeWindowIDs == [w3])

        coord.openOverview()
        #expect(coord.dimmer.activeOverlayCount == 0)
        coord.closeOverview()
        #expect(coord.dimmer.activeWindowIDs == [w3])

        coord.openFan()
        #expect(coord.dimmer.activeOverlayCount == 0)
        coord.cancelFan()
        #expect(coord.dimmer.activeWindowIDs == [w3])
    }

    @Test func parkedOrOffscreenSpaceWindowsAreSkipped() throws {
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        let (coord, url) = try makeCoordinator(dimEnabled: true)
        defer {
            coord.shutdown()
            try? FileManager.default.removeItem(at: url)
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let (w1, w2, _, _) = populateTwoApps(coord)
        let f3 = CGRect(x: 400, y: 200, width: 500, height: 400)
        let w3 = WindowID(103)
        _ = coord.state.assignNewWindow(WindowDescriptor(id: w3, pid: 5003, bundleID: "app.three", frame: f3), now: Date())

        let parked = ParkingGeometry.parkedOrigin(
            windowSize: f3.size,
            display: coord.screens[0].frame,
            allDisplays: coord.screenFrames
        )
        // w2 is absent (on another Space), w3 reports a parked frame -> both skipped.
        coord.resolveDimFrames = { _ in
            [w3: CGRect(origin: parked, size: f3.size)]
        }

        coord.trackerWindowFocused(w1)
        coord.updateDimming(animated: false)
        #expect(coord.dimmer.activeOverlayCount == 0)
        _ = w2
    }

    @Test func applySettingsPreservesFocusTruthWithoutFabricatingFocus() throws {
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        let (coord, url) = try makeCoordinator(dimEnabled: false)
        defer {
            coord.shutdown()
            try? FileManager.default.removeItem(at: url)
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let (w1, w2, _, _) = populateTwoApps(coord)
        #expect(coord.state.focusedWindow == nil)

        // Enabling dimming while no window has focus must not fabricate a focusedWindow.
        coord.updateSettings { $0.dimInactiveWindows = true }
        #expect(coord.state.focusedWindow == nil)
        #expect(coord.observedFocus == nil)
        #expect(coord.dimmer.activeOverlayCount == 0)

        // Once w2 is focused, changing dimAmount preserves w2 as focusedWindow (not w1).
        coord.trackerWindowFocused(w2)
        #expect(coord.state.focusedWindow == w2)
        coord.updateSettings { $0.dimAmount = 0.35 }
        #expect(coord.state.focusedWindow == w2)
        coord.updateDimming(animated: false)
        #expect(coord.dimmer.activeWindowIDs == [w1])
    }
}
