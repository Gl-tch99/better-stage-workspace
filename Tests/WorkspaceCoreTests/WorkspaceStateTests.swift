import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private func window(_ id: UInt32, pid: Int32 = 100, bundle: String? = "com.example.editor",
                    frame: CGRect = CGRect(x: 400, y: 100, width: 600, height: 400)) -> WindowDescriptor {
    WindowDescriptor(id: WindowID(id), pid: pid, bundleID: bundle, frame: frame)
}

@Suite("Workspace initialization")
struct InitializationTests {
    @Test func namedAndUnnamedWorkspacesAreCreatedWithoutWindows() throws {
        let state = try Fixtures.threeWorkspaces()
        #expect(state.workspaces.map(\.label) == ["代码", "2", "资料"])
        #expect(state.windows.isEmpty)
        #expect(state.activeLabel(on: 1) == "代码")
        #expect(state.activeLabel(on: 2) == "资料")
    }

    @Test func missingWorkspaceListFallsBackToDefaultCount() throws {
        let state = WorkspaceState(config: try Fixtures.config("{}"), displays: [Fixtures.laptop])
        #expect(state.workspaces.map(\.label) == ["1", "2", "3", "4", "5"])
    }

    @Test func secondDisplayWithoutAssignedWorkspaceBorrowsAnUnpinnedOne() throws {
        let config = try Fixtures.config(#"{ "workspaces": [ {}, {}, {} ] }"#)
        let state = WorkspaceState(config: config, displays: [Fixtures.laptop, Fixtures.external])
        #expect(state.activeLabel(on: 1) == "1")
        #expect(state.activeLabel(on: 2) == "3")
        #expect(state.workspace(state.id("3"))?.display == 2)
    }

    @Test func singleWorkspaceWithTwoDisplaysCreatesAnExtraWorkspace() throws {
        let config = try Fixtures.config(#"{ "workspaces": [ { "name": "唯一" } ] }"#)
        let state = WorkspaceState(config: config, displays: [Fixtures.laptop, Fixtures.external])
        #expect(state.workspaces.map(\.label) == ["唯一", "2"])
        #expect(state.activeLabel(on: 2) == "2")
    }
}

@Suite("Switching")
struct SwitchingTests {
    @Test func switchingUpdatesOnlyTheTargetDisplay() throws {
        var state = try Fixtures.threeWorkspaces()
        let result = state.switchTo(state.id("2"), now: Fixtures.t0)
        #expect(result.layoutChanged)
        #expect(state.activeLabel(on: 1) == "2")
        #expect(state.activeLabel(on: 2) == "资料")
    }

    @Test func switchingShowsOnlyTargetWindowsAndRestoresFocus() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.switchTo(state.id("2"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(2))

        let back = state.switchTo(state.id("代码"), now: Fixtures.t0.addingTimeInterval(3))
        #expect(state.isVisible(WindowID(1)))
        #expect(!state.isVisible(WindowID(2)))
        #expect(back.focusWindow == WindowID(1))
        #expect(state.windows[WindowID(1)]?.frame == CGRect(x: 400, y: 100, width: 600, height: 400))
    }

    @Test func selectingAWorkspaceOnAnotherDisplayActivatesItThereAndMovesFocus() throws {
        let config = try Fixtures.config(#"{ "workspaces": [ {"name":"代码"}, {"name":"聊天"}, {"name":"资料"} ] }"#)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop, Fixtures.external])
        _ = state.noteFocusedDisplay(1)

        let result = state.switchTo(state.id("资料"), now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "代码")
        #expect(state.activeLabel(on: 2) == "资料")
        #expect(result.focusDisplay == 2)
        #expect(state.focusedDisplay == 2)
        #expect(state.workspace(state.id("资料"))?.display == 2)
    }

    @Test func relativeSwitchingWrapsWithinTheFocusedDisplay() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.perform(.switchNext, now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "2")
        _ = state.perform(.switchNext, now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "代码")
        _ = state.perform(.switchPrevious, now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "2")
        #expect(state.activeLabel(on: 2) == "资料")
    }

    @Test func untargetedCommandsFollowKeyboardFocusDisplay() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(2)
        _ = state.perform(.toggleLayout, now: Fixtures.t0)
        #expect(state.workspace(state.id("资料"))?.layout == .stack)
        #expect(state.workspace(state.id("代码"))?.layout == .bsp)
    }

    @Test func backAndForthReturnsToPreviousWorkspace() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.switchTo(state.id("2"), now: Fixtures.t0)
        _ = state.perform(.backAndForth, now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "代码")
        _ = state.perform(.backAndForth, now: Fixtures.t0)
        #expect(state.activeLabel(on: 1) == "2")
    }

