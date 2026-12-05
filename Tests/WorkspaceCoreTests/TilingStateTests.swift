import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private func window(_ id: UInt32, pid: Int32? = nil, bundle: String? = "com.example.editor", title: String? = nil,
                    resizable: Bool = true, frame: CGRect = CGRect(x: 400, y: 100, width: 600, height: 400)) -> WindowDescriptor {
    WindowDescriptor(id: WindowID(id), pid: pid ?? Int32(100 + id), bundleID: bundle, frame: frame, title: title, isResizable: resizable)
}

private func w(_ n: UInt32) -> WindowID { WindowID(n) }

/// Displays for the tiling and drag tests, whose inputs and expected cells use absolute
/// coordinates. The laptop's visible frame leaves the area below after the 14 pt total
/// edge inset and the 44 pt taskbar reservation.
private let tilingDisplays = [
    DisplayInfo(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1620, height: 1020),
                visibleFrame: CGRect(x: 222, y: 28, width: 1380, height: 974), isMain: true),
    DisplayInfo(id: 2, name: "Studio Display", frame: Fixtures.external.frame.offsetBy(dx: 20, dy: 0),
                visibleFrame: Fixtures.external.visibleFrame.offsetBy(dx: 20, dy: 0), isMain: false),
]
private let area = CGRect(x: 236, y: 42, width: 1352, height: 902)
/// Halves with the default 8 pt inner gap.
private let leftHalf = CGRect(x: 236, y: 42, width: 672, height: 902)
private let rightHalf = CGRect(x: 916, y: 42, width: 672, height: 902)

/// "代码" active on the laptop with windows 1 (left) and 2 (right, focused).
private func tiledPair(extra: String = "") throws -> WorkspaceState {
    var state = try Fixtures.threeWorkspaces(displays: tilingDisplays, extra: extra)
    _ = state.noteFocusedDisplay(1)
    _ = state.assignNewWindow(window(1), now: Fixtures.t0)
    _ = state.noteFocus(w(1), now: Fixtures.t0)
    _ = state.assignNewWindow(window(2), now: Fixtures.t0)
    _ = state.noteFocus(w(2), now: Fixtures.t0)
    return state
}

@Suite("Tiling")
struct TilingTests {
    @Test func newWindowsTileTheWindowArea() throws {
        let state = try tiledPair()
        #expect(state.workspace(state.id("代码"))?.layout == .bsp)
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
        // The logical floating frame is kept for a later switch to free layout.
        #expect(state.windows[w(1)]?.frame == CGRect(x: 400, y: 100, width: 600, height: 400))
    }

