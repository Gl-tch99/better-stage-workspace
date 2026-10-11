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

    @Test func defaultHotkeysCoverSwitchingAndMoving() throws {
        let result = try ConfigLoader.resolve(data: Data("{}".utf8))
        let commands = Set(result.config.hotkeys.map(\.command))
        let first = result.config.workspaces[0].id
        #expect(commands.contains(.switchTo(first)))
        #expect(commands.contains(.moveWindow(first)))
        #expect(commands.contains(.backAndForth))
        #expect(result.config.strip.position == .left)
        #expect(result.config.strip.gap == 12)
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

    @Test func rightStripReservesItsBand() {
        let settings = StripSettings(position: .right, thickness: 200, gap: 8)
        let strip = StripGeometry.stripFrame(visibleFrame: visible, settings: settings)
        let available = StripGeometry.availableFrame(visibleFrame: visible, settings: settings)
        #expect(strip == CGRect(x: 1392, y: 38, width: 200, height: 954))
        #expect(available == CGRect(x: 8, y: 38, width: 1376, height: 954))
    }

    @Test func topStripReservesItsBand() {
        let settings = StripSettings(position: .top, thickness: 120, gap: 8)
        let strip = StripGeometry.stripFrame(visibleFrame: visible, settings: settings)
        let available = StripGeometry.availableFrame(visibleFrame: visible, settings: settings)
        #expect(strip == CGRect(x: 8, y: 38, width: 1584, height: 120))
        #expect(available == CGRect(x: 8, y: 166, width: 1584, height: 826))
    }

    @Test func leftStripReservesItsBand() {
        let settings = StripSettings(position: .left, thickness: 200, gap: 8)
        #expect(StripGeometry.stripFrame(visibleFrame: visible, settings: settings) == CGRect(x: 8, y: 38, width: 200, height: 954))
        #expect(StripGeometry.availableFrame(visibleFrame: visible, settings: settings) == CGRect(x: 216, y: 38, width: 1376, height: 954))
    }

    @Test(arguments: [StripPosition.left, .right, .top])
    func fillingTheVisibleFrameFillsTheAvailableArea(position: StripPosition) {
        let settings = StripSettings(position: position, thickness: 200, gap: 8)
        let available = StripGeometry.availableFrame(visibleFrame: visible, settings: settings)
        #expect(FrameMath.fit(visible, visible: visible, available: available, position: position) == available)
        // macOS tiling with "tiled windows have margins" turned on.
        #expect(FrameMath.fit(visible.insetBy(dx: 8, dy: 8), visible: visible, available: available, position: position) == available)
    }

    @Test func tiledHalvesAndQuartersMapOntoTheAvailableArea() {
        let available = CGRect(x: 216, y: 38, width: 1376, height: 954)
        func fit(_ r: CGRect) -> CGRect { FrameMath.fit(r, visible: visible, available: available, position: .left) }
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
