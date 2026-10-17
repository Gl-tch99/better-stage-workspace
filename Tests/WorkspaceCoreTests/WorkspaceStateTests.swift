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
        #expect(state.workspace(state.id("资料"))?.layout == .float)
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

@Suite("Reserved strip area")
struct ReservedAreaTests {
    /// Laptop visible frame is (0, 30, 1600, 970). The default left strip (212 pt) and 12 pt outer
    /// gaps on every side leave (236, 42, 1352, 946). Free layout, so frames are the user's own.
    let main = CGRect(x: 236, y: 42, width: 1352, height: 946)

    @Test func theStripSitsOnTheLeftByDefaultAndNeverOverlapsTheWindowArea() throws {
        let state = try Fixtures.threeWorkspaces(layout: "float")
        let available = try #require(state.availableFrame(for: 1))
        let strip = try #require(state.stripFrame(for: 1))
        #expect(state.strip.position == .left)
        #expect(available == main)
        #expect(strip.maxX < available.minX)
    }

    @Test func newWindowsAreKeptInsideTheMainArea() throws {
        var state = try Fixtures.threeWorkspaces(layout: "float")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, frame: CGRect(x: 1300, y: 50, width: 900, height: 2000)), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, frame: CGRect(x: 0, y: 200, width: 500, height: 300)), now: Fixtures.t0)
        let strip = try #require(state.stripFrame(for: 1))
        for id in [WindowID(1), WindowID(2)] {
            let frame = try #require(state.windows[id]?.frame)
            #expect(main.contains(frame))
            #expect(!frame.intersects(strip))
        }
    }

    @Test func windowsOpenedFullSizeFillTheMainArea() throws {
        var state = try Fixtures.threeWorkspaces(layout: "float")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, frame: Fixtures.laptop.visibleFrame), now: Fixtures.t0)
        #expect(state.windows[WindowID(1)]?.frame == main)
    }

    @Test func zoomingAWindowFillsExactlyTheMainArea() throws {
        var state = try Fixtures.threeWorkspaces(layout: "float")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        let corrected = state.updateFrame(WindowID(1), to: Fixtures.laptop.visibleFrame)
        #expect(corrected == main)
        #expect(state.windows[WindowID(1)]?.frame == main)
    }

    @Test func movesInsideTheMainAreaAreAcceptedAsIs() throws {
        var state = try Fixtures.threeWorkspaces(layout: "float")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        let inside = CGRect(x: 400, y: 50, width: 300, height: 300)
        #expect(state.updateFrame(WindowID(1), to: inside) == nil)
        #expect(state.windows[WindowID(1)]?.frame == inside)
        // Hanging off the far edges is the user's choice; only the strip side is protected.
        let offBottom = CGRect(x: 900, y: 800, width: 300, height: 300)
        #expect(state.updateFrame(WindowID(1), to: offBottom) == nil)
    }

    @Test func draggingIntoTheStripShiftsAndResizingIntoItTrims() throws {
        var state = try Fixtures.threeWorkspaces(layout: "float")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        _ = state.updateFrame(WindowID(1), to: CGRect(x: 400, y: 50, width: 300, height: 300))
        // Same size, moved left: keep the size, push it back out.
        #expect(state.updateFrame(WindowID(1), to: CGRect(x: 100, y: 50, width: 300, height: 300))
                == CGRect(x: 236, y: 50, width: 300, height: 300))
        // Left edge dragged into the strip: keep the right edge.
        #expect(state.updateFrame(WindowID(1), to: CGRect(x: 150, y: 50, width: 386, height: 300))
                == CGRect(x: 236, y: 50, width: 300, height: 300))
    }

    @Test func storedFramesCanBypassFitting() throws {
        var state = try Fixtures.threeWorkspaces(layout: "float")
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1), now: Fixtures.t0)
        // An app that refuses the fitted size keeps its own frame.
        let stubborn = CGRect(x: 200, y: 50, width: 1400, height: 300)
        #expect(state.updateFrame(WindowID(1), to: stubborn, constrain: false) == nil)
        #expect(state.windows[WindowID(1)]?.frame == stubborn)
    }
}