    @Test func sameAppWindowsAutoTileIntoSeparateCellsInBSP() throws {
        var state = try tiledPair()
        _ = state.perform(.resize(.grow), now: Fixtures.t0)
        let firstCell = try #require(state.placedFrame(of: w(1)))
        // Opening a second window of pid 101 splits the focused cell instead of replacing w(1).
        let added = state.assignNewWindow(window(3, pid: 101), now: Fixtures.t0)
        #expect(added.layoutChanged)
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        #expect(state.isVisible(w(1)))
        #expect(state.isVisible(w(2)))
        #expect(state.isVisible(w(3)))
        #expect(state.isTiled(w(1)) && state.isTiled(w(2)) && state.isTiled(w(3)))
        let f1 = try #require(state.placedFrame(of: w(1)))
        let f2 = try #require(state.placedFrame(of: w(2)))
        let f3 = try #require(state.placedFrame(of: w(3)))
        #expect(f1 == firstCell)
        #expect(!f1.intersects(f2) && !f1.intersects(f3) && !f2.intersects(f3))

        // Focusing w(1) or w(3) keeps both tiled and visible without unnecessary reflow.
        let selection = state.focusWindow(w(1))
        #expect(selection.focusWindow == w(1))
        #expect(!selection.layoutChanged)
        #expect(state.focusedWindow == w(1))
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))
        #expect(state.placedFrame(of: w(1)) == f1)
        #expect(state.placedFrame(of: w(2)) == f2)
        #expect(state.placedFrame(of: w(3)) == f3)
        #expect(Set(state.windows.keys) == [w(1), w(2), w(3)])
    }

    @Test func closingATiledWindowGivesItsSpaceBack() throws {
        var state = try tiledPair()
        _ = state.removeWindow(w(2), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(1)) == area)
        #expect(state.focusedWindow == w(1))
    }

    @Test func closingOneSameAppWindowGivesItsCellBackToRemainingTiledWindows() throws {
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3, pid: 101), now: Fixtures.t0)
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))

        _ = state.removeWindow(w(3), now: Fixtures.t0)
        #expect(state.windows[w(3)] == nil)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)))
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func multipleWindowsOfTheSameAppAutoTileOnOpenAdoptSwitchFloatHideAndMove() throws {
        // 1. Opening 3 windows of the same app (pid 500) in BSP tiles all 3 cleanly.
        var state = try Fixtures.threeWorkspaces(displays: tilingDisplays)
        _ = state.noteFocusedDisplay(1)
        let ws1 = state.id("代码")
        let ws2 = state.workspaces[1].id
        for id in [UInt32(1), 2, 3] {
            let transition = state.assignNewWindow(window(id, pid: 500), now: Fixtures.t0)
            #expect(transition.layoutChanged)
            _ = state.noteFocus(w(id), now: Fixtures.t0)
        }
        let frames = [w(1), w(2), w(3)].compactMap { state.placedFrame(of: $0) }
        #expect(frames.count == 3)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))
        #expect(!frames[0].intersects(frames[1]) && !frames[1].intersects(frames[2]) && !frames[0].intersects(frames[2]))

        // 2. Float one window of the pair/trio: only that window floats; siblings stay tiled; toggling back re-tiles.
        _ = state.focusWindow(w(2))
        _ = state.perform(.toggleFloat, now: Fixtures.t0)
        #expect(state.windows[w(2)]?.isFloating == true)
        #expect(state.isTiled(w(1)) && !state.isTiled(w(2)) && state.isTiled(w(3)))
        _ = state.perform(.toggleFloat, now: Fixtures.t0)
        #expect(state.windows[w(2)]?.isFloating == false)
        #expect(state.isTiled(w(1)) && state.isTiled(w(2)) && state.isTiled(w(3)))

        // 3. Switch BSP -> Stack (1 card for pid 500) -> BSP (all 3 tiled again).
        _ = state.perform(.setLayout(.stack), now: Fixtures.t0)
        #expect(state.deck(of: ws1).count == 1)
        _ = state.perform(.setLayout(.bsp), now: Fixtures.t0)
        #expect(state.workspace(ws1)?.tree.windows.count == 3)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))

        // 4. App hide / unhide removes and re-tiles all 3 windows of pid 500.
        state.setAppHidden(pid: 500, true)
        #expect(state.workspace(ws1)?.tree.windows.isEmpty == true)
        state.setAppHidden(pid: 500, false)
        #expect(state.workspace(ws1)?.tree.windows.count == 3)

        // 5. Move one window to ws2 and open another same-app window there: both auto-tile in ws2.
        _ = state.moveWindow(w(3), to: ws2, now: Fixtures.t0)
        _ = state.switchTo(ws2, now: Fixtures.t0)
        _ = state.assignNewWindow(window(4, pid: 500), now: Fixtures.t0)
        #expect(state.isVisible(w(3)) && state.isVisible(w(4)))
        #expect(state.placedFrame(of: w(3)) != state.placedFrame(of: w(4)))

        // 6. Startup adoption of multiple existing windows of the same PID in BSP auto-tiles all of them.
        var adopted = try Fixtures.threeWorkspaces(displays: tilingDisplays)
        adopted.adoptExistingWindow(window(10, pid: 777), workspaceHint: adopted.id("代码"))
        adopted.adoptExistingWindow(window(11, pid: 777), workspaceHint: adopted.id("代码"))
        #expect(adopted.isTiled(w(10)) && adopted.isTiled(w(11)))
        #expect(adopted.isVisible(w(10)) && adopted.isVisible(w(11)))
        #expect(adopted.placedFrame(of: w(10)) == leftHalf)
        #expect(adopted.placedFrame(of: w(11)) == rightHalf)
    }

    @Test func floatRulesAndFixedSizeWindowsFloatAboveTheTree() throws {
        var state = try tiledPair(extra: #""floatRules": [ { "bundleId": "com.apple.systempreferences" }, { "bundleId": "com.example.chat", "title": "huddle" } ],"#)
        let settings = CGRect(x: 600, y: 200, width: 500, height: 400)
        _ = state.assignNewWindow(window(3, bundle: "com.apple.systempreferences", frame: settings), now: Fixtures.t0)
        _ = state.assignNewWindow(window(4, bundle: "com.example.chat", title: "Team Huddle"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(5, pid: 104, bundle: "com.example.chat", title: "General"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(6, bundle: "com.example.calculator", resizable: false), now: Fixtures.t0)
        #expect(state.windows[w(3)]?.isFloating == true)
        #expect(state.placedFrame(of: w(3)) == settings)
        #expect(state.windows[w(4)]?.isFloating == true)
        #expect(state.windows[w(5)]?.isFloating == false)
        #expect(state.isVisible(w(4)) && state.isVisible(w(5)))
        #expect(state.windows[w(6)]?.isFloating == true)
        #expect(state.workspace(state.id("代码"))?.tree.windows.sorted() == [w(1), w(2), w(5)])
    }

    @Test(arguments: ["com.apple.systempreferences", "com.apple.finder", "com.apple.calculator", "com.apple.ActivityMonitor"])
    func defaultSystemAppsFloatUntilTheirRulesAreRemoved(bundleID: String) throws {
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3, bundle: bundleID), now: Fixtures.t0)
        #expect(state.windows[w(3)]?.isFloating == true)
        #expect(state.workspace(state.id("代码"))?.tree.windows.sorted() == [w(1), w(2)])

        var withoutRules = try tiledPair(extra: #""floatRules": [],"#)
        _ = withoutRules.assignNewWindow(window(3, bundle: bundleID), now: Fixtures.t0)
        #expect(withoutRules.windows[w(3)]?.isFloating == false)
        #expect(withoutRules.workspace(withoutRules.id("代码"))?.tree.windows.sorted() == [w(1), w(2), w(3)])
    }

    @Test func workspacesCanStartInFreeLayout() throws {
        let config = try Fixtures.config(#"{ "workspaces": [ { "name": "代码" }, { "name": "设计", "layout": "free" } ]}"#)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop])
        _ = state.switchTo(state.id("设计"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        #expect(state.workspace(state.id("设计"))?.layout == .float)
        #expect(state.placedFrame(of: w(1)) == CGRect(x: 400, y: 100, width: 600, height: 400))
    }

    @Test func minimizedWindowsLeaveTheTreeAndComeBack() throws {
        var state = try tiledPair()
        state.setMinimized(w(2), true)
        #expect(state.placedFrame(of: w(1)) == area)
        state.setMinimized(w(2), false)
        #expect(state.placedFrame(of: w(2)) != nil)
        #expect(state.workspace(state.id("代码"))?.tree.windows.count == 2)
    }

    /// The platform layer lays out each workspace once and looks windows up in the result.
    @Test func workspaceFramesMatchEachWindowsPlacedFrame() throws {
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3, bundle: "com.example.calculator", resizable: false), now: Fixtures.t0)
        _ = state.assignNewWindow(window(4, bundle: "com.google.Chrome"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(5), now: Fixtures.t0)
        state.setMinimized(w(5), true)
        for ws in state.workspaces {
            let frames = state.placedFrames(in: ws.id)
            #expect(Set(frames.keys) == Set(ws.windowOrder))
            for id in ws.windowOrder { #expect(frames[id] == state.placedFrame(of: id)) }
        }
    }
}

@Suite("Layout switching")
struct LayoutSwitchingTests {
    @Test func toggleLayoutCyclesThroughAllLayouts() throws {
        var state = try tiledPair()
        var layouts: [LayoutMode?] = []
        for _ in 0..<4 {
            _ = state.perform(.toggleLayout, now: Fixtures.t0)
            layouts.append(state.workspace(state.id("代码"))?.layout)
        }
        #expect(layouts == [.stack, .float, .bsp, .stack])
        // Back in BSP, the tree is the one it left.
        _ = state.perform(.setLayout(.bsp), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func switchingToFreeLayoutKeepsWindowsWhereTheyAre() throws {
        var state = try tiledPair()
        let transition = state.perform(.setLayout(.float), now: Fixtures.t0)
        #expect(transition.layoutChanged)
        #expect(state.workspace(state.id("代码"))?.layout == .float)
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func switchingBackRestoresTheTree() throws {
        var state = try tiledPair()
        _ = state.perform(.resize(.grow), now: Fixtures.t0)
        let tiled = state.placedFrame(of: w(2))
        _ = state.perform(.setLayout(.float), now: Fixtures.t0)
        _ = state.updateFrame(w(2), to: CGRect(x: 500, y: 300, width: 400, height: 300))
        _ = state.perform(.setLayout(.bsp), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(2)) == tiled)
        // The free position is remembered for the next switch.
        _ = state.perform(.setLayout(.float), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(2)) == CGRect(x: 500, y: 300, width: 400, height: 300))
    }

    @Test func windowsFoundAtStartupStayInTheirCellsWhenLeavingBSP() throws {
        var state = try Fixtures.threeWorkspaces(displays: tilingDisplays)
        // Their frames at startup are leftovers of some earlier layout, not free positions the user chose.
        for id in [UInt32(1), 2, 3] {
            state.adoptExistingWindow(window(id, frame: area), workspaceHint: nil)
        }
        let tiled = state.placedFrames(in: state.id("代码"))
        _ = state.noteFocusedDisplay(1)
        _ = state.perform(.setLayout(.float), now: Fixtures.t0)
        #expect(state.workspace(state.id("代码"))?.layout == .float)
        #expect(state.placedFrames(in: state.id("代码")) == tiled)
    }

    @Test func freeWindowsAreTiledLeftToRightWhenNoTreeExists() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, frame: CGRect(x: 900, y: 100, width: 500, height: 400)), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, frame: CGRect(x: 300, y: 100, width: 500, height: 400)), now: Fixtures.t0)
        _ = state.perform(.setLayout(.bsp), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(2)) == CGRect(x: 238, y: 44, width: 670, height: 898))
        #expect(state.placedFrame(of: w(1)) == CGRect(x: 916, y: 44, width: 670, height: 898))
    }

    @Test func aSingleWindowCanFloatAndReturn() throws {
        var state = try tiledPair()
        _ = state.perform(.toggleFloat, now: Fixtures.t0)
        #expect(state.windows[w(2)]?.isFloating == true)
        #expect(state.placedFrame(of: w(1)) == area)
        let floating = try #require(state.placedFrame(of: w(2)))
        #expect(area.contains(floating))
        #expect(abs(floating.midX - rightHalf.midX) < 1 && abs(floating.midY - rightHalf.midY) < 1)
        _ = state.perform(.toggleFloat, now: Fixtures.t0)
        #expect(state.windows[w(2)]?.isFloating == false)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func floatingWindowsOfATilingWorkspaceAreListed() throws {
        var state = try tiledPair()
        let ws = state.id("代码")
        #expect(state.floatingWindows(in: ws).isEmpty)
        _ = state.perform(.toggleFloat, now: Fixtures.t0)
        #expect(state.floatingWindows(in: ws) == [w(2)])
        // Minimized, it is not covering anything.
        state.setMinimized(w(2), true)
        #expect(state.floatingWindows(in: ws).isEmpty)
        state.setMinimized(w(2), false)
        // In free layout every window is free; none stands out.
        _ = state.perform(.setLayout(.float), now: Fixtures.t0)
        #expect(state.floatingWindows(in: ws).isEmpty)
    }

    @Test func toggleFloatDoesNothingInFreeLayout() throws {
        var state = try tiledPair()
        _ = state.perform(.setLayout(.float), now: Fixtures.t0)
        #expect(state.perform(.toggleFloat, now: Fixtures.t0) == .none)
        #expect(state.windows[w(2)]?.isFloating == false)
    }
}

