import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

/// End-to-end placement: real windows of the helper app in Tests/E2EWindowHost, placed by the
/// placement supervisor through Accessibility. The windows briefly appear on the main display.
/// Opt-in, since they need Accessibility permission: `scripts/e2e.sh` or `BETTERSTAGE_E2E=1 swift test`.
@MainActor
@Suite("End to end: placing real windows", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["BETTERSTAGE_E2E"] == "1", "set BETTERSTAGE_E2E=1 to run"))
struct PlacementE2ETests {
    let host: WindowHost
    let supervisor = PlacementSupervisor(placer: WindowPlacer())
    let events = SupervisorEvents()
    /// Cells inside the main display's visible area, clear of a left sidebar.
    let cell: CGRect
    let otherCell: CGRect
    let start: CGRect

    init() throws {
        try #require(AXIsProcessTrusted(), "the process running the tests needs Accessibility permission")
        host = try WindowHost()
        let visible = ScreenSpace.toAX(try #require(NSScreen.screens.first).visibleFrame)
        cell = CGRect(x: visible.minX + 420, y: visible.minY + 80, width: 600, height: 400)
        otherCell = CGRect(x: visible.minX + 480, y: visible.minY + 140, width: 520, height: 360)
        start = CGRect(x: visible.minX + 360, y: visible.minY + 200, width: 500, height: 300)
        supervisor.displays = { NSScreen.screens.map { ScreenSpace.toAX($0.frame) } }
        supervisor.onRefusal = { [events] id, size in events.refusals.append((id, size, Date())) }
        supervisor.onSettled = { [events] in events.settled += 1 }
    }

    private func request(_ window: HostedWindow, _ target: PlacementSupervisor.Target) -> PlacementSupervisor.Request {
        .init(id: window.id, pid: host.pid, element: window.element, target: target, followup: .check)
    }

    /// Places and waits for the check to come to an end.
    private func place(_ window: HostedWindow, _ target: PlacementSupervisor.Target) async throws {
        let settled = events.settled
        supervisor.apply([request(window, target)], focus: nil)
        try await until { events.settled > settled || !events.refusals.isEmpty }
    }

    @Test func aWindowLandsInItsCell() async throws {
        let window = try await host.open("plain", start)
        try await place(window, .shown(cell))
        #expect(window.frame.map { PlacementCheck.matches($0, cell) } == true)
        #expect(events.refusals.isEmpty)
        #expect(supervisor.frame(of: window.id) == cell)
    }

    @Test func anAppPuttingItsWindowBackBeforeTheCheckIsPlacedAgain() async throws {
        // Restores its own frame 30 ms after being moved, before the first check reads it.
        let window = try await host.open("bounce", start, "bounce=0.03")
        try await place(window, .shown(cell))
        #expect(host.log.contains("bounced bounce"))
        #expect(window.frame.map { PlacementCheck.matches($0, cell) } == true)
        #expect(events.refusals.isEmpty)
    }

    @Test func anAppPuttingItsWindowBackLaterIsCorrected() async throws {
        let window = try await host.open("late", start, "bounce=0.4")
        try await place(window, .shown(cell))
        try await until { host.log.contains("bounced late") }
        // What the coordinator does when the app reports the move.
        let moved = try #require(window.frame)
        #expect(!PlacementCheck.matches(moved, cell))
        let settled = events.settled
        supervisor.windowMoved(request(window, .shown(cell)), to: moved)
        try await until { events.settled > settled }
        #expect(window.frame.map { PlacementCheck.matches($0, cell) } == true)
    }

    @Test func aMinimumSizeLargerThanTheCellIsReportedOnceTheAppInsists() async throws {
        let window = try await host.open("min", start, "min=900,500")
        let placed = Date()
        supervisor.apply([request(window, .shown(cell))], focus: nil)
        try await until { !events.refusals.isEmpty }
        let refusal = try #require(events.refusals.first)
        #expect(refusal.0 == window.id)
        #expect(refusal.1 == CGSize(width: 900, height: 500))
        #expect(refusal.2.timeIntervalSince(placed) >= PlacementCheck.insistence)
        // Left at the size the app keeps, not fought over: the same layout does not place it again.
        let kept = try #require(window.frame)
        #expect(kept.size == refusal.1)
        #expect(supervisor.frame(of: window.id).map { PlacementCheck.matches($0, kept) } == true)
        let changes = host.log.filter { $0.hasPrefix("changed min") }.count
        supervisor.apply([request(window, .shown(cell))], focus: nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(host.log.filter { $0.hasPrefix("changed min") }.count == changes)
    }

    @Test func aCharacterGridInsideTheCellIsAccepted() async throws {
        let window = try await host.open("grid", start, "snap=37")
        try await place(window, .shown(cell))
        let snapped = CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: 370)
        #expect(window.frame.map { PlacementCheck.matches($0, snapped) } == true)
        #expect(supervisor.frame(of: window.id).map { PlacementCheck.matches($0, snapped) } == true)
        #expect(events.refusals.isEmpty)
        // Accepted means left alone: applying the same layout again does not place it.
        let changes = host.log.filter { $0.hasPrefix("changed grid") }.count
        supervisor.apply([request(window, .shown(cell))], focus: nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(host.log.filter { $0.hasPrefix("changed grid") }.count == changes)
    }

    @Test func aHungAppIsWaitedForInsteadOfFloated() async throws {
        // Blocks its main thread for 1.5 s on the first change: AX requests time out meanwhile.
        let window = try await host.open("busy", start, "busy=1.5")
        try await place(window, .shown(cell))
        #expect(window.frame.map { PlacementCheck.matches($0, cell) } == true)
        #expect(events.refusals.isEmpty)
    }

    @Test func onlyTheNewestOfQuickSuccessivePlacementsRuns() async throws {
        let busy = try await host.open("hang", start, "busy=1.2")
        let window = try await host.open("quick", start.offsetBy(dx: 30, dy: 30))
        // The hung app holds the placer queue; meanwhile three targets follow each other.
        supervisor.apply([request(busy, .shown(otherCell))], focus: nil)
        let first = cell.offsetBy(dx: -40, dy: 0), second = cell.offsetBy(dx: -20, dy: 0)
        for target in [first, second, cell] {
            supervisor.apply([request(window, .shown(target))], focus: nil)
        }
        try await until(8) { window.frame.map { PlacementCheck.matches($0, cell) } == true && !supervisor.isPlacing(window.id) }
        try await Task.sleep(for: .milliseconds(300))
        let visited = host.log.filter { $0.hasPrefix("changed quick ") }.map { $0.dropFirst("changed quick ".count) }
        for skipped in [first, second] {
            #expect(!visited.contains { $0 == "\(Int(skipped.minX)) \(Int(skipped.minY)) \(Int(skipped.width)) \(Int(skipped.height))" })
        }
        #expect(events.refusals.isEmpty)
    }

    @Test func aParkedWindowStaysParked() async throws {
        let window = try await host.open("parked", start)
        let main = ScreenSpace.toAX(try #require(NSScreen.screens.first).frame)
        let displays = supervisor.displays()
        try await place(window, .parked(CGPoint(x: main.maxX - 1, y: main.maxY - 1)))
        #expect(window.frame.map { ParkingGeometry.looksParked($0, displays: displays) } == true)
        // The app brings it back on screen by itself; the coordinator reports that move.
        try await host.send("frame parked \(Int(start.minX)) \(Int(start.minY)) \(Int(start.width)) \(Int(start.height))", reply: "framed parked")
        let back = try #require(window.frame)
        let settled = events.settled
        supervisor.windowMoved(request(window, .parked(CGPoint(x: main.maxX - 1, y: main.maxY - 1))), to: back)
        try await until { events.settled > settled }
        #expect(window.frame.map { ParkingGeometry.looksParked($0, displays: displays) } == true)
    }

    @Test func aWindowThatKeepsMovingIsCorrectedOnlyWithinTheBudget() async throws {
        let window = try await host.open("restless", start)
        try await place(window, .shown(cell))
        var last = CGRect.zero
        for step in 1...(CorrectionBudget.limit + 1) {
            last = cell.offsetBy(dx: CGFloat(step) * 25, dy: CGFloat(step) * 15)
            try await host.send("frame restless \(Int(last.minX)) \(Int(last.minY)) \(Int(last.width)) \(Int(last.height))",
                                reply: "framed restless")
            let settled = events.settled
            supervisor.windowMoved(request(window, .shown(cell)), to: try #require(window.frame))
            try await until { events.settled > settled }
        }
        // The last move was left alone, and is known as where the window is.
        #expect(window.frame.map { PlacementCheck.matches($0, last) } == true)
        #expect(supervisor.frame(of: window.id).map { PlacementCheck.matches($0, last) } == true)
    }

    @Test func enhancedAccessibilityIsTurnedBackOnAfterPlacing() async throws {
        let window = try await host.open("enhanced", start)
        host.app.setBool("AXEnhancedUserInterface", true)
        try #require(host.app.bool("AXEnhancedUserInterface") == true)
        try await place(window, .shown(cell))
        #expect(window.frame.map { PlacementCheck.matches($0, cell) } == true)
        #expect(host.app.bool("AXEnhancedUserInterface") == true)
    }

    @Test func extrasMenuBarDetectionMatchesLiveStatusItem() async throws {
        _ = try await host.open("statuscheck", start)
        #expect(SystemClickResolver.hasExtrasMenuBarItem(for: host.pid) == false)
        try await host.send("status on", reply: "status_on")
        try await until(3) { SystemClickResolver.hasExtrasMenuBarItem(for: host.pid) }
        try await host.send("status off", reply: "status_off")
        try await until(3) { !SystemClickResolver.hasExtrasMenuBarItem(for: host.pid) }
    }

    @Test func zoomAndRestoreConvergesCleanlyWithSnapGridWindow() async throws {
        let visible = ScreenSpace.toAX(try #require(NSScreen.screens.first).visibleFrame)
        let screen = ScreenSpace.toAX(try #require(NSScreen.screens.first).frame)
        let area = StageGeometry.availableFrame(visibleFrame: visible, settings: .init())
        let halfW = (area.width - 8) / 2
        let c1 = CGRect(x: area.minX, y: area.minY, width: halfW, height: area.height)
        let c2 = CGRect(x: area.minX + halfW + 8, y: area.minY, width: halfW, height: area.height)

        let w1 = try await host.open("zoomsnap", start, "snap=24")
        let w2 = try await host.open("zoompeer", start)
        try await place(w1, .shown(c1))
        try await place(w2, .shown(c2))

        // Pick a safe bottom corner that avoids a side Dock and does not overlap other displays.
        let allDisplays = supervisor.displays()
        let otherDisplays = allDisplays.filter { $0 != screen }
        let bottomRight = CGPoint(x: screen.maxX - 1, y: screen.maxY - 1)
        let bottomLeft = CGPoint(x: screen.minX - c2.width + 1, y: screen.maxY - 1)
        let hasRightDock = screen.maxX - visible.maxX > 1
        let candidates: [CGPoint] = hasRightDock ? [bottomLeft, bottomRight] : [bottomRight, bottomLeft]
        let parked = candidates.first { origin in
            let rect = CGRect(origin: origin, size: c2.size)
            let overlapsOther = otherDisplays.contains { d in let i = d.intersection(rect); return !i.isNull && i.width > 0 && i.height > 0 }
            return !overlapsOther && ParkingGeometry.looksParked(rect, displays: allDisplays)
        } ?? ParkingGeometry.parkedOrigin(windowSize: c2.size, display: screen, allDisplays: allDisplays)

        let expectedZoomH = max(24, (area.height / 24).rounded(.down) * 24)
        let expectedZoomW1 = CGRect(x: area.minX, y: area.minY, width: area.width, height: expectedZoomH)
        let expectedRestoreH = max(24, (c1.height / 24).rounded(.down) * 24)
        let expectedRestoreW1 = CGRect(x: c1.minX, y: c1.minY, width: c1.width, height: expectedRestoreH)

        supervisor.apply([
            request(w1, .shown(area)),
            request(w2, .parked(parked)),
        ], focus: nil)
        try await until {
            (!supervisor.isPlacing(w1.id) && !supervisor.isChecking(w1.id)
             && !supervisor.isPlacing(w2.id) && !supervisor.isChecking(w2.id))
            || !events.refusals.isEmpty
        }
        #expect(events.refusals.isEmpty)
        #expect(w2.frame.map { ParkingGeometry.looksParked($0, displays: allDisplays) } == true)
        #expect(w1.frame.map { PlacementCheck.matches($0, expectedZoomW1) } == true)

        // Unpark peer before shrinking zoomed window back to its BSP cell.
        supervisor.apply([
            request(w2, .shown(c2)),
            request(w1, .shown(c1)),
        ], focus: nil)
        try await until {
            (!supervisor.isPlacing(w1.id) && !supervisor.isChecking(w1.id)
             && !supervisor.isPlacing(w2.id) && !supervisor.isChecking(w2.id))
            || !events.refusals.isEmpty
        }
        #expect(events.refusals.isEmpty)
        #expect(w2.frame.map { PlacementCheck.matches($0, c2) } == true)
        #expect(w1.frame.map { PlacementCheck.matches($0, expectedRestoreW1) } == true)
    }
}

// MARK: Support

@MainActor
final class SupervisorEvents {
    var settled = 0
    var refusals: [(WindowID, CGSize, Date)] = []
}

struct HostedWindow {
    let id: WindowID
    let element: AXUIElement
    var frame: CGRect? { element.frame }
}

struct E2EFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
func until(_ timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw E2EFailure(description: "timed out after \(timeout) s") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// The helper app process: commands in, output lines collected.
@MainActor
final class WindowHost {
    let pid: pid_t
    let app: AXUIElement
    private let process = Process()
    private let input = Pipe()
    private let lines = Lines()

    init() throws {
        let binary = Bundle(for: WindowHost.self).bundleURL.deletingLastPathComponent().appendingPathComponent("E2EWindowHost")
        process.executableURL = binary
        process.standardInput = input
        let output = Pipe()
        process.standardOutput = output
        let lines = lines
        output.fileHandleForReading.readabilityHandler = { handle in lines.append(handle.availableData) }
        try process.run()
        pid = process.processIdentifier
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.75)
    }

    deinit {
        process.terminate()
    }

    var log: [String] { lines.all }

    func send(_ command: String, reply prefix: String) async throws {
        let count = lines.all.count
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
        try await until { lines.all.dropFirst(count).contains { $0.hasPrefix(prefix) } }
    }

    /// Opens a window at `frame` (AX coordinates) and finds its AX element.
    func open(_ tag: String, _ frame: CGRect, _ options: String = "") async throws -> HostedWindow {
        try await until { lines.all.contains { $0.hasPrefix("ready") } }
        let command = "open \(tag) \(Int(frame.minX)) \(Int(frame.minY)) \(Int(frame.width)) \(Int(frame.height)) \(options)"
        try await send(command, reply: "opened \(tag) ")
        let line = try #require(lines.all.first { $0.hasPrefix("opened \(tag) ") })
        let number = try #require(CGWindowID(line.split(separator: " ")[2]))
        var found: AXUIElement?
        try await until {
            found = app.elements(kAXWindowsAttribute).first { WindowIdentity.windowID(of: $0, pid: pid) == number }
            return found != nil
        }
        let element = try #require(found)
        AXUIElementSetMessagingTimeout(element, 0.75)
        return HostedWindow(id: WindowID(number), element: element)
    }
}

/// Output lines of the host, filled in from the pipe's reading thread.
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }

    func append(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(String(decoding: buffer[..<newline], as: UTF8.self))
                buffer.removeSubrange(...newline)
            }
        }
    }
}
