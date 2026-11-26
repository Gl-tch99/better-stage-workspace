import AppKit
import Combine
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
struct WorkspaceSurfaceTests {
    @Test func overviewKeepsTheSelectionVisibleAtEverySize() {
        for width in [1024, 1440, 2560] {
            let size = CGSize(width: width, height: 800)
            for count in [1, 5, 7, 26, 100] {
                for selected in 0..<count {
                    let metrics = OverviewView.Metrics(size: size, count: count, selected: selected)
                    #expect(metrics.page.contains(selected))
                    #expect(metrics.cardWidth >= 146)
                    #expect(metrics.centerX(metrics.page.lowerBound) - metrics.cardWidth / 2 >= 0)
                    #expect(metrics.centerX(metrics.page.upperBound - 1) + metrics.cardWidth / 2 <= size.width)
                }
            }
        }
    }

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

    @Test func shelfDropsLandOnTheVisiblePage() throws {
        let stage = StageModel()
        stage.cards = (1...26).map { index in
            WorkspaceCard(id: WorkspaceID(index), index: index, label: String(index), isNamed: false,
                          color: .default(forIndex: index), layout: .bsp, slots: [])
        }
        let controller = ShelfController(model: stage)
        defer { controller.close() }
        let band = CGRect(x: 80, y: 30, width: 1024, height: 104)
        controller.layout(band: band, count: stage.cards.count, pinned: false)
        controller.shelf.visible = true
        controller.shelf.mode = .drop
        let layout = controller.shelf.layout
        #expect(layout.glassSize.width <= band.width)
        let first = try #require(controller.thumbFrame(of: stage.cards[0].id, in: stage.cards))
        let center = CGPoint(x: first.midX, y: first.midY)
        let next = CGPoint(x: controller.frame.maxX - ShelfLayout.margin - ShelfLayout.padding - ShelfLayout.arrowWidth / 2, y: center.y)
        let previous = CGPoint(x: controller.frame.midX * 2 - next.x, y: center.y)
        #expect(controller.workspace(at: center, in: stage.cards) == stage.cards[0].id)
        #expect(controller.workspace(at: next, in: stage.cards) == nil)
        #expect(controller.workspace(at: next, in: stage.cards) == nil)
        #expect(controller.shelf.page == 1)
        #expect(controller.thumbFrame(of: stage.cards[0].id, in: stage.cards) == nil)
        #expect(controller.thumbFrame(of: stage.cards[layout.capacity].id, in: stage.cards) == first)
        #expect(controller.workspace(at: center, in: stage.cards) == stage.cards[layout.capacity].id)
        #expect(controller.workspace(at: previous, in: stage.cards) == nil)
        #expect(controller.shelf.page == 0)
    }
}