@Suite("Tiling commands")
struct TilingCommandTests {
    @Test func focusMovesToTheNeighbour() throws {
        var state = try tiledPair()
        let transition = state.perform(.focus(.left), now: Fixtures.t0)
        #expect(transition.focusWindow == w(1))
        #expect(state.focusedWindow == w(1))
        #expect(state.perform(.focus(.left), now: Fixtures.t0) == .none)
    }

    @Test func focusAlsoWorksInFreeLayout() throws {
        var state = try tiledPair()
        _ = state.perform(.setLayout(.float), now: Fixtures.t0)
        #expect(state.perform(.focus(.left), now: Fixtures.t0).focusWindow == w(1))
    }

    @Test func swapExchangesTheFocusedWindowWithItsNeighbour() throws {
        var state = try tiledPair()
        let transition = state.perform(.swap(.left), now: Fixtures.t0)
        #expect(transition.layoutChanged)
        #expect(state.placedFrame(of: w(2)) == leftHalf)
        #expect(state.placedFrame(of: w(1)) == rightHalf)
        #expect(state.focusedWindow == w(2))
    }

    @Test func resizeRotateAndBalance() throws {
        var state = try tiledPair()
        _ = state.perform(.resize(.grow), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(2))!.width > rightHalf.width)
        _ = state.perform(.resize(.shrink), now: Fixtures.t0)
        _ = state.perform(.resize(.shrink), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(2))!.width < rightHalf.width)
        _ = state.perform(.balance, now: Fixtures.t0)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
        _ = state.perform(.rotate, now: Fixtures.t0)
        #expect(state.placedFrame(of: w(1)) == CGRect(x: 236, y: 42, width: 1352, height: 447))
        #expect(state.placedFrame(of: w(2)) == CGRect(x: 236, y: 497, width: 1352, height: 447))
    }

    @Test func tilingCommandsIgnoreFloatingWindows() throws {
        var state = try tiledPair()
        _ = state.perform(.toggleFloat, now: Fixtures.t0)
        #expect(state.perform(.swap(.left), now: Fixtures.t0) == .none)
        #expect(state.perform(.resize(.grow), now: Fixtures.t0) == .none)
        #expect(state.perform(.rotate, now: Fixtures.t0) == .none)
    }
}

