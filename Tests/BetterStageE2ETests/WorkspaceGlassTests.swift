import AppKit
import QuartzCore
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
struct WorkspaceGlassTests {
    @Test(arguments: [
        (gap: 0.0, outerInset: 0.0),
        (gap: 0.5, outerInset: 0.5),
        (gap: 2.0, outerInset: 1.0),
        (gap: 12.0, outerInset: 2.0),
        (gap: 32.0, outerInset: 16.0),
    ], [false, true])
    func glassAndFilledWindowInsets(
        spacing: (gap: Double, outerInset: Double), shelfPinned: Bool
    ) {
        let visibleFrame = CGRect(x: 160, y: 80, width: 640, height: 480)
        let settings = StageSettings(gap: spacing.gap, shelfPinned: shelfPinned, shelfHeight: 90)
        let windowFrame = StageGeometry.availableFrame(visibleFrame: visibleFrame, settings: settings)
        let glassFrame = StageGeometry.workspaceGlassFrame(visibleFrame: visibleFrame, settings: settings)
        let top = shelfPinned ? StageGeometry.shelfFrame(visibleFrame: visibleFrame, settings: settings).maxY : visibleFrame.minY
        let bottom = StageGeometry.taskbarFrame(visibleFrame: visibleFrame).minY
        let workspaceBounds = CGRect(x: visibleFrame.minX, y: top, width: visibleFrame.width, height: bottom - top)
        let outerInset = CGFloat(spacing.outerInset)

        #expect(glassFrame == workspaceBounds.insetBy(dx: outerInset, dy: outerInset))
        #expect(windowFrame == glassFrame.insetBy(dx: 12, dy: 12))
    }

    @Test func tinyAvailableAreaKeepsAtLeastOnePointOnEachAxis() {
        let visibleFrame = CGRect(x: 160, y: 80, width: 26, height: 70)
        let settings = StageSettings(gap: 12)
        let glassFrame = StageGeometry.workspaceGlassFrame(visibleFrame: visibleFrame, settings: settings)
        let windowFrame = StageGeometry.availableFrame(visibleFrame: visibleFrame, settings: settings)

        #expect(glassFrame == CGRect(x: 162, y: 82, width: 22, height: 22))
        #expect(windowFrame.size == CGSize(width: 1, height: 1))
        #expect(glassFrame.contains(windowFrame))
    }

    @Test func glassLeavesNativeRimUnclippedAndPassesThroughHits() throws {
        let glass = WorkspaceGlassView(appearance: StageAppearance())
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        parent.addSubview(glass)
        let color = StageColor.default(forIndex: 1)
        let fullFrame = CGRect(x: 7, y: 51, width: 626, height: 320)

        let layer = try #require(glass.layer)
        let effect = try #require(glass.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let glassContent = try #require(effect.contentView)
        let contentLayer = try #require(glassContent.layer)
        #expect(effect.style == .clear)
        #expect(!layer.masksToBounds)
        #expect(layer.cornerRadius == 0)
        #expect(layer.borderWidth == 0)

        let frameAndRadius: [(CGRect, CGFloat)] = [
            (fullFrame, 28),
            (CGRect(x: 7, y: 51, width: 626, height: 1), 0.5),
            (CGRect(x: 7, y: 51, width: 8, height: 320), 4),
            (fullFrame, 28),
        ]
        for (frame, radius) in frameAndRadius {
            glass.update(frame: frame, color: color)
            #expect(glass.frame == frame)
            #expect(effect.frame == glass.bounds)
            #expect(layer.cornerRadius == 0)
            #expect(effect.cornerRadius == radius)
            #expect(contentLayer.cornerRadius == radius)
        }
        #expect(glass.hitTest(CGPoint(x: fullFrame.midX, y: fullFrame.midY)) == nil)
    }