    @Test func switchingToTheActiveWorkspaceIsANoOp() throws {
        var state = try Fixtures.threeWorkspaces()
        let result = state.switchTo(state.id("代码"), now: Fixtures.t0)
        #expect(!result.layoutChanged)
    }
}

@Suite("New window routing")
struct RoutingTests {
    @Test func appRuleRoutesNewWindowsAndUnruledAppsUseTheOperationWorkspace() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 7, bundle: "com.google.Chrome"), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 8, bundle: "com.apple.TextEdit"), now: Fixtures.t0)
        #expect(state.label(ofWindow: WindowID(1)) == "资料")
        #expect(state.label(ofWindow: WindowID(2)) == "代码")
    }

    @Test func routedWindowIsRemappedOntoTheTargetDisplay() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, bundle: "com.google.Chrome"), now: Fixtures.t0)
        let frame = try #require(state.windows[WindowID(1)]?.frame)
        #expect(state.availableFrame(for: 2)!.contains(frame))
    }

    @Test func newWindowRoutedAwayDoesNotPullTheUserAlong() throws {
        let config = try Fixtures.config(#"{ "workspaces": [ {"name":"代码"}, {"name":"资料"} ], "appRules": [ { "bundleId": "com.google.Chrome", "workspace": "资料" } ] }"#)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop])
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(1), now: Fixtures.t0)
        let routed = state.assignNewWindow(window(2, pid: 7, bundle: "com.google.Chrome"), now: Fixtures.t0)
        #expect(routed.focusWindow == WindowID(1))
        // The application focuses its brand-new window right after creation.
        let echo = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(0.2))
        #expect(!echo.layoutChanged)
        #expect(state.activeLabel(on: 1) == "代码")
    }

    @Test func manualMoveIsNotUndoneByReactivationAndLaterWindowsStillFollowTheRule() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 7, bundle: "com.google.Chrome"), now: Fixtures.t0)
        _ = state.switchTo(state.id("资料"), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(2))
        _ = state.moveFocusedWindow(to: state.id("2"), now: Fixtures.t0.addingTimeInterval(3))
        #expect(state.label(ofWindow: WindowID(1)) == "2")

        // Activation via Dock jumps to its current workspace instead of re-running the rule.
        let activation = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(10))
        #expect(activation.layoutChanged)
        #expect(state.label(ofWindow: WindowID(1)) == "2")
        #expect(state.activeLabel(on: 1) == "2")

        _ = state.assignNewWindow(window(3, pid: 7, bundle: "com.google.Chrome"), now: Fixtures.t0.addingTimeInterval(11))
        #expect(state.label(ofWindow: WindowID(3)) == "资料")
    }

    @Test func repeatedEventsForAKnownWindowDoNotResetItsWorkspace() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.moveFocusedWindow(to: state.id("2"), now: Fixtures.t0.addingTimeInterval(2))
        _ = state.assignNewWindow(window(1), now: Fixtures.t0.addingTimeInterval(3))
        #expect(state.label(ofWindow: WindowID(1)) == "2")
    }

    @Test func adoptedStartupWindowsJoinTheActiveWorkspaceOfTheirDisplay() throws {
        var state = try Fixtures.threeWorkspaces()
        state.adoptExistingWindow(window(1, bundle: "com.google.Chrome"), workspaceHint: nil)
        state.adoptExistingWindow(window(2, frame: CGRect(x: 1800, y: 100, width: 500, height: 500)), workspaceHint: nil)
        state.adoptExistingWindow(window(3), workspaceHint: state.id("2"))
        #expect(state.label(ofWindow: WindowID(1)) == "代码")
        #expect(state.label(ofWindow: WindowID(2)) == "资料")
        #expect(state.label(ofWindow: WindowID(3)) == "2")
    }
}