@Suite("Moving windows between tiled workspaces")
struct TiledMoveTests {
    @Test func movedWindowsLeaveTheSourceTreeAndSplitTheTarget() throws {
        var state = try tiledPair()
        let second = state.workspaces[1].id
        _ = state.switchTo(second, now: Fixtures.t0)
        _ = state.assignNewWindow(window(3), now: Fixtures.t0)
        _ = state.switchTo(state.id("代码"), now: Fixtures.t0)
        _ = state.noteFocus(w(2), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.perform(.moveWindow(second), now: Fixtures.t0.addingTimeInterval(1))
        #expect(state.activeLabel(on: 1) == "代码")
        #expect(state.placedFrame(of: w(1)) == area)
        #expect(state.workspace(second)?.tree.windows == [w(3), w(2)])
    }

    @Test func moveAndFollowSwitchesToTheTargetAndFocusesTheWindow() throws {
        var state = try tiledPair()
        let second = state.workspaces[1].id
        let transition = state.perform(.moveWindowAndFollow(second), now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "2")
        #expect(state.focusedWindow == w(2))
        #expect(transition.focusWindow == w(2))
        #expect(state.placedFrame(of: w(2)) == area)
    }

    @Test func appRulesWithFollowSwitchToTheRoutedWorkspace() throws {
        let config = try Fixtures.config("""
        { "workspaces": [ { "name": "代码" }, { "name": "资料" } ],
          "appRules": [ { "bundleId": "com.apple.dt.Xcode", "workspace": "资料", "follow": true },
                        { "bundleId": "com.apple.Safari", "workspace": "资料" } ] }
        """)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop])
        _ = state.assignNewWindow(window(1, bundle: "com.apple.Safari"), now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "代码")
        let transition = state.assignNewWindow(window(2, bundle: "com.apple.dt.Xcode"), now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "资料")
        #expect(transition.focusWindow == w(2))
    }
}

@Suite("Mouse on tiled windows")
struct TiledMouseTests {
    @Test func droppingOnTheMiddleOfAnotherWindowSwapsThem() throws {
        var state = try tiledPair()
        let drop = state.dropTiledWindow(w(2), at: CGPoint(x: 572, y: 515))
        #expect(drop == .swapped(with: w(1)))
        #expect(state.placedFrame(of: w(2)) == leftHalf)
    }

