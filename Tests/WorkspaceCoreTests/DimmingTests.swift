import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private func w(_ n: UInt32) -> WindowID { WindowID(n) }

private func window(_ id: UInt32, pid: Int32, frame: CGRect = CGRect(x: 400, y: 100, width: 600, height: 400)) -> WindowDescriptor {
    WindowDescriptor(id: w(id), pid: pid, bundleID: "app.\(pid)", frame: frame)
}

/// "代码" on the laptop: windows 1 (app 100), 2 and 3 (app 200). "资料" on the external display:
/// windows 4 (app 300) and 5 (app 400, most recent there). Window 2 has keyboard focus.
private func screens(extra: String = #""dimInactiveWindows": true,"#) throws -> WorkspaceState {
    var state = try Fixtures.threeWorkspaces(extra: extra)
    _ = state.noteFocusedDisplay(1)
    _ = state.assignNewWindow(window(1, pid: 100), now: Fixtures.t0)
    _ = state.assignNewWindow(window(3, pid: 200), now: Fixtures.t0)
    _ = state.assignNewWindow(window(2, pid: 200), now: Fixtures.t0)
    _ = state.noteFocusedDisplay(2)
    let external = CGRect(x: 2000, y: 100, width: 600, height: 400)
    _ = state.assignNewWindow(window(4, pid: 300, frame: external), now: Fixtures.t0)
    _ = state.assignNewWindow(window(5, pid: 400, frame: external), now: Fixtures.t0)
    _ = state.noteFocus(w(5), now: Fixtures.t0)
    _ = state.noteFocus(w(2), now: Fixtures.t0)
    return state
}

@Suite("Dimming other apps")
struct DimmingTests {
    @Test func otherAppsAreDimmedOnEveryDisplay() throws {
        let state = try screens()
        // Focused display: app 200's active window stays bright. External: app 400 stays bright.
        #expect(state.windowsToDim() == [w(1), w(4)])
    }

    @Test func hiddenAndMinimizedWindowsAreNotDimmed() throws {
        var state = try screens()
        state.setMinimized(w(1), true)
        _ = state.perform(.moveWindow(state.workspaces[1].id), now: Fixtures.t0)
        #expect(state.windowsToDim() == [w(4)])
    }

    @Test func nothingIsDimmedWithoutAFocusedWindow() throws {
        var state = try Fixtures.threeWorkspaces(extra: #""dimInactiveWindows": true,"#)
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 100), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 200), now: Fixtures.t0)
        #expect(state.focusedWindow == nil)
        #expect(state.windowsToDim().isEmpty)
    }

    @Test func dimmingIsOffByDefaultAndCanBeTuned() throws {
        #expect(try screens(extra: "").windowsToDim().isEmpty)
        #expect(try screens(extra: #""dimInactiveWindows": false,"#).windowsToDim().isEmpty)
        let config = try ConfigLoader.resolve(data: Data(#"{ "dimAmount": 2 }"#.utf8)).config
        #expect(config.dim == DimSettings(enabled: false, amount: 0.8))
        #expect(try ConfigLoader.resolve(data: Data("{}".utf8)).config.dim == DimSettings(enabled: false, amount: 0.18))
    }

    @Test func suspendedFocusedWindowNeverDimsRemainingWindows() throws {
        var hiddenState = try screens()
        hiddenState.setAppHidden(pid: 200, true)
        #expect(hiddenState.focusedWindow == w(2))
        #expect(hiddenState.windowsToDim().isEmpty)

        var minimizedState = try screens()
        // Clear focus via minimize, or check explicit windowsToDim(focusedWindow:) with a minimized window.
        let win2 = w(2)
        minimizedState.setMinimized(win2, true)
        #expect(minimizedState.windowsToDim(focusedWindow: win2).isEmpty)

        var fullscreenState = try screens()
        fullscreenState.setFullscreen(w(2), true)
        #expect(fullscreenState.windowsToDim().isEmpty)
    }

    @Test func explicitFocusParameterControlsDimming() throws {
        let state = try screens()
        #expect(state.windowsToDim(focusedWindow: nil).isEmpty)
        #expect(state.windowsToDim(focusedWindow: WindowID(9999)).isEmpty)
        // Focusing window 1 (app 100) dims windows 2 and 3 (app 200) on laptop and 4 on external.
        #expect(state.windowsToDim(focusedWindow: w(1)) == [w(2), w(3), w(4)])
    }

    @Test func inactiveWorkspaceFocusDimsNothing() throws {
        var state = try screens()
        _ = state.perform(.moveWindow(state.workspaces[1].id), now: Fixtures.t0)
        // Window 2 moved to workspace 2 (inactive); pass w(2) explicitly as focus.
        #expect(state.windowsToDim(focusedWindow: w(2)).isEmpty)
    }

    @Test func restoreFocusPreservesValidFocusAndClearsInvisibleOrNil() throws {
        var state = try screens()
        var rebuilt = try screens()
        rebuilt.restoreFocus(window: w(1), display: 1)
        #expect(rebuilt.focusedWindow == w(1))
        #expect(rebuilt.focusedDisplay == 1)

        rebuilt.restoreFocus(window: nil, display: 2)
        #expect(rebuilt.focusedWindow == nil)
        #expect(rebuilt.focusedDisplay == 2)

        state.setMinimized(w(1), true)
        state.restoreFocus(window: w(1), display: 1)
        #expect(state.focusedWindow == nil)
    }
}
