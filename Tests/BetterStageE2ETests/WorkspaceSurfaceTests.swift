import AppKit
import Combine
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
struct WorkspaceSurfaceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERSTAGE_E2E"] == "1"))
    func popoverTracksContentWhenSwitchingWorkspaces() async throws {
        let model = StageModel()
        let menu = MenuBarController(model: model)
        var shown: NSPopover?
        let token = NotificationCenter.default.publisher(for: NSPopover.willShowNotification).sink { note in
            if let popover = note.object as? NSPopover, popover.delegate === menu { shown = popover }
        }
        defer { token.cancel(); shown?.close() }
        model.cards = ["coding", "browse"].enumerated().map { i, name in
            WorkspaceCard(id: WorkspaceID(i + 1), index: i + 1, label: name, isNamed: true,
                          color: .default(forIndex: i + 1), layout: .bsp, slots: [])
        }
        func select(_ card: WorkspaceCard) {
            model.activeID = card.id
            menu.update(model.cards.map { .init(color: $0.color, isActive: $0.id == card.id, isEmpty: true) },
                        label: card.label, layout: card.layout)
        }
        menu.panel.currentLayout = .bsp
        select(model.cards[0])
        let deadline = ContinuousClock.now + .seconds(3)
        while shown == nil, ContinuousClock.now < deadline {
            menu.showPanel()
            try await Task.sleep(for: .milliseconds(20))
        }
        let popover = try #require(shown)
        let host = try #require(popover.contentViewController)
        func checkSize(tallerThan minimum: CGFloat) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                let size = popover.contentSize
                if size == host.preferredContentSize, size.height > minimum, host.view.bounds.size == size { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("Popover size \(popover.contentSize) and host bounds \(host.view.bounds) must fit the panel")
        }
        try await checkSize(tallerThan: 0)
        let originalHeight = popover.contentSize.height
        select(model.cards[1])
        menu.panel.canFan = true
        try await checkSize(tallerThan: originalHeight)
    }
}