    @Test func droppingNearAnEdgeSplitsThatSideOfTheOtherWindow() throws {
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3), now: Fixtures.t0)
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        // 1 on the left; 2 above 3 on the right. Drop 3 on the top edge of 1, below the docking band.
        let target = try #require(state.dropTarget(for: w(3), at: CGPoint(x: 572, y: 180)))
        #expect(target.window == w(1))
        #expect(target.zone == .side(.up))
        #expect(state.dropTiledWindow(w(3), at: CGPoint(x: 572, y: 180)) == .inserted(beside: w(1), side: .up))
        #expect(state.placedFrame(of: w(3)) == CGRect(x: 236, y: 42, width: 672, height: 447))
        #expect(state.placedFrame(of: w(1)) == CGRect(x: 236, y: 497, width: 672, height: 447))
        // 2 takes the whole right side again.
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func dropTargetsAreOnlyOtherTiledWindowsInView() throws {
        let state = try tiledPair()
        #expect(state.dropTarget(for: w(2), at: CGPoint(x: 1200, y: 500)) == nil)
        #expect(state.dropTarget(for: w(2), at: CGPoint(x: 912, y: 500)) == nil)
        #expect(state.dropTarget(for: w(2), at: CGPoint(x: 380, y: 500))?.zone == .side(.left))
    }

    @Test func splitLinesCanBeDraggedAndListed() throws {
        var state = try tiledPair()
        let ws = state.id("代码")
        let split = try #require(state.splits(in: ws).first)
        #expect(split.axis == .horizontal)
        #expect(split.divider == CGRect(x: 908, y: 42, width: 8, height: area.height))
        let ratio = split.ratio(at: CGPoint(x: 576, y: 500), gap: 8)
        #expect(abs(ratio - 0.25) < 0.001)
        let moved = state.setSplitRatio(in: ws, at: split.path, to: ratio)
        #expect(moved)
        #expect(state.placedFrame(of: w(1)) == CGRect(x: 236, y: 42, width: 336, height: area.height))
        // Dragged past the end, the split stops at the smallest share.
        #expect(split.ratio(at: CGPoint(x: 0, y: 0), gap: 8) == BSPTree.ratioRange.lowerBound)
        let noSplitThere = state.setSplitRatio(in: ws, at: [true], to: 0.5)
        #expect(!noSplitThere)
    }

    @Test func droppingAlongAnEdgeOfTheWindowAreaGivesTheWindowThatWholeSide() throws {
        // 1 and 2 side by side; 1 dragged down within its own half, into the band along the bottom.
        var state = try tiledPair()
        let bottomRow = CGRect(x: 236, y: 497, width: 1352, height: 447)
        let point = CGPoint(x: 572, y: 925)
        let target = try #require(state.dropTarget(for: w(1), at: point))
        #expect(target.window == nil)
        #expect(target.zone == .dock(.down))
        #expect(target.frame == bottomRow)
        #expect(state.dropTiledWindow(w(1), at: point) == .docked(.down))
        #expect(state.placedFrame(of: w(1)) == bottomRow)
        #expect(state.placedFrame(of: w(2)) == CGRect(x: 236, y: 42, width: 1352, height: 447))
        // From there, the left edge makes it a column beside the other one again.
        #expect(state.dropTiledWindow(w(1), at: CGPoint(x: 260, y: 500)) == .docked(.left))
        #expect(state.placedFrame(of: w(1)) == leftHalf)
    }

    @Test func aLoneTiledWindowHasNowhereToDock() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        #expect(state.dropTarget(for: w(1), at: CGPoint(x: 260, y: 500)) == nil)
    }

    @Test func droppingOnTheGutterSnapsBack() throws {
        var state = try tiledPair()
        let drop = state.dropTiledWindow(w(2), at: CGPoint(x: 912, y: 500))
        #expect(drop == .snappedBack)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func resizingAnEdgeReflowsTheNeighbour() throws {
        var state = try tiledPair()
        let changed = state.resizeTiledWindow(w(1), to: CGRect(x: 236, y: 42, width: 800, height: area.height))
        #expect(changed)
        #expect(abs(state.placedFrame(of: w(1))!.maxX - 1036) < 0.001)
        #expect(abs(state.placedFrame(of: w(2))!.minX - 1044) < 0.001)
    }

    @Test func aLiveEdgeDragIsFollowedStepByStep() throws {
        var state = try tiledPair()
        // Successive frames while the right edge of window 1 is dragged right, then back left.
        for maxX in stride(from: CGFloat(950), through: 1300, by: 50) + [1200, 1100] {
            let frame = try #require(state.placedFrame(of: w(1)))
            _ = state.resizeTiledWindow(w(1), to: CGRect(x: frame.minX, y: frame.minY, width: maxX - frame.minX, height: frame.height))
            #expect(abs(state.placedFrame(of: w(1))!.maxX - maxX) < 0.001)
            #expect(abs(state.placedFrame(of: w(2))!.minX - (maxX + 8)) < 0.001)
            #expect(abs(state.placedFrame(of: w(2))!.maxX - area.maxX) < 0.001)
        }
    }

    @Test func edgesTheUserDidNotDragKeepTheirSplitLines() throws {
        // Window 3 splits window 2: 2 above 3 on the right.
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3), now: Fixtures.t0)
        #expect(state.placedFrame(of: w(3)) == CGRect(x: 916, y: 497, width: 672, height: 447))
        // Window 2 is a terminal whose height snapped 14 pt short of its cell; only its left edge is dragged.
        let changed = state.resizeTiledWindow(w(2), to: CGRect(x: 816, y: 42, width: 772, height: 433), edges: [.left])
        #expect(changed)
        #expect(abs(state.placedFrame(of: w(1))!.maxX - 808) < 0.001)
        #expect(abs(state.placedFrame(of: w(3))!.minX - 816) < 0.001)
        #expect(state.placedFrame(of: w(3))?.minY == 497)
    }

    @Test func aLiveEdgeDragIsMeasuredFromWhereItBegan() throws {
        // 1 on the left; 2 and 3 side by side on the right.
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3), now: Fixtures.t0)
        #expect(state.dropTiledWindow(w(3), at: CGPoint(x: 1440, y: 250)) == .inserted(beside: w(2), side: .right))
        let three = try #require(state.placedFrame(of: w(3)))
        let baseline = try #require(state.workspace(state.id("代码"))?.tree)
        func drag(to maxX: CGFloat) {
            _ = state.resizeTiledWindow(w(1), to: CGRect(x: 236, y: 42, width: maxX - 236, height: area.height), edges: [.right],
                                        from: baseline)
        }
        drag(to: 1100)
        #expect(abs(state.placedFrame(of: w(1))!.maxX - 1100) < 0.001)
        #expect(state.placedFrame(of: w(3)).map { PlacementCheck.matches($0, three) } == true)
        // Past the line between 2 and 3, which gives way, and back: it returns to where it was.
        drag(to: 1400)
        #expect(state.placedFrame(of: w(3))!.minX > three.minX + 100)
        drag(to: 1100)
        #expect(state.placedFrame(of: w(3)).map { PlacementCheck.matches($0, three) } == true)
    }

    @Test func aDraggedEdgeStopsAtTheNeighboursMinimum() throws {
        var state = try tiledPair()
        state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        _ = state.resizeTiledWindow(w(1), to: CGRect(x: 236, y: 42, width: 764, height: area.height), edges: [.right])
        #expect(abs(state.placedFrame(of: w(1))!.maxX - 680) < 0.001)
        #expect(abs(state.placedFrame(of: w(2))!.width - 900) < 0.001)
    }

    @Test func whereTheMinimumsCannotFitTheDraggedLineGoesWhereTheUserPutsIt() throws {
        var state = try tiledPair()
        state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        state.windowRefusedCell(w(1), actualSize: CGSize(width: 600, height: 500))
        // 600 + 900 do not fit in 1344 pt: the windows overlap wherever the line is.
        _ = state.resizeTiledWindow(w(1), to: CGRect(x: 236, y: 42, width: 464, height: area.height), edges: [.right])
        #expect(abs(state.placedFrame(of: w(1))!.maxX - 700) < 0.001)
    }

    @Test func aWindowDraggedSmallerThanItsMinimumWasNotAtItsMinimum() throws {
        var state = try tiledPair()
        state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        // The app lets the user make it 588 pt wide after all.
        _ = state.resizeTiledWindow(w(2), to: CGRect(x: 1000, y: 42, width: 588, height: area.height), edges: [.left])
        #expect(state.windows[w(2)]?.minimumSize == CGSize(width: 588, height: 0))
        #expect(abs(state.placedFrame(of: w(2))!.minX - 1000) < 0.001)
    }

    @Test func droppingKeepsTheKnownMinimums() throws {
        var state = try tiledPair()
        state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        // Swapped into the narrower left cell, 2 takes the room it needs from 1 right away.
        #expect(state.dropTiledWindow(w(1), at: CGPoint(x: 1200, y: 500)) == .swapped(with: w(2)))
        #expect(abs(state.placedFrame(of: w(2))!.width - 900) < 0.001)
        #expect(abs(state.placedFrame(of: w(2))!.minX - area.minX) < 0.001)
    }

    @Test func windowsThatRefuseTheirCellStayTiledAndGrowTheirCell() throws {
        var state = try tiledPair()
        let changed = state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        #expect(changed)
        #expect(state.windows[w(2)]?.isFloating == false)
        #expect(state.isTiled(w(2)))
        // Only the width did not fit; the height is not a minimum.
        #expect(state.windows[w(2)]?.minimumSize == CGSize(width: 900, height: 0))
        #expect(state.placedFrame(of: w(2)).map { PlacementCheck.matches($0, CGRect(x: 688, y: 42, width: 900, height: area.height)) } == true)
        #expect(state.placedFrame(of: w(1)).map { PlacementCheck.matches($0, CGRect(x: 236, y: 42, width: 444, height: area.height)) } == true)
        // Refusing a cell that already is as large as it gets changes nothing.
        let again = state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        #expect(!again)
    }

    @Test func windowsThatCannotAllFitStayTiled() throws {
        var state = try tiledPair()
        state.windowRefusedCell(w(2), actualSize: CGSize(width: 900, height: 500))
        state.windowRefusedCell(w(1), actualSize: CGSize(width: 600, height: 500))
        #expect(state.isTiled(w(1)) && state.isTiled(w(2)))
        #expect(abs(state.placedFrame(of: w(1))!.width - 537.6) < 0.001)
        #expect(abs(state.placedFrame(of: w(2))!.width - 806.4) < 0.001)
    }

    @Test func newWindowsTakeHalfOfTheCellTheySplit() throws {
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3), now: Fixtures.t0)
        state.windowRefusedCell(w(2), actualSize: CGSize(width: 800, height: 447))
        #expect(state.placedFrame(of: w(2)).map { PlacementCheck.matches($0, CGRect(x: 788, y: 42, width: 800, height: 447)) } == true)
        _ = state.noteFocus(w(2), now: Fixtures.t0)
        _ = state.assignNewWindow(window(4), now: Fixtures.t0)
        // Window 2 sits in a vertical split, so window 4 splits it side by side, both at half its
        // width; its minimum is only honoured again once the app refuses the smaller cell.
        #expect(state.placedFrame(of: w(2)).map { PlacementCheck.matches($0, CGRect(x: 788, y: 42, width: 396, height: 447)) } == true)
        #expect(state.placedFrame(of: w(4)).map { PlacementCheck.matches($0, CGRect(x: 1192, y: 42, width: 396, height: 447)) } == true)
    }

    @Test func aStackCardRefusingTheAreaStaysInTheStack() throws {
        var state = try Fixtures.threeWorkspaces(layout: "deck")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        let changed = state.windowRefusedCell(w(1), actualSize: CGSize(width: 2000, height: 500))
        #expect(!changed)
        #expect(state.isTiled(w(1)))
        #expect(state.windows[w(1)]?.isFloating == false)
    }
}

