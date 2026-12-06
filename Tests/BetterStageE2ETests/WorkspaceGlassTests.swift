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

    @Test func glassClipsToRoundedCornersAndPassesThroughHits() throws {
        let glass = WorkspaceGlassView(appearance: StageAppearance())
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        parent.addSubview(glass)
        let color = StageColor.default(forIndex: 1)
        let fullFrame = CGRect(x: 7, y: 51, width: 626, height: 320)

        let layer = try #require(glass.layer)
        let effect = try #require(glass.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        #expect(effect.style == .regular)
        #expect(layer.masksToBounds)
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
            #expect(layer.cornerRadius == radius)
            #expect(effect.cornerRadius == radius)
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
        let tint = try #require(glass.subviews.first { $0.layer is CAGradientLayer && $0 !== effect })
        let sheen = try #require(tint.layer as? CAGradientLayer)
        let initialTint = try #require(sheen.backgroundColor)
        let initialSheen = try #require(sheen.colors)
        #expect(glass.appearance?.name == (isDark ? .darkAqua : .aqua))
        #expect(!effect.isHidden)
        #expect(effect.frame == glass.bounds)
        #expect(tint.frame == glass.bounds)
        #expect(!initialSheen.isEmpty)
        #expect(initialTint.alpha > 0)
        #expect(initialTint.alpha < 1)

        glass.update(frame: frame, color: secondColor)
        let switchedTint = try #require(sheen.backgroundColor)
        #expect(switchedTint.copy(alpha: 1) != initialTint.copy(alpha: 1))

        appearance.increaseContrast = true
        glass.updateAppearance()
        let contrastTint = try #require(sheen.backgroundColor)
        #expect(!effect.isHidden)
        #expect(sheen.colors?.isEmpty == false)
        #expect(contrastTint.copy(alpha: 1) == switchedTint.copy(alpha: 1))
        #expect(contrastTint.alpha > switchedTint.alpha)
        #expect(contrastTint.alpha < 1)

        appearance.reduceTransparency = true
        glass.updateAppearance()
        let opaqueTint = try #require(sheen.backgroundColor)
        let opaqueColor = try #require(NSColor(cgColor: opaqueTint)?.usingColorSpace(.sRGB))
        #expect(effect.isHidden)
        #expect(sheen.colors?.isEmpty ?? true)
        #expect(opaqueTint.alpha == 1)
        if isDark {
            #expect(opaqueColor.greenComponent < 0.5)
        } else {
            #expect(opaqueColor.greenComponent > 0.5)
        }

        glass.update(frame: frame, color: firstColor)
        let switchedOpaqueTint = try #require(sheen.backgroundColor)
        #expect(effect.isHidden)
        #expect(switchedOpaqueTint.alpha == 1)
        #expect(switchedOpaqueTint != opaqueTint)

        appearance.reduceTransparency = false
        glass.updateAppearance()
        let restoredContrastTint = try #require(sheen.backgroundColor)
        #expect(!effect.isHidden)
        #expect(sheen.colors?.isEmpty == false)
        #expect(restoredContrastTint.copy(alpha: 1) == initialTint.copy(alpha: 1))
        #expect(restoredContrastTint.alpha == contrastTint.alpha)

        appearance.increaseContrast = false
        glass.updateAppearance()
        #expect(!effect.isHidden)
        #expect(sheen.backgroundColor == initialTint)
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
        #expect(effect.style == .regular)
        #expect(effect.frame == glass.bounds)
        #expect(!effect.isHidden)
    }
}
