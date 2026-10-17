import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private func w(_ n: UInt32) -> WindowID { WindowID(n) }

/// "代码" active on the laptop with windows 1 and 2; unnamed "2" (inactive) with windows 3 and 4.
private func twoWorkspaces(livePreview: Bool) throws -> WorkspaceState {
    var state = try Fixtures.threeWorkspaces(extra: #""shelf": { "livePreview": \#(livePreview) },"#)
    _ = state.noteFocusedDisplay(1)
    for id in [UInt32(1), 2] {
        _ = state.assignNewWindow(WindowDescriptor(id: w(id), pid: 1, bundleID: nil, frame: CGRect(x: 400, y: 100, width: 600, height: 400)), now: Fixtures.t0)
    }
    let second = state.workspaces[1].id
    _ = state.switchTo(second, now: Fixtures.t0)
    for id in [UInt32(3), 4] {
        _ = state.assignNewWindow(WindowDescriptor(id: w(id), pid: 1, bundleID: nil, frame: CGRect(x: 400, y: 100, width: 600, height: 400)), now: Fixtures.t0)
    }
    _ = state.switchTo(state.id("代码"), now: Fixtures.t0)
    return state
}

@Suite("Preview capture plan")
struct PreviewPlanTests {
    @Test func withNothingShownOnlyOutdatedWindowsOffScreenGetAStill() throws {
        let state = try twoWorkspaces(livePreview: true)
        let plan = PreviewPlan.make(for: state, showing: [], current: [w(3)])
        #expect(plan.live.isEmpty)
        // Windows 1 and 2 are on screen: not captured, whatever their preview.
        #expect(plan.still == [w(4)])
    }

    @Test func shownWorkspacesStreamTheOneOnScreenIncluded() throws {
        let state = try twoWorkspaces(livePreview: true)
        let plan = PreviewPlan.make(for: state, showing: Set(state.workspaces.map(\.id)), current: [w(1), w(3)])
        #expect(plan.live == [w(1), w(2), w(3), w(4)])
        #expect(plan.still.isEmpty)
    }

    @Test func withoutLivePreviewShownWorkspacesOnlyRefreshOutdatedPreviews() throws {
        let state = try twoWorkspaces(livePreview: false)
        let plan = PreviewPlan.make(for: state, showing: Set(state.workspaces.map(\.id)), current: [w(1), w(3)])
        #expect(plan.live.isEmpty)
        #expect(plan.still == [w(2), w(4)])
    }

    @Test func minimizedWindowsAreNotCaptured() throws {
        var state = try twoWorkspaces(livePreview: true)
        state.setMinimized(w(3), true)
        let plan = PreviewPlan.make(for: state, showing: [state.workspaces[1].id], current: [])
        #expect(plan.live == [w(4)])
        #expect(plan.still.isEmpty)
    }

    @Test func cardsBehindTheFrontOfADeckCountAsOffScreen() throws {
        var state = try twoWorkspaces(livePreview: true)
        _ = state.perform(.setLayout(.stack), now: Fixtures.t0)
        let front = try #require(state.deck(of: state.id("代码")).first)
        let plan = PreviewPlan.make(for: state, showing: [], current: [])
        #expect(!plan.still.contains(front))
        #expect(plan.still.isSuperset(of: Set(state.deck(of: state.id("代码")).dropFirst())))
    }

    @Test func livePreviewIsReadFromTheShelfSettings() throws {
        #expect(try Fixtures.threeWorkspaces().stage.livePreview)
        #expect(try !twoWorkspaces(livePreview: false).stage.livePreview)
    }
}