@Suite("Hidden and full-screen windows")
struct SuspendedWindowTests {
    /// `tiledPair` plus window 3 of another app, splitting window 2 (above 3 on the right).
    private func threeWindows(extra: String = "") throws -> WorkspaceState {
        var state = try tiledPair(extra: extra)
        _ = state.assignNewWindow(window(3, pid: 200, bundle: "com.example.chat"), now: Fixtures.t0)
        return state
    }

    @Test func minimizingOneSameAppWindowLeavesSiblingTiledAndRestoringReTilesBoth() throws {
        var state = try tiledPair()
        _ = state.assignNewWindow(window(3, pid: 101), now: Fixtures.t0)
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))

        state.setMinimized(w(3), true)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)))
        #expect(!state.isVisible(w(3)))
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)

        state.setMinimized(w(3), false)
        #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))
        #expect(state.focusWindow(w(3)).focusWindow == w(3))
        let f1 = try #require(state.placedFrame(of: w(1)))
        let f2 = try #require(state.placedFrame(of: w(2)))
        let f3 = try #require(state.placedFrame(of: w(3)))
        #expect(f1 == leftHalf)
        #expect(!f1.intersects(f2) && !f1.intersects(f3) && !f2.intersects(f3))
    }

    @Test func windowsOfAHiddenAppGiveTheirCellBackUntilShown() throws {
        var state = try threeWindows()
        state.setAppHidden(pid: 200, true)
        #expect(state.windows[w(3)]?.isSuspended == true)
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
        state.setAppHidden(pid: 200, false)
        #expect(state.windows[w(3)]?.isSuspended == false)
        #expect(state.isTiled(w(3)))
        #expect(state.workspace(state.id("代码"))?.tree.windows.count == 3)
    }

    @Test func hiddenWindowsAreNotDimmedOrFocused() throws {
        var state = try threeWindows(extra: #""dimInactiveWindows": true,"#)
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        _ = state.noteFocus(w(2), now: Fixtures.t0)
        #expect(state.windowsToDim() == [w(1), w(3)])
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        _ = state.switchTo(state.workspaces[1].id, now: Fixtures.t0)
        state.setAppHidden(pid: 200, true)
        // Coming back focuses a window that is on screen, not the hidden one used last.
        let transition = state.switchTo(state.id("代码"), now: Fixtures.t0)
        #expect(transition.focusWindow == w(2))
        #expect(state.windowsToDim() == [w(1)])
        #expect(state.previewOrder(of: state.id("代码")).first == w(3))
    }

    @Test func fullScreenWindowsGiveTheirCellBackUntilTheyReturn() throws {
        var state = try tiledPair()
        state.setFullscreen(w(2), true)
        #expect(state.placedFrame(of: w(1)) == area)
        #expect(!state.isTiled(w(2)))
        // Tiling commands ignore the focused full-screen window.
        #expect(state.perform(.resize(.grow), now: Fixtures.t0) == .none)
        state.setFullscreen(w(2), false)
        #expect(state.placedFrame(of: w(1)) == leftHalf)
        #expect(state.placedFrame(of: w(2)) == rightHalf)
    }

    @Test func aWindowStaysOutOfTheTreeWhileAnyReasonRemains() throws {
        var state = try tiledPair()
        state.setFullscreen(w(2), true)
        state.setMinimized(w(2), true)
        state.setFullscreen(w(2), false)
        #expect(!state.isTiled(w(2)))
        state.setMinimized(w(2), false)
        #expect(state.isTiled(w(2)))
    }

    @Test func minimizingFocusedWindowFocusesSoleRemainingAppAcrossLayouts() throws {
        for layout in ["tiles", "deck", "free"] {
            var state = try Fixtures.threeWorkspaces(displays: tilingDisplays, layout: layout,
                                                    extra: #""dimInactiveWindows": true,"#)
            _ = state.noteFocusedDisplay(1)
            _ = state.assignNewWindow(window(1, pid: 101), now: Fixtures.t0)
            _ = state.noteFocus(w(1), now: Fixtures.t0)
            _ = state.assignNewWindow(window(2, pid: 102), now: Fixtures.t0)
            _ = state.noteFocus(w(2), now: Fixtures.t0)
            #expect(state.focusedWindow == w(2))

            let transition = state.setMinimized(w(2), true, now: Fixtures.t0)
            #expect(transition.focusWindow == w(1))
            #expect(state.focusedWindow == w(1))
            #expect(state.windowsToDim().isEmpty)
            if layout == "deck" {
                #expect(transition.layoutChanged)
                #expect(state.isVisible(w(1)))
            }
        }
    }

    @Test func minimizingFocusedWindowFocusesFrontWindowOfSoleRemainingMultiWindowApp() throws {
        var state = try Fixtures.threeWorkspaces(displays: tilingDisplays)
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 101), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 101), now: Fixtures.t0)
        _ = state.noteFocus(w(1), now: Fixtures.t0)
        _ = state.noteFocus(w(2), now: Fixtures.t0)
        _ = state.assignNewWindow(window(3, pid: 102), now: Fixtures.t0)
        _ = state.noteFocus(w(3), now: Fixtures.t0)

        let transition = state.setMinimized(w(3), true, now: Fixtures.t0)
        #expect(transition.focusWindow == w(2))
        #expect(state.focusedWindow == w(2))
    }

    @Test func minimizingFocusedWindowDoesNotGuessWhenMultipleAppsOrNoneRemain() throws {
        // 3 distinct apps: minimizing focused leaves 2 apps -> focusedWindow becomes nil.
        var state = try threeWindows()
        _ = state.noteFocus(w(3), now: Fixtures.t0)
        let multi = state.setMinimized(w(3), true, now: Fixtures.t0)
        #expect(multi.focusWindow == nil)
        #expect(state.focusedWindow == nil)

        // Focused app still has another open window alongside a second app -> 2 apps remain.
        var siblingAndOther = try tiledPair()
        _ = siblingAndOther.assignNewWindow(window(3, pid: 102), now: Fixtures.t0)
        _ = siblingAndOther.noteFocus(w(3), now: Fixtures.t0)
        let multiSibling = siblingAndOther.setMinimized(w(3), true, now: Fixtures.t0)
        #expect(multiSibling.focusWindow == nil)
        #expect(siblingAndOther.focusedWindow == nil)

        // Sole window minimized -> no remaining app to focus.
        var solo = try Fixtures.threeWorkspaces(displays: tilingDisplays)
        _ = solo.noteFocusedDisplay(1)
        _ = solo.assignNewWindow(window(1, pid: 101), now: Fixtures.t0)
        _ = solo.noteFocus(w(1), now: Fixtures.t0)
        let noneLeft = solo.setMinimized(w(1), true, now: Fixtures.t0)
        #expect(noneLeft.focusWindow == nil)
        #expect(solo.focusedWindow == nil)
    }

    @Test func minimizingFocusedWindowIgnoresAlreadySuspendedThirdApp() throws {
        var state = try threeWindows()
        state.setAppHidden(pid: 101, true)
        _ = state.noteFocus(w(3), now: Fixtures.t0)

        let transition = state.setMinimized(w(3), true, now: Fixtures.t0)
        #expect(transition.focusWindow == w(2))
        #expect(state.focusedWindow == w(2))
    }

    @Test func minimizingUnfocusedWindowPreservesCurrentFocus() throws {
        var state = try tiledPair()
        #expect(state.focusedWindow == w(2))

        let transition = state.setMinimized(w(1), true, now: Fixtures.t0)
        #expect(transition.focusWindow == nil)
        #expect(state.focusedWindow == w(2))
    }

    @Test func minimizingFocusedWindowSuppressesImmediateEchoFromInactiveWorkspace() throws {
        var state = try tiledPair()
        let second = state.workspaces[1].id
        _ = state.switchTo(second, now: Fixtures.t0)
        _ = state.assignNewWindow(window(10, pid: 300), now: Fixtures.t0)
        _ = state.noteFocus(w(10), now: Fixtures.t0)
        _ = state.switchTo(state.id("代码"), now: Fixtures.t0)
        _ = state.noteFocus(w(2), now: Fixtures.t0)

        let transition = state.setMinimized(w(2), true, now: Fixtures.t0)
        #expect(transition.focusWindow == w(1))
        // A parked window echo arriving right after minimize must not pull away from the active workspace.
        let echo = state.noteFocus(w(10), now: Fixtures.t0.addingTimeInterval(0.1))
        #expect(echo == .none)
        #expect(state.activeLabel(on: 1) == "代码")
        #expect(state.focusedWindow == w(1))
    }
}