    @Test(arguments: [false, true])
    func glassRespondsToWorkspaceColorAndAccessibilitySettings(isDark: Bool) throws {
        let appearance = StageAppearance()
        appearance.theme = isDark ? .dark : .light
        appearance.effectiveIsDark = isDark
        appearance.reduceTransparency = false
        appearance.increaseContrast = false
        let glass = WorkspaceGlassView(appearance: appearance)
        let frame = CGRect(x: 7, y: 51, width: 626, height: 320)
        let firstColor = StageColor.default(forIndex: 1)
        let secondColor = StageColor.default(forIndex: 2)
        glass.update(frame: frame, color: firstColor)

        let effect = try #require(glass.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let glassContent = try #require(effect.contentView)
        let contentLayer = try #require(glassContent.layer)
        let fallback = try #require(glass.subviews.first { $0 !== effect })
        let fallbackLayer = try #require(fallback.layer)

        let initialTint = try #require(effect.tintColor?.usingColorSpace(.sRGB))
        #expect(glass.appearance?.name == (isDark ? .darkAqua : .aqua))
        #expect(!effect.isHidden)
        #expect(fallback.isHidden)
        #expect(effect.style == .clear)
        #expect(effect.alphaValue == 1.0)
        #expect(effect.frame == glass.bounds)
        #expect(initialTint.alphaComponent > 0)
        #expect(initialTint.alphaComponent < 1)

        glass.update(frame: frame, color: secondColor)
        let switchedTint = try #require(effect.tintColor?.usingColorSpace(.sRGB))
        #expect(
            switchedTint.redComponent != initialTint.redComponent
                || switchedTint.greenComponent != initialTint.greenComponent
                || switchedTint.blueComponent != initialTint.blueComponent
        )

        appearance.increaseContrast = true
        glass.updateAppearance()
        let contrastTint = try #require(effect.tintColor?.usingColorSpace(.sRGB))
        #expect(!effect.isHidden)
        #expect(contentLayer.borderWidth > 0)
        #expect(contrastTint.alphaComponent > switchedTint.alphaComponent)
        #expect(contrastTint.alphaComponent < 1)

        appearance.reduceTransparency = true
        glass.updateAppearance()
        let opaqueTint = try #require(fallbackLayer.backgroundColor)
        let opaqueColor = try #require(NSColor(cgColor: opaqueTint)?.usingColorSpace(.sRGB))
        #expect(effect.isHidden)
        #expect(!fallback.isHidden)
        #expect(effect.tintColor == nil)
        #expect(opaqueTint.alpha == 1)
        if isDark {
            #expect(opaqueColor.greenComponent < 0.5)
        } else {
            #expect(opaqueColor.greenComponent > 0.5)
        }

        glass.update(frame: frame, color: firstColor)
        let switchedOpaqueTint = try #require(fallbackLayer.backgroundColor)
        #expect(effect.isHidden)
        #expect(!fallback.isHidden)
        #expect(switchedOpaqueTint.alpha == 1)
        #expect(switchedOpaqueTint != opaqueTint)

        appearance.reduceTransparency = false
        glass.updateAppearance()
        let restoredContrastTint = try #require(effect.tintColor?.usingColorSpace(.sRGB))
        #expect(!effect.isHidden)
        #expect(fallback.isHidden)
        #expect(abs(restoredContrastTint.redComponent - initialTint.redComponent) < 0.001)
        #expect(abs(restoredContrastTint.greenComponent - initialTint.greenComponent) < 0.001)
        #expect(abs(restoredContrastTint.blueComponent - initialTint.blueComponent) < 0.001)
        #expect(abs(restoredContrastTint.alphaComponent - contrastTint.alphaComponent) < 0.001)

