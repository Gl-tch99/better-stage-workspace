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
        #expect(result.config.previewFramesPerSecond == 8)
    }

    @Test func malformedJSONThrows() {
        #expect(throws: (any Error).self) { try ConfigLoader.resolve(data: Data("{ nope".utf8)) }
    }

    @Test func previewRateIsClampedToTheSupportedRange() throws {
        let result = try ConfigLoader.resolve(data: Data(#"{ "previewFPS": 60 }"#.utf8))
        #expect(result.config.previewFramesPerSecond == 15)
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

    @Test func theWindowAreaIsTheVisibleFrameInsideTheGap() {
        let settings = StageSettings(gap: 8)
        #expect(StageGeometry.availableFrame(visibleFrame: visible, settings: settings) == CGRect(x: 8, y: 38, width: 1584, height: 954))
        #expect(StageGeometry.shelfFrame(visibleFrame: visible, settings: settings) == CGRect(x: 8, y: 38, width: 1584, height: 150))
    }

    @Test func aPinnedShelfReservesItsBand() {
        let settings = StageSettings(gap: 8, shelfPinned: true, shelfHeight: 120)
        #expect(StageGeometry.shelfFrame(visibleFrame: visible, settings: settings) == CGRect(x: 8, y: 38, width: 1584, height: 120))
        #expect(StageGeometry.availableFrame(visibleFrame: visible, settings: settings) == CGRect(x: 8, y: 166, width: 1584, height: 826))
    }

    @Test(arguments: [false, true])
    func fillingTheVisibleFrameFillsTheAvailableArea(pinned: Bool) {
        let settings = StageSettings(gap: 8, shelfPinned: pinned)
        let available = StageGeometry.availableFrame(visibleFrame: visible, settings: settings)
        #expect(FrameMath.fit(visible, visible: visible, available: available) == available)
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

    @Test func parkedFramesAreRecognised() {
        let displays = [CGRect(x: 0, y: 0, width: 1600, height: 1000)]
        #expect(ParkingGeometry.looksParked(CGRect(x: 1599, y: 999, width: 800, height: 600), displays: displays))
        #expect(!ParkingGeometry.looksParked(CGRect(x: 100, y: 100, width: 800, height: 600), displays: displays))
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
