import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

/// End-to-end stack layout: a workspace in stack layout on the main display lays out real windows
/// of separate helper processes, shown or parked the way the coordinator does it. Every window has to end up
/// where the model says: the front card filling the window area, the cards behind it parked.
@MainActor
@Suite("End to end: stack layout", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["BETTERSTAGE_E2E"] == "1", "set BETTERSTAGE_E2E=1 to run"))
final class StackE2ETests {
    struct Card {
        let host: WindowHost
        let window: HostedWindow

        var id: WindowID { window.id }
        var frame: CGRect? { window.frame }
    }

    let supervisor = PlacementSupervisor(placer: WindowPlacer())
    let events = SupervisorEvents()
    var state: WorkspaceState
    let main: DisplayInfo
    var windows: [Card] = []

    init() throws {
        try #require(AXIsProcessTrusted(), "the process running the tests needs Accessibility permission")
        let config = try ConfigLoader.resolve(data: Data(#"{ "layout": { "default": "deck" }, "workspaces": [ {} ] }"#.utf8)).config
        let displays = Displays.current()
        guard let main = displays.first(where: { $0.isMain }) else { throw E2EFailure(description: "no main display") }
        self.main = main
        state = WorkspaceState(config: config, displays: displays)
        _ = state.noteFocusedDisplay(main.id)
        supervisor.displays = { NSScreen.screens.map { ScreenSpace.toAX($0.frame) } }
        supervisor.onRefusal = { [events] id, size in events.refusals.append((id, size, Date())) }
        supervisor.onSettled = { [events] in events.settled += 1 }
    }

    /// Opens windows one after another, each focused, as the user would.
    private func open(_ count: Int) async throws {
        let area = try #require(state.availableFrame(for: main.id))
        for n in 1...count {
            let frame = CGRect(x: area.minX + CGFloat(n) * 40, y: area.minY + 40, width: 500, height: 300)
            let host = try WindowHost()
            let window = try await host.open("card\(n)", frame)
            windows.append(Card(host: host, window: window))
            _ = state.assignNewWindow(WindowDescriptor(id: window.id, pid: host.pid, bundleID: nil, frame: frame), now: Date())
            _ = state.noteFocus(window.id, now: Date())
        }
    }

    /// What `Coordinator.reconcileWindows` asks for: shown at the placed frame, or parked.
    private func target(of id: WindowID) -> PlacementSupervisor.Target {
        let frame = state.placedFrame(of: id)!
        if state.isVisible(id) { return .shown(frame) }
        return .parked(ParkingGeometry.parkedOrigin(windowSize: frame.size, display: main.frame,
                                                    allDisplays: state.displays.map(\.frame)))
    }

    private func inPlace(_ window: Card) -> Bool {
        guard let frame = window.frame else { return false }
        switch target(of: window.id) {
        case .shown(let cell): return PlacementCheck.matches(frame, cell)
        case .parked: return ParkingGeometry.looksParked(frame, displays: supervisor.displays())
        }
    }

    /// Places everything, waits until every window is where the model says, and checks it stays there.
    private func reconcileAndSettle(focus: Card? = nil) async throws {
        supervisor.apply(windows.map {
            .init(id: $0.id, pid: $0.host.pid, element: $0.window.element, target: target(of: $0.id), followup: .check)
        }, focus: focus.map { .init(app: $0.host.app, window: $0.window.element) })
        try await until(8) { windows.allSatisfy(inPlace) && windows.allSatisfy { !supervisor.isPlacing($0.id) } }
        try await Task.sleep(for: .milliseconds(600))
        for window in windows {
            #expect(inPlace(window), "\(window.id) at \(String(describing: window.frame)), wanted \(target(of: window.id))")
        }
        #expect(events.refusals.isEmpty)
    }

    @Test func onlyTheFrontCardIsShownAndFlippingSwapsItWithTheNext() async throws {
        try await open(3)
        try await reconcileAndSettle()
        #expect(windows.map { state.isVisible($0.id) } == [false, false, true])
        // The front card leaves room for the band where the two cards behind it peek out.
        let front = try #require(state.placedFrame(of: windows[2].id))
        let workspace = try #require(state.windows[windows[2].id]?.workspace)
        let band = try #require(state.deckBand(of: workspace))
        #expect(band.height == 2 * WindowStack.peekHeight)
        #expect(front.minY > band.maxY)
        #expect(windows[2].frame.map { PlacementCheck.matches($0, front) } == true)

        _ = state.perform(.focus(.up), now: Date())
        try await reconcileAndSettle()
        #expect(windows.map { state.isVisible($0.id) } == [false, true, false])

        _ = state.perform(.focus(.down), now: Date())
        try await reconcileAndSettle()
        #expect(windows.map { state.isVisible($0.id) } == [false, false, true])
    }

    @Test func deckAppCommandsFocusTheFrontWindowOfTheChosenProcess() async throws {
        try await open(3)
        for (command, index) in [(Command.nextDeckApp, 1), (.nextDeckApp, 0), (.previousDeckApp, 1)] {
            let expected = windows[index]
            let transition = state.perform(command, now: Date())
            try #require(transition.focusWindow == expected.id)
            try await reconcileAndSettle(focus: expected)
            try await until {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == expected.host.pid &&
                    expected.host.app.element(kAXFocusedWindowAttribute).map { CFEqual($0, expected.window.element) } == true
            }
        }
    }

    @Test func twoDocumentsOfOneAppAutoTileInBSPAndTradeFocusInStack() async throws {
        _ = state.setLayout(.bsp)
        try await open(2)
        let document = windows[0], neighbor = windows[1]
        let pane = try #require(state.placedFrame(of: document.id))
        let other = try await document.host.open("second-document", pane)
        let sibling = Card(host: document.host, window: other)
        windows.append(sibling)
        _ = state.assignNewWindow(.init(id: sibling.id, pid: document.host.pid, bundleID: nil, frame: pane), now: Date())

        // In BSP layout, both documents of the same process auto-tile into distinct visible cells.
        try await reconcileAndSettle(focus: sibling)
        let docFrame = try #require(state.placedFrame(of: document.id))
        let sibFrame = try #require(state.placedFrame(of: sibling.id))
        let neiFrame = try #require(state.placedFrame(of: neighbor.id))
        #expect(state.isVisible(document.id) && state.isVisible(sibling.id) && state.isVisible(neighbor.id))
        #expect(docFrame != sibFrame && !docFrame.intersects(sibFrame))
        #expect(document.frame.map { PlacementCheck.matches($0, docFrame) } == true)
        #expect(sibling.frame.map { PlacementCheck.matches($0, sibFrame) } == true)
        #expect(neighbor.frame.map { PlacementCheck.matches($0, neiFrame) } == true)

        // Switching to stack layout gives the process one shared deck card where documents trade focus.
        _ = state.setLayout(.stack)
        let deckFrame = try #require(state.placedFrame(of: sibling.id))
        for (selected, parked) in [(document, sibling), (sibling, document)] {
            let request = state.focusWindow(selected.id)
            #expect(request.focusWindow == selected.id)
            try await reconcileAndSettle(focus: selected)
            #expect(selected.frame.map { PlacementCheck.matches($0, deckFrame) } == true)
            #expect(!state.isVisible(parked.id))
            try await until {
                selected.host.app.element(kAXFocusedWindowAttribute).map { CFEqual($0, selected.window.element) } == true
            }
        }
    }

    @Test func closingTheFrontCardShowsTheNextOneFullSize() async throws {
        try await open(2)
        try await reconcileAndSettle()
        _ = state.removeWindow(windows[1].id, now: Date())
        try await windows[1].host.send("close card2", reply: "closed card2")
        windows.removeLast()
        try await reconcileAndSettle()
        #expect(windows[0].frame.map { PlacementCheck.matches($0, state.availableFrame(for: main.id)!) } == true)
    }
}
