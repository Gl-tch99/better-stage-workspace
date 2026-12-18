import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

@Suite("Focused tile container")
struct FocusedTileContainerTests {
    @Test(arguments: [0.0, 4.0, 8.0, 12.0, 16.0])
    func clampedOutsetRespectsNeighborGapsAndOuterBounds(innerGap: Double) {
        let visible = CGRect(x: 0, y: 30, width: 1440, height: 870)
        let settings = StageSettings(gap: 12)
        let outer = StageGeometry.workspaceGlassFrame(visibleFrame: visible, settings: settings)
        let area = StageGeometry.availableFrame(visibleFrame: visible, settings: settings)

        var tree = BSPTree()
        let w1 = WindowID(1), w2 = WindowID(2), w3 = WindowID(3)
        let g = CGFloat(innerGap)
        tree.insert(w1, splitting: nil, in: area, gap: g)
        tree.insert(w2, splitting: w1, in: area, gap: g)
        tree.insert(w3, splitting: w2, in: area, gap: g)
        let frames = tree.frames(in: area, gap: g)

        let f1 = frames[w1]!
        let f2 = frames[w2]!
        let f3 = frames[w3]!

        let container1 = StageGeometry.focusedTileContainerFrame(
            windowFrame: f1,
            otherTiledFrames: [f2, f3],
            outerBounds: outer
        )
        #expect(container1.contains(f1))
        #expect(outer.insetBy(dx: StageGeometry.focusedTileOuterClearance, dy: StageGeometry.focusedTileOuterClearance).contains(container1))
        // Exterior sides get full preferredPadding (6pt), while right interior edge clamps to neighbor gap.
        #expect(abs((f1.minX - container1.minX) - StageGeometry.focusedTilePadding) < 0.01)
        #expect(abs((f1.minY - container1.minY) - StageGeometry.focusedTilePadding) < 0.01)
        #expect(abs((container1.maxY - f1.maxY) - StageGeometry.focusedTilePadding) < 0.01)
        let expectedInterior = min(StageGeometry.focusedTilePadding, max(0, g - StageGeometry.focusedTileMinNeighborGap))
        #expect(abs((container1.maxX - f1.maxX) - expectedInterior) < 0.01)
        #expect(container1.intersection(f2).isNull || container1.intersection(f2).width <= 0.01)
        #expect(container1.intersection(f3).isNull || container1.intersection(f3).width <= 0.01)

        // Top-right tile (w2): top & right are exterior (6pt), left & bottom clamp to innerGap.
        let container2 = StageGeometry.focusedTileContainerFrame(
            windowFrame: f2,
            otherTiledFrames: [f1, f3],
            outerBounds: outer
        )
        #expect(container2.contains(f2))
        #expect(abs((f2.minY - container2.minY) - StageGeometry.focusedTilePadding) < 0.01)
        #expect(abs((container2.maxX - f2.maxX) - StageGeometry.focusedTilePadding) < 0.01)
        #expect(abs((f2.minX - container2.minX) - expectedInterior) < 0.01)
        #expect(abs((container2.maxY - f2.maxY) - expectedInterior) < 0.01)
    }

    @Test func gridSnappedShorterWindowFramesContainerSymmetricallyAroundActualFrame() {
        let outer = CGRect(x: 2, y: 27, width: 1436, height: 827)
        let left = CGRect(x: 14, y: 39, width: 702, height: 803)
        // Simulate a terminal window snapped 20pt shorter at bottom than its BSP cell (401 -> 380).
        let snappedTopRight = CGRect(x: 724, y: 39, width: 702, height: 380)
        let bottomRight = CGRect(x: 724, y: 448, width: 702, height: 394)

        let container = StageGeometry.focusedTileContainerFrame(
            windowFrame: snappedTopRight,
            otherTiledFrames: [left, bottomRight],
            outerBounds: outer
        )
        // All four edges expand symmetrically by 6pt since bottom gap to bottomRight is 29pt (> 7pt).
        #expect(container == snappedTopRight.insetBy(dx: -6, dy: -6))
    }

    @Test func tinyOuterBoundsNeverShrinkContainerInsideWindow() {
        let win = CGRect(x: 100, y: 100, width: 300, height: 200)
        let outer = CGRect(x: 100, y: 100, width: 300, height: 200)
        let container = StageGeometry.focusedTileContainerFrame(windowFrame: win, otherTiledFrames: [], outerBounds: outer)
        #expect(container == win)
    }

    @Test func focusedTiledWindowRequiresMultiTileActiveBSPTile() throws {
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 30, width: 1280, height: 770)
        let display = DisplayInfo(id: 1, name: "Main", frame: frame, visibleFrame: frame, isMain: true)
        var state = WorkspaceState(config: cfg, displays: [display])
        let wsID = state.workspaces[0].id

        let w1 = WindowID(1), w2 = WindowID(2), w3 = WindowID(3), wFloat = WindowID(4)
        _ = state.assignNewWindow(.init(id: w1, pid: 10, bundleID: nil, frame: frame), now: .distantPast)
        _ = state.focusWindow(w1)
        // Single tiled window: hidden.
        #expect(state.focusedTiledWindow(in: wsID, focus: w1) == nil)
        #expect(state.visibleTiledWindows(in: wsID) == [w1])

        // Add second tiled window: shown for focused tile.
        _ = state.assignNewWindow(.init(id: w2, pid: 20, bundleID: nil, frame: frame), now: .distantPast)
        _ = state.focusWindow(w2)
        #expect(state.focusedTiledWindow(in: wsID, focus: w2) == w2)
        #expect(state.focusedTiledWindow(in: wsID, focus: nil) == nil)

        // Floating window focused: hidden, even though 2 tiled windows exist.
        _ = state.assignNewWindow(.init(id: wFloat, pid: 30, bundleID: nil, frame: CGRect(x: 100, y: 100, width: 300, height: 300), isResizable: false), now: .distantPast)
        _ = state.focusWindow(wFloat)
        #expect(state.focusedTiledWindow(in: wsID, focus: wFloat) == nil)

        // Minimizing one of two tiled windows drops visible count to 1 -> hidden.
        _ = state.focusWindow(w1)
        #expect(state.focusedTiledWindow(in: wsID, focus: w1) == w1)
        _ = state.setMinimized(w2, true)
        #expect(state.focusedTiledWindow(in: wsID, focus: w1) == nil)

        // Add third tiled window -> 2 visible tiled windows again -> shown.
        _ = state.assignNewWindow(.init(id: w3, pid: 40, bundleID: nil, frame: frame), now: .distantPast)
        _ = state.focusWindow(w3)
        #expect(state.focusedTiledWindow(in: wsID, focus: w3) == w3)

        // Switching to deck or free layout -> hidden.
        _ = state.setLayout(.stack)
        #expect(state.focusedTiledWindow(in: wsID, focus: w3) == nil)
        _ = state.setLayout(.float)
        #expect(state.focusedTiledWindow(in: wsID, focus: w3) == nil)
    }
}