@Suite("Moving the focused window")
struct MoveWindowTests {
    @Test func onlyTheFocusedWindowMovesAndTheUserStays() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 5), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 5), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(1.1))

        let result = state.moveFocusedWindow(to: state.id("资料"), now: Fixtures.t0.addingTimeInterval(2))
        #expect(result.layoutChanged)
        #expect(state.label(ofWindow: WindowID(2)) == "资料")
        #expect(state.label(ofWindow: WindowID(1)) == "代码")
        #expect(state.activeLabel(on: 1) == "代码")
        #expect(state.activeLabel(on: 2) == "资料")
        #expect(result.focusWindow == WindowID(1))
        #expect(state.availableFrame(for: 2)!.contains(state.windows[WindowID(2)]!.frame))
    }

    @Test func focusEchoFromTheMovedWindowDoesNotFollowIt() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.moveFocusedWindow(to: state.id("2"), now: Fixtures.t0.addingTimeInterval(2))
        let echo = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(2.1))
        #expect(!echo.layoutChanged)
        #expect(state.activeLabel(on: 1) == "代码")
    }

    @Test func movingWithoutAFocusedWindowDoesNothing() throws {
        var state = try Fixtures.threeWorkspaces()
        let result = state.moveFocusedWindow(to: state.id("2"), now: Fixtures.t0)
        #expect(!result.layoutChanged)
    }
}

@Suite("External activation")
struct ExternalActivationTests {
    @Test func activatingAWindowOnAnotherDisplayFocusesThatDisplay() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 7, bundle: "com.google.Chrome"), now: Fixtures.t0)
        let result = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(5))
        #expect(state.focusedDisplay == 2)
        #expect(result.focusDisplay == 2)
        #expect(state.activeLabel(on: 1) == "代码")
    }

    @Test func staleFocusEventsRightAfterASwitchAreIgnored() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.switchTo(state.id("2"), now: Fixtures.t0.addingTimeInterval(5))
        let late = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(5.1))
        #expect(!late.layoutChanged)
        #expect(state.activeLabel(on: 1) == "2")
    }

    @Test func closingAWindowRefocusesTheActiveWorkspaceInsteadOfJumping() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 5), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 6), now: Fixtures.t0)
        _ = state.switchTo(state.id("2"), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.assignNewWindow(window(3, pid: 5), now: Fixtures.t0.addingTimeInterval(2))
        _ = state.noteFocus(WindowID(3), now: Fixtures.t0.addingTimeInterval(3))

        let closed = state.removeWindow(WindowID(3), now: Fixtures.t0.addingTimeInterval(10))
        #expect(closed.focusWindow == nil)
        // The app hands focus to its other window, which lives in "代码".
        let echo = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(10.1))
        #expect(!echo.layoutChanged)
        #expect(state.activeLabel(on: 1) == "2")
        #expect(state.windows[WindowID(3)] == nil)
    }
}

@Suite("Displays")
struct DisplayTests {
    @Test func releasingAWindowFreesItsCellWithoutMovingFocus() throws {
        var state = try Fixtures.threeWorkspaces(displays: [Fixtures.laptop])
        _ = state.assignNewWindow(window(1, pid: 5), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 6), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(1))