        appearance.increaseContrast = false
        glass.updateAppearance()
        let restoredTint = try #require(effect.tintColor?.usingColorSpace(.sRGB))
        #expect(!effect.isHidden)
        #expect(abs(restoredTint.alphaComponent - initialTint.alphaComponent) < 0.001)
    }

    @Test func liveBackdropMapsOffsetDisplayCoordinatesAndIgnoresMouseEvents() throws {
        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let appearance = StageAppearance()
        appearance.reduceTransparency = false
        let controller = WorkspaceSurfaceController(appearance: appearance)
        controller.windowsOnScreen = { [] }
        defer { controller.close() }
        let visibleFrame = CGRect(x: 160, y: 80, width: 640, height: 480)
        let settings = StageSettings(gap: 12, shelfPinned: true, shelfHeight: 90)
        let workspace = Workspace(id: WorkspaceID(1), index: 1, name: "Code")
        let content = WorkspaceSurfaceModel.Content(workspace: workspace, windows: [:], focus: nil, appName: { _ in "" })
        controller.show(content, visibleFrame: visibleFrame, settings: settings, demo: false)

        let backdrop = try #require(app.windows.first {
            $0 is NSPanel && $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
                && $0.windowNumber != controller.taskbarWindowNumber
        })
        let view = try #require(backdrop.contentView)
        let glass = try #require(view.subviews.compactMap { $0 as? WorkspaceGlassView }.first)
        let effect = try #require(glass.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        #expect(backdrop.ignoresMouseEvents)
        #expect(ScreenSpace.toAX(backdrop.frame) == visibleFrame)
        #expect(glass.frame == CGRect(x: 2, y: 46, width: 636, height: 330))
        #expect(glass.hitTest(CGPoint(x: glass.frame.midX, y: glass.frame.midY)) == nil)
        #expect(effect.style == .clear)
        #expect(effect.alphaValue == 1.0)
        #expect(effect.frame == glass.bounds)
        #expect(!effect.isHidden)
    }

    @Test(arguments: [false, true])
    func containerModesCoverTransparentGlassRegularAndOpaque(isDark: Bool) throws {
        let appearance = StageAppearance()
        appearance.theme = isDark ? .dark : .light
        appearance.effectiveIsDark = isDark
        appearance.reduceTransparency = false
        appearance.increaseContrast = false
        let glass = WorkspaceGlassView(appearance: appearance)
        let frame = CGRect(x: 7, y: 51, width: 626, height: 320)
        glass.update(frame: frame, color: StageColor.default(forIndex: 1))

        let effect = try #require(glass.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let glassContent = try #require(effect.contentView)
        let contentLayer = try #require(glassContent.layer)
        let fallback = try #require(glass.subviews.first { $0 !== effect })
        let fallbackLayer = try #require(fallback.layer)

        // 1. Regular mode keeps native NSGlassEffectView(.regular) at alphaValue 1.0 with modulated veil
        appearance.applyContainer(ContainerSettings(style: .regular, opacity: 0.30, blur: 0.65))
        glass.updateAppearance()
        #expect(!glass.isHidden)
        #expect(!effect.isHidden)
        #expect(fallback.isHidden)
        #expect(effect.style == .regular)
        #expect(effect.alphaValue == 1.0)
        let regularTint = try #require(effect.tintColor?.usingColorSpace(.sRGB))
        #expect(regularTint.alphaComponent > 0.1 && regularTint.alphaComponent < 0.4)

        // 2. Depth (blur) modulates neutral veil without fading NSGlassEffectView.alphaValue, and Regular > Glass veil
        var prevGlassVeil: CGFloat = 0
        var prevRegularVeil: CGFloat = 0
        for blur in [0.2, 0.65, 1.0] {
            appearance.applyContainer(ContainerSettings(style: .glass, opacity: 0.16, blur: blur))
            glass.updateAppearance()
            #expect(effect.style == .clear)
            #expect(effect.alphaValue == 1.0)
            let gVeil = try #require(contentLayer.backgroundColor).alpha
            #expect(gVeil > prevGlassVeil)
            prevGlassVeil = gVeil

            appearance.applyContainer(ContainerSettings(style: .regular, opacity: 0.16, blur: blur))
            glass.updateAppearance()
            #expect(effect.style == .regular)
            #expect(effect.alphaValue == 1.0)
            let rVeil = try #require(contentLayer.backgroundColor).alpha
            #expect(rVeil > prevRegularVeil)
            #expect(rVeil > gVeil)
            prevRegularVeil = rVeil
        }

        // 3. Blur = 0% with nonzero opacity hides glass effect and uses translucent fallback
        appearance.applyContainer(ContainerSettings(style: .glass, opacity: 0.40, blur: 0.0))
        glass.updateAppearance()
        #expect(!glass.isHidden)
        #expect(effect.isHidden)
        #expect(!fallback.isHidden)
        #expect(abs((try #require(fallbackLayer.backgroundColor)).alpha - 0.40) < 0.01)

        // 4. Pure untinted glass (opacity = 0%, blur = 100%)
        appearance.applyContainer(ContainerSettings(style: .glass, opacity: 0.0, blur: 1.0))
        glass.updateAppearance()
        #expect(!glass.isHidden)
        #expect(!effect.isHidden)
        #expect(fallback.isHidden)
        #expect(effect.tintColor == nil)
        #expect(contentLayer.backgroundColor != nil)

        // 5. Fully opaque (opacity = 100%) disables glass effect and outputs solid fallback
        appearance.applyContainer(ContainerSettings(style: .glass, opacity: 1.0, blur: 1.0))
        glass.updateAppearance()
        #expect(!glass.isHidden)
        #expect(effect.isHidden)
        #expect(!fallback.isHidden)
        let solidBg = try #require(fallbackLayer.backgroundColor)
        #expect(solidBg.alpha == 1.0)

        // 6. Fully transparent (opacity = 0%, blur = 0%) hides container and stays transparent even with reduceTransparency
        appearance.reduceTransparency = true
        appearance.applyContainer(ContainerSettings(style: .glass, opacity: 0.0, blur: 0.0))
        glass.updateAppearance()
        #expect(glass.isHidden)
        #expect(effect.isHidden)
        #expect(fallback.isHidden)
        #expect(effect.tintColor == nil)
        #expect(fallbackLayer.backgroundColor == nil)

        // 7. Reduce transparency forces opaque fallback when not explicitly transparent
        appearance.applyContainer(ContainerSettings(style: .regular, opacity: 0.20, blur: 0.50))
        glass.updateAppearance()
        #expect(!glass.isHidden)
        #expect(effect.isHidden)
        #expect(!fallback.isHidden)
        #expect((try #require(fallbackLayer.backgroundColor)).alpha == 1.0)
        #expect(glass.hitTest(CGPoint(x: frame.midX, y: frame.midY)) == nil)
    }

    @Test func backdropPanelOrdersOutWhenFullyTransparentAndRestoresWhenVisible() throws {
        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let appearance = StageAppearance()
        appearance.reduceTransparency = false
        let controller = WorkspaceSurfaceController(appearance: appearance)
        controller.windowsOnScreen = { [] }
        defer { controller.close() }
        let visibleFrame = CGRect(x: 160, y: 80, width: 640, height: 480)
        let workspace = Workspace(id: WorkspaceID(1), index: 1, name: "Code")
        let content = WorkspaceSurfaceModel.Content(workspace: workspace, windows: [:], focus: nil, appName: { _ in "" })

        controller.show(content, visibleFrame: visibleFrame, settings: StageSettings(gap: 12), demo: false)
        let backdrop = try #require(app.windows.first {
            $0 is NSPanel && $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
                && $0.windowNumber != controller.taskbarWindowNumber
        })
        #expect(backdrop.isVisible)

        appearance.applyContainer(ContainerSettings(style: .glass, opacity: 0.0, blur: 0.0))
        controller.updateAppearance()
        #expect(!backdrop.isVisible)

        appearance.applyContainer(ContainerSettings(style: .regular, opacity: 0.25, blur: 0.8))
        controller.updateAppearance()
        #expect(backdrop.isVisible)
    }

    @Test func livePreviewUpdatesAppearanceWithoutRebuildingWorkspaceState() throws {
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

        let coordinator = Coordinator(demo: true)
        defer { coordinator.shutdown() }
        let main = try #require(coordinator.state.mainDisplay)
        let ids = coordinator.state.workspaces(on: main).sorted { $0.index < $1.index }.map(\.id)
        #expect(ids.count >= 3)
        let ws1 = ids[0], ws2 = ids[1], ws3 = ids[2]
        #expect(coordinator.state.activeWorkspace[main] == ws1)

        _ = coordinator.state.switchTo(ws3, now: Date())
        _ = coordinator.state.switchTo(ws2, now: Date())
        #expect(coordinator.state.activeWorkspace[main] == ws2)
        #expect(coordinator.state.previousWorkspace[main] == ws3)

        let preview = ContainerSettings(style: .regular, opacity: 0.42, blur: 0.77)
        coordinator.previewContainer(preview)
        #expect(coordinator.stage.appearance.container == preview)
        #expect(coordinator.config.container == ContainerSettings())
        #expect(coordinator.state.activeWorkspace[main] == ws2)
        #expect(coordinator.state.previousWorkspace[main] == ws3)

        let committed = ContainerSettings(style: .regular, opacity: 0.0, blur: 0.0)
        coordinator.commitContainer(committed)
        #expect(coordinator.stage.appearance.container == committed)
        #expect(coordinator.config.container == committed)
        #expect(coordinator.stage.settings.model.containerStyle == .regular)
        #expect(coordinator.stage.settings.model.containerOpacity == 0.0)
        #expect(coordinator.stage.settings.model.containerBlur == 0.0)
        #expect(coordinator.state.activeWorkspace[main] == ws2)
        #expect(coordinator.state.previousWorkspace[main] == ws3)

        _ = coordinator.state.perform(.backAndForth, now: Date())
        #expect(coordinator.state.activeWorkspace[main] == ws3)

        // Negative control: full applySettings() rebuild drops switch history so backAndForth cannot return to ws3.
        let rebuildCoordinator = Coordinator(demo: true)
        defer { rebuildCoordinator.shutdown() }
        let rebuildMain = try #require(rebuildCoordinator.state.mainDisplay)
        let rebuildIDs = rebuildCoordinator.state.workspaces(on: rebuildMain).sorted { $0.index < $1.index }.map(\.id)
        _ = rebuildCoordinator.state.switchTo(rebuildIDs[2], now: Date())
        _ = rebuildCoordinator.state.switchTo(rebuildIDs[1], now: Date())
        rebuildCoordinator.applySettings()
        _ = rebuildCoordinator.state.perform(.backAndForth, now: Date())
        #expect(rebuildCoordinator.state.activeWorkspace[rebuildMain] != rebuildIDs[2])
        #expect(rebuildCoordinator.state.activeWorkspace[rebuildMain] == rebuildIDs[0])
    }

    @Test func closedBackdropStaysHiddenOnAppearanceUpdate() throws {
        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let appearance = StageAppearance()
        appearance.reduceTransparency = false
        let controller = WorkspaceSurfaceController(appearance: appearance)
        controller.windowsOnScreen = { [] }
        defer { controller.close() }

        let visibleFrame = CGRect(x: 160, y: 80, width: 640, height: 480)
        let workspace = Workspace(id: WorkspaceID(1), index: 1, name: "Code")
        let content = WorkspaceSurfaceModel.Content(workspace: workspace, windows: [:], focus: nil, appName: { _ in "" })

        controller.show(content, visibleFrame: visibleFrame, settings: StageSettings(gap: 12), demo: false)
        let backdrop = try #require(app.windows.first {
            $0 is NSPanel && $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
                && $0.windowNumber != controller.taskbarWindowNumber
        })
        #expect(backdrop.isVisible)

        controller.close()
        #expect(!backdrop.isVisible)

        controller.updateAppearance()
        #expect(!backdrop.isVisible)
    }

    @Test func containerPreviewPreservesTaskbarScrollPosition() throws {
        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let appearance = StageAppearance()
        appearance.reduceTransparency = false
        let controller = WorkspaceSurfaceController(appearance: appearance)
        controller.windowsOnScreen = { [] }
        appearance.onChange = { controller.updateAppearance() }
        appearance.onContainerChange = { controller.updateContainerAppearance() }
        defer { controller.close() }

        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let visibleFrame = CGRect(x: 0, y: 0, width: 800, height: 600)
        var state = WorkspaceState(config: cfg, displays: [DisplayInfo(id: 1, name: "Screen", frame: visibleFrame, visibleFrame: visibleFrame, isMain: true)])
        let wsID = state.workspaces[0].id
        for i in 1...30 {
            _ = state.assignNewWindow(.init(id: WindowID(UInt32(i)), pid: pid_t(100 + i), bundleID: nil, frame: visibleFrame), now: .distantPast)
        }
        _ = state.focusWindow(WindowID(1))
        let ws = try #require(state.workspace(wsID))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: WindowID(1), appName: { "App-\($0)" })

        controller.show(content, visibleFrame: visibleFrame, settings: StageSettings(gap: 12), demo: false)
        controller.taskbarView.layoutSubtreeIfNeeded()
        controller.taskbarView.scrollTaskStrip(to: 1200)
        #expect(controller.taskbarView.taskStripScrollX == 1200)

        let backdrop = try #require(app.windows.first {
            $0 is NSPanel && $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
                && $0.windowNumber != controller.taskbarWindowNumber
        })
        let glass = try #require(backdrop.contentView?.subviews.compactMap { $0 as? WorkspaceGlassView }.first)
        let effect = try #require(glass.subviews.compactMap { $0 as? NSGlassEffectView }.first)

        let beforeAlpha = try #require(effect.tintColor?.usingColorSpace(.sRGB)).alphaComponent
        appearance.applyContainer(ContainerSettings(style: .glass, opacity: 0.45, blur: 0.8))
        #expect(controller.taskbarView.taskStripScrollX == 1200)
        let afterAlpha = try #require(effect.tintColor?.usingColorSpace(.sRGB)).alphaComponent
        #expect(afterAlpha > beforeAlpha)
    }

    @Test func commitContainerClearsFixedContainerWarningWhileKeepingOtherWarnings() throws {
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

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterstage-glass-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var stored = StoredSettings()
        stored.theme = "bogus"
        stored.container = .init(style: "typo", opacity: 0.2, blur: 0.8)
        SettingsStore.demo = stored

        let coordinator = Coordinator(demo: false, recovery: RecoveryStore(url: tempDir.appendingPathComponent("coordinator-recovery.json")))
        defer { coordinator.shutdown() }
        coordinator.refreshSettings()
        coordinator.warnings.append("Runtime warning")
        coordinator.stage.settings.model.warnings = coordinator.warnings
        #expect(coordinator.warnings.count == 3)
        #expect(coordinator.stage.settings.model.warnings == coordinator.warnings)

        coordinator.commitContainer(ContainerSettings(style: .regular, opacity: 0.2, blur: 0.8))
        let reloadedWarnings = SettingsStore.load().warnings
        #expect(reloadedWarnings.count == 1)
        #expect(coordinator.warnings == reloadedWarnings + ["Runtime warning"])
        #expect(coordinator.stage.settings.model.warnings == coordinator.warnings)
        #expect(coordinator.stage.menuBar.panel.warningCount == 2)

        var onlyContainerBad = StoredSettings()
        onlyContainerBad.container = .init(style: "typo", opacity: 0.2, blur: 0.8)
        SettingsStore.demo = onlyContainerBad
        let cleanCoordinator = Coordinator(demo: false, recovery: RecoveryStore(url: tempDir.appendingPathComponent("clean-coordinator-recovery.json")))
        defer { cleanCoordinator.shutdown() }
        cleanCoordinator.refreshSettings()
        #expect(cleanCoordinator.warnings.count == 1)

        cleanCoordinator.commitContainer(ContainerSettings(style: .regular, opacity: 0.2, blur: 0.8))
        #expect(cleanCoordinator.warnings.isEmpty)
        #expect(cleanCoordinator.stage.settings.model.warnings.isEmpty)
        #expect(cleanCoordinator.stage.menuBar.panel.warningCount == 0)
    }
}