@Suite("Restoring layouts")
struct RestoreLayoutTests {
    @Test func savedTreesArePrunedAndMissingWindowsInserted() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        for id in [UInt32(1), 2, 3] {
            state.adoptExistingWindow(window(id, frame: CGRect(x: 300 + Int(id) * 100, y: 100, width: 400, height: 400)),
                                      workspaceHint: nil)
        }
        // Saved: 3 | 99 (gone), 1 and 2 missing from the tree.
        var saved = BSPTree()
        let a = CGRect(x: 0, y: 0, width: 1000, height: 600)
        saved.insert(w(3), splitting: nil, in: a, gap: 8)
        saved.insert(w(99), splitting: w(3), in: a, gap: 8)
        state.restoreLayout(of: state.id("代码"), mode: .bsp, tree: saved)
        let tree = try #require(state.workspace(state.id("代码"))?.tree)
        #expect(tree.windows.first == w(3))
        #expect(Set(tree.windows) == [w(1), w(2), w(3)])

        state.restoreLayout(of: state.id("代码"), mode: .float, tree: tree)
        #expect(state.workspace(state.id("代码"))?.layout == .float)
    }

    @Test func restoreLayoutPreservesAllWindowsInBSPAndKeepsSavedPaneInStack() throws {
        // [P2-3]: AX may enumerate doc A before saved doc B for the same app PID.
        // In .stack, only one card represents the PID so saved doc B is kept over doc A.
        // In .bsp, every eligible window is tiled, and saved positions for w(2) & w(3) are kept while missing w(1) is inserted.
        for mode in [LayoutMode.bsp, LayoutMode.stack] {
            var state = try Fixtures.threeWorkspaces()
            _ = state.noteFocusedDisplay(1)
            let wsID = state.id("代码")
            let f = CGRect(x: 100, y: 100, width: 500, height: 400)
            // Adopt doc A first, then doc B, both with pid 42; also another app w(3) with pid 99.
            state.adoptExistingWindow(window(1, pid: 42, frame: f), workspaceHint: wsID)
            state.adoptExistingWindow(window(2, pid: 42, frame: f), workspaceHint: wsID)
            state.adoptExistingWindow(window(3, pid: 99, frame: f), workspaceHint: wsID)

            var savedTree = BSPTree()
            var savedStack = WindowStack()
            let area = try #require(state.area(of: wsID))
            if mode == .bsp {
                savedTree.insert(w(2), splitting: nil, in: area, gap: 8)
                savedTree.insert(w(3), splitting: w(2), in: area, gap: 8)
            } else {
                savedStack.insert(w(3))
                savedStack.insert(w(2))
            }

            state.restoreLayout(of: wsID, mode: mode, tree: savedTree, stack: savedStack)
            let ws = try #require(state.workspace(wsID))
            if mode == .bsp {
                #expect(Set(ws.tree.windows) == [w(1), w(2), w(3)])
                #expect(state.isVisible(w(1)) && state.isVisible(w(2)) && state.isVisible(w(3)))
            } else {
                #expect(Set(ws.stack.windows) == [w(2), w(3)])
                #expect(!ws.stack.windows.contains(w(1)))
                #expect(state.isVisible(w(2)))
                #expect(!state.isVisible(w(1)))
            }
        }

        // Restoring a saved BSP tree that already holds two same-PID windows preserves both exact cells.
        var bspState = try Fixtures.threeWorkspaces()
        _ = bspState.noteFocusedDisplay(1)
        let wsID = bspState.id("代码")
        let f = CGRect(x: 100, y: 100, width: 500, height: 400)
        bspState.adoptExistingWindow(window(1, pid: 42, frame: f), workspaceHint: wsID)
        bspState.adoptExistingWindow(window(2, pid: 42, frame: f), workspaceHint: wsID)
        let area = try #require(bspState.area(of: wsID))
        var exactTree = BSPTree()
        exactTree.insert(w(2), splitting: nil, in: area, gap: 8)
        exactTree.insert(w(1), splitting: w(2), in: area, gap: 8)
        bspState.restoreLayout(of: wsID, mode: .bsp, tree: exactTree)
        let restoredTree = try #require(bspState.workspace(wsID)?.tree)
        #expect(restoredTree == exactTree)
    }

    @Test func settingsRebuildPreservesUnfloatedTiledFramesOnFloatSwitch() throws {
        // [P2-4]: Workspace defaults to .float in config, switches to .bsp, opens overlapping apps,
        // rebuilds state (like Coordinator.applySettings), then switches back to .float.
        let data = Data(#"{"workspaces":[{"name":"FreeDefault","layout":"free"}]}"#.utf8)
        let config = try ConfigLoader.resolve(data: data).config
        var old = WorkspaceState(config: config, displays: [Fixtures.laptop])
        _ = old.noteFocusedDisplay(1)
        let wsID = old.id("FreeDefault")
        _ = old.perform(.setLayout(.bsp), now: Fixtures.t0)

        let sameInitial = CGRect(x: 120, y: 120, width: 520, height: 420)
        _ = old.assignNewWindow(window(1, pid: 101, frame: sameInitial), now: Fixtures.t0)
        _ = old.assignNewWindow(window(2, pid: 102, frame: sameInitial), now: Fixtures.t0)
        let tiledBefore = old.placedFrames(in: wsID)
        #expect(tiledBefore[w(1)] != tiledBefore[w(2)])
        #expect(old.windows[w(1)]?.hasFloatFrame == false)
        #expect(old.windows[w(2)]?.hasFloatFrame == false)

        // Mimic Coordinator.applySettings rebuild.
        var fresh = WorkspaceState(config: config, displays: [Fixtures.laptop])
        let oldWS = try #require(old.workspace(wsID))
        let hint = fresh.workspaces.first { $0.index == oldWS.index }?.id
        for id in oldWS.windowOrder {
            guard let win = old.windows[id] else { continue }
            fresh.adoptExistingWindow(
                WindowDescriptor(id: id, pid: win.pid, bundleID: win.bundleID, frame: win.frame),
                workspaceHint: hint, floating: win.isFloating, hasFloatFrame: hint != nil ? win.hasFloatFrame : nil
            )
        }
        if let hint {
            fresh.restoreLayout(of: hint, mode: oldWS.layout, tree: oldWS.tree, stack: oldWS.stack)
        }
        _ = fresh.switchTo(try #require(hint), now: Fixtures.t0)
        #expect(fresh.windows[w(1)]?.hasFloatFrame == false)
        #expect(fresh.windows[w(2)]?.hasFloatFrame == false)

        // Switching back to .float must retain distinct tiled positions instead of overlapping initial frames.
        _ = fresh.perform(.setLayout(.float), now: Fixtures.t0)
        let f1 = try #require(fresh.windows[w(1)]?.frame)
        let f2 = try #require(fresh.windows[w(2)]?.frame)
        #expect(f1 != f2)
        #expect(f1 == tiledBefore[w(1)])
        #expect(f2 == tiledBefore[w(2)])
    }
}

@Suite("Preview stacking")
struct PreviewOrderTests {
    @Test func minimizedWindowsNeverCoverLiveContent() throws {
        var state = try tiledPair(extra: #""floatRules": [ { "bundleId": "com.example.palette" } ],"#)
        _ = state.assignNewWindow(window(3, bundle: "com.example.palette"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(4), now: Fixtures.t0)
        state.setMinimized(w(4), true)
        _ = state.noteFocus(w(4), now: Fixtures.t0)
        // Back to front: minimized, tiled, then floating.
        #expect(state.previewOrder(of: state.id("代码")) == [w(4), w(1), w(2), w(3)])
    }
}
