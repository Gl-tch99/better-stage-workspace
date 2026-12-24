import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

@Suite("Configuration")
struct ConfigTests {
    @Test func rulesAndCommandsResolveByNameOrIndex() throws {
        let result = try ConfigLoader.resolve(data: Data("""
        {
          "workspaces": [ { "name": "代码" }, {}, { "name": "资料" } ],
          "appRules": [ { "bundleId": "com.google.Chrome", "workspace": "3" } ],
          "hotkeys": { "alt+1": "workspace 代码", "alt+shift+2": "move-window 2" }
        }
        """.utf8))
        #expect(result.warnings.isEmpty)
        let ids = result.config.workspaces.map(\.id)
        #expect(result.config.appRules["com.google.Chrome"] == AppRoute(workspace: ids[2], follow: false))
        let bindings = Dictionary(uniqueKeysWithValues: result.config.hotkeys.map { ($0.combo, $0.command) })
        #expect(bindings[KeyCombo(key: "1", modifiers: [.option])] == .switchTo(ids[0]))
        #expect(bindings[KeyCombo(key: "2", modifiers: [.option, .shift])] == .moveWindow(ids[1]))
    }

    @Test func invalidEntriesAreSkippedWithWarnings() throws {
        let result = try ConfigLoader.resolve(data: Data("""
        {
          "workspaces": [ { "name": "代码" }, { "name": "代码" }, { "name": "1" } ],
          "appRules": [ { "bundleId": "com.example", "workspace": "不存在" } ],
          "hotkeys": { "alt+1": "workspace 9", "hyper+x": "workspace 1", "alt+2": "explode" }
        }
        """.utf8))
        #expect(result.config.workspaces.map(\.label) == ["代码", "2", "3"])
        #expect(result.config.appRules.isEmpty)
        #expect(result.warnings.count == 6)
        #expect(!result.config.hotkeys.contains { $0.combo == KeyCombo(key: "2", modifiers: [.option]) })
    }

    /// Holding ⌥ for the overview is the only key on by default; everything else is a click.
    @Test func nothingIsBoundByDefaultButTheOverviewHold() throws {
        let result = try ConfigLoader.resolve(data: Data("{}".utf8))
        #expect(result.config.hotkeys.isEmpty)
        #expect(result.config.stage.overviewKey == .option)
        #expect(!result.config.stage.fanDeckOnHold)
        #expect(result.config.stage.gap == 12)
        #expect(result.config.layout == LayoutSettings(defaultMode: .bsp, innerGap: 8))
    }

    @Test func malformedJSONThrows() {
        #expect(throws: (any Error).self) { try ConfigLoader.resolve(data: Data("{ nope".utf8)) }
    }
}

@Suite("Hotkey parsing")
struct HotkeyTests {
    @Test(arguments: [
        ("alt+1", KeyCombo(key: "1", modifiers: [.option])),
        ("Cmd+Shift+Left", KeyCombo(key: "left", modifiers: [.command, .shift])),
        ("ctrl+opt+]", KeyCombo(key: "]", modifiers: [.control, .option])),
        ("⌥⇧tab", KeyCombo(key: "tab", modifiers: [.option, .shift])),
    ])
    func parsesCombos(text: String, expected: KeyCombo) {
        #expect(KeyCombo(parsing: text) == expected)
    }

    @Test func rejectsUnknownKeysAndMissingModifiers() {
        #expect(KeyCombo(parsing: "alt+nothing") == nil)
        #expect(KeyCombo(parsing: "x") == nil)
        #expect(KeyCombo(parsing: "alt+") == nil)
    }

    @Test func everyParsedKeyHasAVirtualKeyCode() {
        for key in KeyCombo.supportedKeys { #expect(KeyCombo.virtualKeyCode(for: key) != nil) }
    }
}

@Suite("Geometry")
struct GeometryTests {
    let visible = CGRect(x: 0, y: 30, width: 1600, height: 970)

