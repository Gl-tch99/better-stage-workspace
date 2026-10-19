import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BetterStage
import WorkspaceCore

/// End-to-end: a window Better Stage does not manage (the helper is an accessory app) opens over
/// the pinned shelf. The shelf has to step behind it so it can be clicked, and come back on top
/// once it is gone.
@MainActor
@Suite("End to end: windows over the pinned shelf", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["BETTERSTAGE_E2E"] == "1", "set BETTERSTAGE_E2E=1 to run"))
struct ShelfCoverE2ETests {
    let host: WindowHost
    let shelf: ShelfController
    let band: CGRect
    /// The helper's windows: the user's own windows may lie over the shelf too.
    let ours = Box<Set<UInt32>>([])

    init() throws {
        try #require(AXIsProcessTrusted(), "the process running the tests needs Accessibility permission")
        host = try WindowHost()
        shelf = ShelfController(model: StageModel(hub: PreviewHub()))
        shelf.stepsBehindCovers = true
        shelf.windowsOnScreen = { [ours] in ScreenWindows.onScreen().filter { ours.value.contains($0.id) } }
        let visible = ScreenSpace.toAX(try #require(NSScreen.screens.first).visibleFrame)
        band = StageGeometry.shelfFrame(visibleFrame: visible, settings: StageSettings(shelfPinned: true))
    }

    /// Whether the shelf panel is in front of the window, from the window server's order.
    private func shelfInFront(of window: HostedWindow) -> Bool? {
        let order = ScreenWindows.onScreen().map(\.id)
        guard let shelfIndex = order.firstIndex(of: UInt32(shelf.windowNumber)),
              let windowIndex = order.firstIndex(of: window.id.rawValue) else { return nil }
        return shelfIndex < windowIndex
    }

    /// Checks for covers, as the shelf's timer does, until the condition holds. On the main
    /// thread: `until` runs its condition elsewhere, and window levels are AppKit's.
    private func checkCovers(until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while true {
            shelf.updateCover()
            if condition() { return }
            guard Date() < deadline else { throw E2EFailure(description: "timed out after 5 s") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func theShelfStepsBehindAWindowOverItAndComesBack() async throws {
        defer { shelf.close() }
        shelf.layout(band: band, count: 3, aspect: 1.6, pinned: true)

        let below = CGRect(x: band.minX + 40, y: band.maxY + 40, width: 500, height: 300)
        let window = try await host.open("dialog", below)
        ours.value.insert(window.id.rawValue)
        try await until { shelfInFront(of: window) != nil }
        shelf.updateCover()
        #expect(shelfInFront(of: window) == true, "a window below the shelf leaves it on top")

        // The app moves its window up over the shelf.
        let over = CGRect(x: band.midX - 250, y: band.minY + 20, width: 500, height: 300)
        try await host.send("frame dialog \(Int(over.minX)) \(Int(over.minY)) \(Int(over.width)) \(Int(over.height))",
                            reply: "framed dialog")
        try await checkCovers { shelfInFront(of: window) == false }

        // Pointing at the menu bar marks still brings the shelf forward.
        shelf.show(.browse)
        try await until { shelfInFront(of: window) == true }
        shelf.hide()
        try await until { shelfInFront(of: window) == false }

        try await host.send("close dialog", reply: "closed dialog")
        let other = try await host.open("other", below)
        ours.value.insert(other.id.rawValue)
        try await checkCovers { shelfInFront(of: other) == true }
    }
}

final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