        state.releaseWindow(WindowID(2))
        #expect(state.windows[WindowID(2)] == nil)
        #expect(state.focusedWindow == nil)
        let ws = try #require(state.workspace(state.id("代码")))
        #expect(ws.windowOrder == [WindowID(1)])
        #expect(ws.tree.windows == [WindowID(1)])
        // The focus that follows is the user's, on the window they took away: not ours to answer.
        #expect(!state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(2)).layoutChanged)
    }

    @Test func displayContainingPrefersTheLargestOverlapThenTheNearestDisplay() {
        let displays = [Fixtures.laptop, Fixtures.external]
        // Mostly on the external display, though it starts on the laptop.
        #expect(DisplayInfo.display(containing: CGRect(x: 1400, y: 100, width: 800, height: 600), in: displays) == 2)
        #expect(DisplayInfo.display(containing: CGRect(x: 100, y: 100, width: 800, height: 600), in: displays) == 1)
        // Off every display: the nearest one.
        #expect(DisplayInfo.display(containing: CGRect(x: -900, y: 100, width: 800, height: 600), in: displays) == 1)
    }

    @Test func mainDisplayChangeMovesEveryWorkspaceToTheNewMainDisplay() throws {
        var state = WorkspaceState(config: try Fixtures.config(#"{ "workspaces": [ {}, {} ] }"#), displays: [Fixtures.laptop])
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        var newMain = Fixtures.external
        newMain.isMain = true
        state.updateDisplays([newMain])
        #expect(state.workspaces.allSatisfy { $0.display == 2 })
        #expect(state.activeLabel(on: 2) == "1")
        #expect(state.availableFrame(for: 2)!.contains(state.windows[WindowID(1)]!.frame))
    }

    @Test func disconnectingADisplayMovesItsWorkspacesToTheRemainingOne() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.assignNewWindow(window(1, bundle: "com.google.Chrome"), now: Fixtures.t0)
        state.updateDisplays([Fixtures.laptop])
        #expect(state.workspace(state.id("资料"))?.display == 1)
        #expect(state.activeWorkspace[2] == nil)
        #expect(state.activeLabel(on: 1) == "代码")
        #expect(!state.isVisible(WindowID(1)))
        #expect(state.availableFrame(for: 1)!.contains(state.windows[WindowID(1)]!.frame))

        state.updateDisplays([Fixtures.laptop, Fixtures.external])
        #expect(state.workspace(state.id("资料"))?.display == 2)
        #expect(state.activeLabel(on: 2) == "资料")
    }
}

@Suite("Moving windows by dragging")
struct DragMoveWindowTests {
    @Test func aWindowMovedAwayKeepsTheUserHereAndFocusMovesOnOnlyIfItHadIt() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2), now: Fixtures.t0)
        _ = state.noteFocus(WindowID(2), now: Fixtures.t0)
        // 1 is not focused: it leaves, focus stays on 2.
        let first = state.moveWindow(WindowID(1), to: state.id("2"), now: Fixtures.t0)
        #expect(first == Transition(layoutChanged: true))
        #expect(state.label(ofWindow: WindowID(1)) == "2")
        #expect(state.focusedWindow == WindowID(2))
        #expect(state.activeLabel(on: 1) == "代码")
        // 2 is focused: it leaves too and nothing is left to focus here.
        let second = state.moveWindow(WindowID(2), to: state.id("2"), now: Fixtures.t0)
        #expect(second.layoutChanged)
        #expect(state.focusedWindow == nil)
        #expect(state.moveWindow(WindowID(2), to: state.id("2"), now: Fixtures.t0) == .none)
    }
}

@Suite("Window selection by app")
struct WindowSelectionTests {
    @Test func freeLayoutSelectionIsIndependentAcrossWorkspaces() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        let first = WindowID(1)
        let sibling = WindowID(2)
        let otherApp = WindowID(3)
        let otherWorkspace = WindowID(4)
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2), now: Fixtures.t0)
        _ = state.assignNewWindow(window(3, pid: 200), now: Fixtures.t0)
        _ = state.noteFocus(sibling, now: Fixtures.t0)
        _ = state.noteFocusedDisplay(2)
        let externalFrame = CGRect(x: 2000, y: 100, width: 600, height: 400)
        _ = state.assignNewWindow(window(4, frame: externalFrame), now: Fixtures.t0)
        _ = state.noteFocus(otherWorkspace, now: Fixtures.t0)
        #expect(!state.isVisible(first) && state.isVisible(sibling))
        #expect(state.isVisible(otherApp) && state.isVisible(otherWorkspace))

        let selection = state.focusWindow(first)
        #expect(selection.focusWindow == first)
        #expect(selection.layoutChanged)
        #expect(state.focusedDisplay == 1)
        #expect(state.isVisible(first) && !state.isVisible(sibling))
        #expect(state.isVisible(otherApp) && state.isVisible(otherWorkspace))
        #expect(state.placedFrame(of: otherWorkspace) == externalFrame)
    }
}

@Suite("Window area")
struct ReservedAreaTests {
    /// Laptop window area with the default gaps and taskbar reservation.
    let main = CGRect(x: 238, y: 44, width: 1348, height: 898)

    @Test func theUnpinnedShelfDropsDownOverTheWindowArea() throws {
        let state = try Fixtures.threeWorkspaces(layout: "free")
        #expect(try #require(state.availableFrame(for: 1)) == main)
        let shelf = try #require(state.shelfFrame(for: 1))
        #expect(shelf == CGRect(x: 236, y: 34, width: 1352, height: 40))
        #expect(shelf.intersects(main))
    }