    @Test(arguments: [
        (0.0, CGRect(x: 0, y: 30, width: 1600, height: 926)),
        (1.0, CGRect(x: 1, y: 31, width: 1598, height: 924)),
        (8.0, CGRect(x: 2, y: 32, width: 1596, height: 922)),
        (24.0, CGRect(x: 8, y: 38, width: 1584, height: 910)),
    ])
    func theWindowAreaIsInsetTwelvePointsFromTheGlass(gap: Double, glassArea: CGRect) {
        let settings = StageSettings(gap: gap)
        #expect(StageGeometry.availableFrame(visibleFrame: visible, settings: settings)
                == glassArea.insetBy(dx: 12, dy: 12))
        #expect(StageGeometry.workspaceGlassFrame(visibleFrame: visible, settings: settings) == glassArea)
        #expect(StageGeometry.shelfFrame(visibleFrame: visible, settings: settings)
                == CGRect(x: gap, y: 34, width: 1600 - 2 * gap, height: 40))
        #expect(StageGeometry.taskbarFrame(visibleFrame: visible) == CGRect(x: 0, y: 956, width: 1600, height: 44))
    }

    @Test func zeroOuterMarginAndInsetLetWindowsReachTheEdges() {
        let settings = StageSettings(gap: 0, padding: 0)
        #expect(StageGeometry.availableFrame(visibleFrame: visible, settings: settings)
                == StageGeometry.workspaceGlassFrame(visibleFrame: visible, settings: settings))
    }

    @Test(arguments: [
        (0.0, CGSize(width: 12, height: 100), CGRect(x: 105.5, y: -8, width: 1, height: 32)),
        (0.0, CGSize(width: 100, height: 54), CGRect(x: 112, y: -15.5, width: 76, height: 1)),
        (8.0, CGSize(width: 12, height: 54), CGRect(x: 105.5, y: -15.5, width: 1, height: 1)),
    ])
    func theInsetLeavesAtLeastOnePointOnEachAxis(gap: Double, size: CGSize, expected: CGRect) {
        let visible = CGRect(origin: CGPoint(x: 100, y: -20), size: size)
        #expect(StageGeometry.availableFrame(visibleFrame: visible, settings: StageSettings(gap: gap)) == expected)
    }

    @Test func theTaskbarEndsAtTheBottomOfTheOffsetVisibleFrameInAXCoordinates() {
        let visible = CGRect(x: 1700, y: -450, width: 1200, height: 840)
        let taskbar = StageGeometry.taskbarFrame(visibleFrame: visible)
        #expect(taskbar == CGRect(x: 1700, y: 346, width: 1200, height: 44))
        let available = StageGeometry.availableFrame(visibleFrame: visible, settings: StageSettings())
        #expect(available == CGRect(x: 1714, y: -436, width: 1172, height: 768))
    }

    @Test(arguments: [
        (0.0, CGRect(x: 0, y: 74, width: 1600, height: 882)),
        (8.0, CGRect(x: 2, y: 76, width: 1596, height: 878)),
    ])
    func aPinnedShelfReservesItsBand(gap: Double, glassArea: CGRect) {
        let settings = StageSettings(gap: gap, shelfPinned: true)
        let expectedShelf = CGRect(x: gap, y: 34, width: 1600 - 2 * gap, height: StageGeometry.compactShelfHeight + 2)
        #expect(StageGeometry.shelfFrame(visibleFrame: visible, settings: settings) == expectedShelf)
        #expect(StageGeometry.workspaceGlassFrame(visibleFrame: visible, settings: settings) == glassArea)
        #expect(StageGeometry.availableFrame(visibleFrame: visible, settings: settings)
                == glassArea.insetBy(dx: 12, dy: 12))
    }

    @Test(arguments: [false, true])
    func fillingTheVisibleFrameFillsTheAvailableArea(pinned: Bool) {
        let settings = StageSettings(shelfPinned: pinned)
        let available = StageGeometry.availableFrame(visibleFrame: visible, settings: settings)
        let filled = FrameMath.fit(visible, visible: visible, available: available)
        #expect(filled == available)
        let top = pinned ? StageGeometry.shelfFrame(visibleFrame: visible, settings: settings).maxY : visible.minY
        let bottom = StageGeometry.taskbarFrame(visibleFrame: visible).minY
        #expect(filled.minX - visible.minX == 14)
        #expect(visible.maxX - filled.maxX == 14)
        #expect(filled.minY - top == 14)
        #expect(bottom - filled.maxY == 14)
        let glass = StageGeometry.workspaceGlassFrame(visibleFrame: visible, settings: settings)
        #expect(filled == glass.insetBy(dx: 12, dy: 12))
        // macOS tiling with "tiled windows have margins" turned on.
        #expect(FrameMath.fit(visible.insetBy(dx: 8, dy: 8), visible: visible, available: available) == available)
    }

    @Test func dropZonesSwapInTheMiddleAndTakeTheNearestEdgeElsewhere() {
        let cell = CGRect(x: 100, y: 100, width: 400, height: 200)
        #expect(DropZone.at(CGPoint(x: 300, y: 200), in: cell) == .swap)
        #expect(DropZone.at(CGPoint(x: 120, y: 200), in: cell) == .side(.left))
        #expect(DropZone.at(CGPoint(x: 490, y: 150), in: cell) == .side(.right))
        #expect(DropZone.at(CGPoint(x: 300, y: 105), in: cell) == .side(.up))
        #expect(DropZone.at(CGPoint(x: 300, y: 295), in: cell) == .side(.down))
    }

    @Test func tiledHalvesAndQuartersMapOntoTheAvailableArea() {
        let available = CGRect(x: 216, y: 38, width: 1376, height: 954)
        func fit(_ r: CGRect) -> CGRect { FrameMath.fit(r, visible: visible, available: available) }
        #expect(fit(CGRect(x: 0, y: 30, width: 800, height: 970)) == CGRect(x: 216, y: 38, width: 688, height: 954))
        #expect(fit(CGRect(x: 800, y: 30, width: 800, height: 970)) == CGRect(x: 904, y: 38, width: 688, height: 954))
        #expect(fit(CGRect(x: 0, y: 515, width: 800, height: 485)) == CGRect(x: 216, y: 515, width: 688, height: 477))
    }

    @Test func clampKeepsFramesInsideTheArea() {
        let area = CGRect(x: 0, y: 30, width: 1000, height: 800)
        #expect(FrameMath.clamp(CGRect(x: 900, y: 0, width: 300, height: 2000), to: area)
                == CGRect(x: 700, y: 30, width: 300, height: 800))
    }

    @Test func remapKeepsRelativePosition() {
        let from = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let to = CGRect(x: 2000, y: 0, width: 2000, height: 1000)
        #expect(FrameMath.remap(CGRect(x: 500, y: 100, width: 400, height: 300), from: from, to: to)
                == CGRect(x: 3000, y: 100, width: 400, height: 300))
    }

    @Test func parkingAvoidsAdjacentDisplays() {
        let laptop = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let right = CGRect(x: 1600, y: 0, width: 2000, height: 1200)
        let size = CGSize(width: 800, height: 600)
        let laptopPark = ParkingGeometry.parkedOrigin(windowSize: size, display: laptop, allDisplays: [laptop, right])
        #expect(laptopPark == CGPoint(x: -799, y: 999))
        let rightPark = ParkingGeometry.parkedOrigin(windowSize: size, display: right, allDisplays: [laptop, right])
        #expect(rightPark == CGPoint(x: 3599, y: 1199))
    }

    @Test func safeParkingHandlesTallFlankingDisplaysAndSurroundedDisplay() {
        let main = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let left = CGRect(x: -1000, y: -400, width: 1000, height: 1800)
        let right = CGRect(x: 1600, y: -400, width: 1000, height: 1800)
        let size = CGSize(width: 800, height: 600)
        let three = [main, left, right]

        let origin = ParkingGeometry.safeParkedOrigin(windowSize: size, display: main, allDisplays: three)
        #expect(origin != nil)
        if let origin {
            let parked = CGRect(origin: origin, size: size)
            #expect(ParkingGeometry.looksParked(parked, displays: three))
            #expect(left.intersection(parked).isNull || left.intersection(parked).isEmpty)
            #expect(right.intersection(parked).isNull || right.intersection(parked).isEmpty)
            #expect(ParkingGeometry.parkedOrigin(windowSize: size, display: main, allDisplays: three) == origin)
        }

        // Surrounded on all four sides -> no safe parked origin exists.
        let top = CGRect(x: 0, y: -800, width: 1600, height: 800)
        let bottom = CGRect(x: 0, y: 1000, width: 1600, height: 800)
        #expect(ParkingGeometry.safeParkedOrigin(windowSize: size, display: main, allDisplays: [main, left, right, top, bottom]) == nil)
    }

    @Test func parkedFramesAreRecognised() {
        let displays = [CGRect(x: 0, y: 0, width: 1600, height: 1000)]
        #expect(ParkingGeometry.looksParked(CGRect(x: 1599, y: 999, width: 800, height: 600), displays: displays))
        #expect(!ParkingGeometry.looksParked(CGRect(x: 100, y: 100, width: 800, height: 600), displays: displays))
    }

    @Test func stageHideablePIDsOnlyHideCompletelyOffStageApps() throws {
        let cfg = try Fixtures.config(#"{"workspaces":[{"name":"One"},{"name":"Two","layout":"deck"}]}"#)
        var state = WorkspaceState(config: cfg, displays: [Fixtures.laptop])
        let ws1 = state.workspaces[0].id
        let ws2 = state.workspaces[1].id
        let frame = Fixtures.laptop.visibleFrame

        // ws1 (tiles): pid 102 (visible), pid 105 (fullscreen), pid 106 (user-hidden)
        _ = state.assignNewWindow(.init(id: WindowID(2), pid: 102, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(8), pid: 105, bundleID: nil, frame: frame), now: Fixtures.t0)
        state.setFullscreen(WindowID(8), true)
        _ = state.assignNewWindow(.init(id: WindowID(9), pid: 106, bundleID: nil, frame: frame), now: Fixtures.t0)
        state.setAppHidden(pid: 106, true)

        // ws2 (deck): pid 101, pid 102 (spans ws1 & ws2), pid 103 (two windows), pid 104, pid 105 (also fullscreen on ws1)
        _ = state.switchTo(ws2, now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(1), pid: 101, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(3), pid: 102, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(4), pid: 103, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(5), pid: 103, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(6), pid: 104, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.assignNewWindow(.init(id: WindowID(7), pid: 105, bundleID: nil, frame: frame), now: Fixtures.t0)
        _ = state.bringToFront(WindowID(4))

        // While ws2 (deck) is active: pid 103 is front (with behind-front sibling 5 -> not hideable);
        // pid 105 has fullscreen window 8 -> not hideable; pid 101, 102, 104 are off-stage -> hideable.
        let planOnWS2 = state.placementPlan()
        #expect(ParkingGeometry.stageHideablePIDs(plan: planOnWS2, windows: state.windows) == [101, 102, 104])
        #expect(ParkingGeometry.stageHideablePIDs(plan: planOnWS2, windows: state.windows, excluding: WindowID(1)) == [102, 104])
        #expect(ParkingGeometry.stageHideablePIDs(plan: planOnWS2, windows: state.windows, unmanagedOnScreenPIDs: [101]) == [102, 104])
        #expect(ParkingGeometry.stageHideablePIDs(plan: planOnWS2, windows: state.windows, blockedPIDs: [104]) == [101, 102])

        // Switch to ws1 (tiles): pid 102 is now visible on ws1 (even though it also has window 3 on ws2) -> disqualified.
        _ = state.switchTo(ws1, now: Fixtures.t0)
        let planOnWS1 = state.placementPlan()
        #expect(ParkingGeometry.stageHideablePIDs(plan: planOnWS1, windows: state.windows) == [101, 103, 104])
    }
}

@Suite("Shelf cover")
struct ShelfCoverTests {
    private let glass = CGRect(x: 500, y: 40, width: 600, height: 120)

    private func window(_ id: UInt32, _ frame: CGRect, layer: Int = 0, alpha: Double = 1) -> ScreenWindow {
        ScreenWindow(id: id, layer: layer, frame: frame, alpha: alpha)
    }

    @Test func windowsBelowTheShelfLeaveItInFront() {
        let windows = [window(1, CGRect(x: 0, y: 172, width: 1600, height: 800))]
        #expect(StageGeometry.shelfCover(glass: glass, windows: windows) == nil)
    }

    @Test func theShelfStepsBehindTheBackmostWindowOverIt() {
        // Front to back: a dialog over the shelf, a managed window below it, an unmanaged window over it.
        let windows = [
            window(1, CGRect(x: 600, y: 100, width: 400, height: 300)),
            window(2, CGRect(x: 0, y: 172, width: 1600, height: 800)),
            window(3, CGRect(x: 0, y: 80, width: 1600, height: 900)),
        ]
        #expect(StageGeometry.shelfCover(glass: glass, windows: windows) == 3)
    }

    @Test func invisibleOtherLevelAndIgnoredWindowsDoNotCount() {
        let over = CGRect(x: 600, y: 100, width: 400, height: 300)
        let windows = [
            window(1, over, layer: 101),
            window(2, over, alpha: 0),
            window(3, over),
            // Touching the glass by a rounding error.
            window(4, CGRect(x: 0, y: 159, width: 1600, height: 800)),
        ]
        #expect(StageGeometry.shelfCover(glass: glass, windows: windows, ignoring: [3]) == nil)
    }
}
