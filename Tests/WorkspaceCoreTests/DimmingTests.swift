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
private func screens(extra: String = "") throws -> WorkspaceState {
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
        // Focused display: app 200 stays bright, both of its windows. External: app 400 stays bright.
        #expect(state.windowsToDim() == [w(1), w(4)])
    }

    @Test func hiddenAndMinimizedWindowsAreNotDimmed() throws {
        var state = try screens()
        state.setMinimized(w(1), true)
        _ = state.perform(.moveWindow(state.workspaces[1].id), now: Fixtures.t0)
        #expect(state.windowsToDim() == [w(4)])
    }

    @Test func nothingIsDimmedWithoutAFocusedWindow() throws {
        var state = try Fixtures.threeWorkspaces()
        _ = state.noteFocusedDisplay(1)
        _ = state.assignNewWindow(window(1, pid: 100), now: Fixtures.t0)
        _ = state.assignNewWindow(window(2, pid: 200), now: Fixtures.t0)
        #expect(state.focusedWindow == nil)
        #expect(state.windowsToDim().isEmpty)
    }

    @Test func dimmingCanBeTurnedOffAndTuned() throws {
        #expect(try screens(extra: #""dimInactiveWindows": false,"#).windowsToDim().isEmpty)
        let config = try ConfigLoader.resolve(data: Data(#"{ "dimAmount": 2 }"#.utf8)).config
        #expect(config.dim == DimSettings(enabled: true, amount: 0.8))
        #expect(try ConfigLoader.resolve(data: Data("{}".utf8)).config.dim == DimSettings(enabled: true, amount: 0.25))
    }

    @Test func theSwitchIsWrittenBackInPlace() throws {
        let text = """
        {
          "dimInactiveWindows": true,
          "theme": "dark"
        }
        """
        let off = try #require(ConfigEditor.setting(dimInactiveWindows: false, in: text))
        #expect(off == text.replacingOccurrences(of: "true", with: "false"))
        let added = try #require(ConfigEditor.setting(dimInactiveWindows: false, in: #"{ "theme": "dark" }"#))
        #expect(try !ConfigLoader.resolve(data: Data(added.utf8)).config.dim.enabled)
    }
}