    @Test func aPinnedShelfKeepsItsBandAboveTheWindows() throws {
        let state = try Fixtures.threeWorkspaces(layout: "free", extra: #""shelf": { "pinned": true },"#)
        let shelf = try #require(state.shelfFrame(for: 1))
        let available = try #require(state.availableFrame(for: 1))
        #expect(shelf == CGRect(x: 236, y: 34, width: 1352, height: 40))
        #expect(available == CGRect(x: 238, y: 88, width: 1348, height: 854))
        #expect(!shelf.intersects(available))
    }

    @Test func newWindowsAreKeptInsideTheMainArea() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, frame: CGRect(x: 1300, y: 50, width: 900, height: 2000)), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 200, frame: CGRect(x: 0, y: 200, width: 500, height: 300)), now: Fixtures.t0)
        for id in [WindowID(1), WindowID(2)] {
            let frame = try #require(state.windows[id]?.frame)
            #expect(main.contains(frame))
        }
    }

    @Test func windowsOpenedFullSizeFillTheMainArea() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, frame: Fixtures.laptop.visibleFrame), now: Fixtures.t0)
        #expect(state.windows[WindowID(1)]?.frame == main)
    }

    @Test func zoomingAWindowFillsExactlyTheMainArea() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        let corrected = state.updateFrame(WindowID(1), to: Fixtures.laptop.visibleFrame)
        #expect(corrected == main)
        #expect(state.windows[WindowID(1)]?.frame == main)
    }

    @Test func movesInsideTheMainAreaAreAcceptedAndTheTaskbarStaysClear() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        let inside = CGRect(x: 400, y: main.minY + 8, width: 300, height: 300)
        #expect(state.updateFrame(WindowID(1), to: inside) == nil)
        #expect(state.windows[WindowID(1)]?.frame == inside)
        // Moving into the taskbar keeps the window's size and pushes it back up.
        let offBottom = CGRect(x: 900, y: 800, width: 300, height: 300)
        let corrected = CGRect(x: offBottom.minX, y: main.maxY - offBottom.height,
                               width: offBottom.width, height: offBottom.height)
        #expect(state.updateFrame(WindowID(1), to: offBottom) == corrected)
        let stored = try #require(state.windows[WindowID(1)]?.frame)
        #expect(stored == corrected)
        #expect(main.contains(stored))
    }

    @Test func thePinnedShelfConstrainsTopEdgeMovesAndResizes() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free", extra: #""shelf": { "pinned": true },"#)
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        // The pinned shelf ends at y 74; the window area starts at y 88.
        _ = state.updateFrame(WindowID(1), to: CGRect(x: 400, y: 300, width: 300, height: 300))
        // Same size, moved up into the shelf: keep the size, push it back down.
        #expect(state.updateFrame(WindowID(1), to: CGRect(x: 400, y: 50, width: 300, height: 300))
                == CGRect(x: 400, y: 88, width: 300, height: 300))
        // Top edge dragged into the shelf: keep the bottom edge.
        #expect(state.updateFrame(WindowID(1), to: CGRect(x: 400, y: 60, width: 300, height: 540))
                == CGRect(x: 400, y: 88, width: 300, height: 512))
        // Off the left edge is the user's choice.
        #expect(state.updateFrame(WindowID(1), to: CGRect(x: 100, y: 300, width: 300, height: 300)) == nil)
    }

    @Test func storedFramesCanBypassFitting() throws {
        var state = try Fixtures.threeWorkspaces(layout: "free")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        // An app that refuses the fitted size keeps its own frame.
        let stubborn = CGRect(x: 200, y: 50, width: 1400, height: 300)
        #expect(state.updateFrame(WindowID(1), to: stubborn, constrain: false) == nil)
        #expect(state.windows[WindowID(1)]?.frame == stubborn)
    }

    @Test func placementPlanAndWorkspaceIndexMatchIndividualQueries() throws {
        let config = try Fixtures.config(#"{"workspaces":[{"name":"T","layout":"tiles"},{"name":"D","layout":"deck"},{"name":"F","layout":"free"}]}"#)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop])
        let ws = state.workspaces.map(\.id)
        for (idx, (pid, w)) in [(10, 1), (10, 2), (20, 3), (30, 4), (30, 5), (40, 6), (40, 7)].enumerated() {
            state.adoptExistingWindow(window(UInt32(w), pid: Int32(pid)), workspaceHint: ws[idx % ws.count])
        }
        state.setMinimized(WindowID(5), true)
        _ = state.switchTo(ws[1], now: Fixtures.t0)
        state.updateDisplays([Fixtures.laptop, Fixtures.external, DisplayInfo(id: 3, name: "Third", frame: CGRect(x: 3600, y: 0, width: 1200, height: 900), visibleFrame: CGRect(x: 3600, y: 30, width: 1200, height: 870), isMain: false)])
        for workspace in state.workspaces {
            #expect(state.workspace(workspace.id) == workspace)
        }
        let plan = state.placementPlan(excluding: WindowID(2))
        let expectedIDs = Set(state.windows.values.filter { !$0.isSuspended && $0.id != WindowID(2) }.map(\.id))
        #expect(Set(plan.map(\.id)) == expectedIDs)
        for entry in plan {
            #expect(entry.isVisible == state.isVisible(entry.id))
            #expect(entry.isTiled == state.isTiled(entry.id))
            #expect(entry.frame == state.placedFrame(of: entry.id))
        }
    }

    @Test func preferredActivationWindowAndSwitchToWindowRespectRecencyAndBypassEcho() throws {
        let config = try Fixtures.config(#"{"workspaces":[{"name":"One"},{"name":"Two"},{"name":"Three","layout":"deck"}]}"#)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop])
        let ws1 = state.id("One"), ws2 = state.id("Two"), ws3 = state.id("Three")

        // App 100 has windows on ws1 (win 1), ws2 (win 2), and ws3 deck (win 3 behind win 4 of app 200).
        _ = state.switchTo(ws1, now: Fixtures.t0)
        _ = state.assignNewWindow(window(1, pid: 100), now: Fixtures.t0)
        _ = state.switchTo(ws2, now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 100), now: Fixtures.t0)
        _ = state.switchTo(ws3, now: Fixtures.t0)
        _ = state.assignNewWindow(window(3, pid: 100), now: Fixtures.t0)
        _ = state.assignNewWindow(window(4, pid: 200), now: Fixtures.t0)

        // When active ws3 already has a non-suspended window of pid 100, preferActiveWorkspace chooses win 3.
        #expect(state.preferredActivationWindow(for: 100) == WindowID(3))

        // Focus win 2 on ws2, then win 1 on ws1, then switch to empty/other ws (or focus win 4 on ws3 after removing win 3).
        _ = state.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(2))
        _ = state.removeWindow(WindowID(3), now: Fixtures.t0.addingTimeInterval(3))
        _ = state.switchTo(ws3, now: Fixtures.t0.addingTimeInterval(4))

        // Neither ws3 has pid 100 -> picks most recently focused window (win 1 on ws1).
        #expect(state.preferredActivationWindow(for: 100) == WindowID(1))

        // switchToWindow bypasses programmaticUntil (< 0.6s) and echoUntil, jumping straight to ws1 and focusing win 1.
        let t = state.switchToWindow(WindowID(1), now: Fixtures.t0.addingTimeInterval(4.1))
        #expect(t.layoutChanged)
        #expect(t.focusWindow == WindowID(1))
        #expect(state.activeLabel(on: 1) == "One")
        #expect(state.focusedWindow == WindowID(1))

        // Minimized-only fallback: minimize win 1, win 2 is still active; minimize win 2 -> falls back to minimized win 1 (higher rank).
        state.setMinimized(WindowID(1), true)
        #expect(state.preferredActivationWindow(for: 100) == WindowID(2))
        state.setMinimized(WindowID(2), true)
        #expect(state.preferredActivationWindow(for: 100) == WindowID(1))
        #expect(state.preferredActivationWindow(for: 100, includeMinimized: false) == nil)

        // Hidden-only fallback when includeHidden: true.
        state.setAppHidden(pid: 100, true)
        state.setMinimized(WindowID(1), false)
        state.setMinimized(WindowID(2), false)
        #expect(state.preferredActivationWindow(for: 100, includeHidden: false) == nil)
        #expect(state.preferredActivationWindow(for: 100, includeHidden: true) == WindowID(1))

        // Zero-window app returns nil.
        #expect(state.preferredActivationWindow(for: 999) == nil)
    }

    @Test func restoreFocusHistoryPreservesCrossWorkspaceRecencyAcrossRebuilds() throws {
        let config = try Fixtures.config(#"{"workspaces":[{"name":"One"},{"name":"Two"},{"name":"Three"}]}"#)
        var old = WorkspaceState(config: config, displays: [Fixtures.laptop])
        let ws1 = old.id("One"), ws2 = old.id("Two"), ws3 = old.id("Three")

        _ = old.switchTo(ws1, now: Fixtures.t0)
        _ = old.assignNewWindow(window(1, pid: 100), now: Fixtures.t0)
        _ = old.switchTo(ws2, now: Fixtures.t0)
        _ = old.assignNewWindow(window(2, pid: 100), now: Fixtures.t0)

        // Focus win 1 (ws1), then win 2 (ws2), then move to empty ws3.
        _ = old.noteFocus(WindowID(1), now: Fixtures.t0.addingTimeInterval(1))
        _ = old.noteFocus(WindowID(2), now: Fixtures.t0.addingTimeInterval(2))
        _ = old.switchTo(ws3, now: Fixtures.t0.addingTimeInterval(3))
        #expect(old.preferredActivationWindow(for: 100) == WindowID(2))

        // Rebuild state (simulating applySettings) and migrate focus history.
        var fresh = WorkspaceState(config: config, displays: [Fixtures.laptop])
        for ws in old.workspaces {
            let hint = fresh.workspaces.first { $0.index == ws.index }?.id
            for id in ws.windowOrder {
                guard let w = old.windows[id] else { continue }
                fresh.adoptExistingWindow(window(id.rawValue, pid: w.pid), workspaceHint: hint)
            }
        }
        for (d, active) in old.activeWorkspace {
            if let idx = old.workspace(active)?.index,
               let id = fresh.workspaces.first(where: { $0.index == idx && $0.display == d })?.id {
                _ = fresh.switchTo(id, now: .distantPast)
            }
        }
        fresh.restoreFocusHistory(from: old)
        fresh.restoreFocus(window: old.focusedWindow, display: old.focusedDisplay)

        #expect(fresh.preferredActivationWindow(for: 100) == WindowID(2))
    }

    @Test func moveFocusedWindowAndFollowDoesNotPolluteRemainingSourceWindowRecency() throws {
        let config = try Fixtures.config(#"{"workspaces":[{"name":"One"},{"name":"Two"},{"name":"Three"}]}"#)
        var state = WorkspaceState(config: config, displays: [Fixtures.laptop])
        let ws1 = state.id("One"), ws2 = state.id("Two"), ws3 = state.id("Three")

        // App B (pid 200) has B1 on ws1 and B2 on ws2. App A (pid 100) has A on ws1.
        _ = state.switchTo(ws1, now: Fixtures.t0)
        _ = state.assignNewWindow(window(11, pid: 200), now: Fixtures.t0) // B1
        _ = state.assignNewWindow(window(10, pid: 100), now: Fixtures.t0) // A
        _ = state.switchTo(ws2, now: Fixtures.t0)
        _ = state.assignNewWindow(window(12, pid: 200), now: Fixtures.t0) // B2

        // Focus B1 first, then B2 last, then return to ws1 focusing A (not B1).
        _ = state.noteFocus(WindowID(11), now: Fixtures.t0.addingTimeInterval(1))
        _ = state.noteFocus(WindowID(12), now: Fixtures.t0.addingTimeInterval(2))
        _ = state.noteFocus(WindowID(10), now: Fixtures.t0.addingTimeInterval(3))
        #expect(state.focusedWindow == WindowID(10))

        // Move A to ws3 and follow -> B1 on ws1 must NOT become newer than B2!
        let t = state.moveFocusedWindowAndFollow(to: ws3, now: Fixtures.t0.addingTimeInterval(4))
        #expect(t.focusWindow == WindowID(10))
        #expect(state.activeLabel(on: 1) == "Three")
        #expect(state.preferredActivationWindow(for: 200) == WindowID(12))
    }
}
