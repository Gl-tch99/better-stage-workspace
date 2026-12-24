import AppKit
import Combine
import SwiftUI
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
struct WorkspaceSurfaceTests {
    @Test func taskbarScopesAppsToTheWorkspaceAndFollowsConfirmedFocus() throws {
        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{},{}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: frame, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let first = state.workspaces[0].id, second = state.workspaces[1].id
        for (number, pid, workspace) in [(1, 21, first), (2, 22, first), (3, 21, first), (4, 21, second)] {
            state.adoptExistingWindow(.init(id: WindowID(UInt32(number)), pid: Int32(pid), bundleID: nil, frame: frame), workspaceHint: workspace)
        }
        func content(_ workspace: WorkspaceID, focus: UInt32?) throws -> WorkspaceSurfaceModel.Content {
            try .init(workspace: #require(state.workspace(workspace)), windows: state.windows,
                      focus: focus.map { WindowID($0) }, appName: { $0 == 21 ? "Terminal" : "Editor" })
        }
        let initial = try content(first, focus: 1)
        #expect(initial.tasks.map(\.name) == ["Editor", "Terminal"])
        #expect(initial.tasks.last?.windows.count == 2)
        #expect(initial.focusedPID == 21)
        _ = state.noteFocus(WindowID(2), now: Date())
        let switched = try content(first, focus: 2)
        #expect(switched.tasks.map(\.id) == initial.tasks.map(\.id))
        #expect(switched.focusedPID == 22)
        #expect(try content(first, focus: 4).focusedPID == nil)
        #expect(try content(first, focus: nil).focusedPID == nil)
        state.setMinimized(WindowID(2), true)
        #expect(try content(first, focus: 2).focusedPID == nil)
        #expect(try content(second, focus: 4).tasks.map(\.id) == [21])
    }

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
    func panelTracksContentWhenSwitchingWorkspaces() async throws {
        let model = StageModel()
        let menu = MenuBarController(model: model)
        defer { menu.closePanel() }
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
        menu.showPanel()
        #expect(menu.isPanelShown)
        func waitForHeight(tallerThan minimum: CGFloat) async throws -> CGFloat {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                let size = menu.panelContentSize
                if size.width >= 384, size.height > minimum { return size.height }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("Panel content size \(menu.panelContentSize) must grow taller than \(minimum)")
            return menu.panelContentSize.height
        }
        let originalHeight = try await waitForHeight(tallerThan: 0)
        select(model.cards[1])
        menu.panel.canFan = true
        let tallerHeight = try await waitForHeight(tallerThan: originalHeight)
        #expect(tallerHeight > originalHeight)
    }

    @Test func shelfDropsLandOnTheVisiblePage() throws {
        let stage = StageModel()
        stage.cards = (1...26).map { index in
            WorkspaceCard(id: WorkspaceID(index), index: index, label: String(index), isNamed: false,
                          color: .default(forIndex: index), layout: .bsp, slots: [])
        }
        let controller = ShelfController(model: stage)
        defer { controller.close() }
        let band = CGRect(x: 80, y: 30, width: 1024, height: StageGeometry.compactShelfHeight + 2)
        controller.layout(band: band, count: stage.cards.count, pinned: false)
        controller.shelf.visible = true
        controller.shelf.mode = .drop
        let layout = controller.shelf.layout
        #expect(layout.glassSize.width <= band.width)
        let first = try #require(controller.thumbFrame(of: stage.cards[0].id, in: stage.cards))
        let center = CGPoint(x: first.midX, y: first.midY)
        let next = CGPoint(x: controller.frame.maxX - ShelfLayout.margin - ShelfLayout.compactPaddingX - ShelfLayout.compactArrowWidth / 2, y: center.y)
        let previous = CGPoint(x: controller.frame.midX * 2 - next.x, y: center.y)
        #expect(controller.workspace(at: center, in: stage.cards) == stage.cards[0].id)
        #expect(controller.workspace(at: next, in: stage.cards) == nil)
        #expect(controller.workspace(at: next, in: stage.cards) == nil)
        #expect(controller.shelf.page == 1)
        #expect(controller.thumbFrame(of: stage.cards[0].id, in: stage.cards) == nil)
        let secondPageFirst = stage.cards[layout.pageRange(for: 1).lowerBound].id
        #expect(controller.thumbFrame(of: secondPageFirst, in: stage.cards) != nil)
        #expect(controller.workspace(at: previous, in: stage.cards) == nil)
        #expect(controller.shelf.page == 0)
    }

    @Test func taskbarTaskStatesAndMultiWindowCyclingWork() throws {
        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: frame, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let wsID = state.workspaces[0].id
        for w in [1, 2, 3] {
            state.adoptExistingWindow(.init(id: WindowID(UInt32(w)), pid: 101, bundleID: nil, frame: frame), workspaceHint: wsID)
        }
        state.adoptExistingWindow(.init(id: WindowID(10), pid: 202, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.setAppHidden(pid: 202, true)
        state.adoptExistingWindow(.init(id: WindowID(20), pid: 303, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.setMinimized(WindowID(20), true)
        state.adoptExistingWindow(.init(id: WindowID(30), pid: 404, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.setFullscreen(WindowID(30), true)

        let content = try WorkspaceSurfaceModel.Content(
            workspace: #require(state.workspace(wsID)),
            windows: state.windows,
            focus: WindowID(1),
            appName: { pid in "App\(pid)" }
        )
        let multi = try #require(content.tasks.first { $0.id == 101 })
        #expect(!multi.isAllSuspended)
        #expect(multi.nextWindow(after: WindowID(1)) == WindowID(2))
        #expect(multi.nextWindow(after: WindowID(2)) == WindowID(3))
        #expect(multi.nextWindow(after: WindowID(3)) == WindowID(1))

        let hidden = try #require(content.tasks.first { $0.id == 202 })
        #expect(hidden.isAppHidden)
        #expect(!hidden.isMinimizedOnly)
        #expect(hidden.preferredWindow == WindowID(10))

        let minOnly = try #require(content.tasks.first { $0.id == 303 })
        #expect(minOnly.isMinimizedOnly)
        #expect(minOnly.preferredWindow == WindowID(20))

        let fsOnly = try #require(content.tasks.first { $0.id == 404 })
        #expect(fsOnly.isFullscreenOnly)
        #expect(fsOnly.preferredWindow == nil)
    }

    @Test func redesignedSurfaceSupportsAllStylesAndAccessibilityIdentifiers() throws {
        let appearance = StageAppearance()
        let controller = WorkspaceSurfaceController(appearance: appearance)
        defer { controller.close() }

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code"},{"name":"Docs"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 30, width: 1440, height: 870)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: visible, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let wsID = state.workspaces[0].id
        state.adoptExistingWindow(.init(id: WindowID(1), pid: 501, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.adoptExistingWindow(.init(id: WindowID(2), pid: 502, bundleID: nil, frame: frame), workspaceHint: wsID)
        let ws = try #require(state.workspace(wsID))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: WindowID(1),
                                                    appName: { $0 == 501 ? "Terminal" : "Safari" })

        func collectIDs(_ view: NSView) -> [String] {
            [view.accessibilityIdentifier()] + view.subviews.flatMap(collectIDs)
        }
        let expectedControls: Set<String> = ["workspace-switcher", "workspace-layout", "workspace-task-501", "workspace-task-502"]
        for (theme, reduceT, contrast) in [
            (Theme.dark, false, false),
            (Theme.light, false, false),
            (Theme.light, false, true),
            (Theme.dark, true, true),
        ] {
            appearance.reduceTransparency = reduceT
            appearance.increaseContrast = contrast
            appearance.apply(theme: theme)
            controller.updateAppearance()
            controller.show(content, visibleFrame: visible, demo: true)
            let controls = Set(collectIDs(controller.taskbarView))
            #expect(expectedControls.isSubset(of: controls), "Taskbar controls must stay attached for \(theme), reduce transparency \(reduceT)")
        }

        let band = StageGeometry.taskbarFrame(visibleFrame: visible)
        let panelFrameAX = ScreenSpace.toAX(controller.taskbarFrame)
        #expect(panelFrameAX.width < band.width)
        #expect(abs(panelFrameAX.midX - band.midX) <= 1)
    }

    @Test func toastFloatsAboveTaskbarWithoutOverlapping() throws {
        let coord = Coordinator(demo: true)
        defer {
            coord.stage.toast.show("", centeredOn: 0, bottom: 0, duration: 0.01)
            coord.tearDownStage()
        }
        let main = try #require(coord.state.mainDisplay)
        let visible = try #require(coord.state.display(main)).visibleFrame
        coord.toast("Moved Terminal to Code", symbol: "arrow.up.forward.app")
        let toastAX = ScreenSpace.toAX(coord.stage.toast.frame)
        let taskbarAX = StageGeometry.taskbarFrame(visibleFrame: visible)
        #expect(toastAX.maxY <= taskbarAX.minY)
        SettingsStore.demo = nil
    }

    @Test func fastFocusUpdateSyncsTaskbarViewContentHighlightCyclingAndMenu() throws {
        // [P1-2]: fastUpdateFocus must update taskbarView.content so highlight, cycling, and menu stay accurate.
        let appearance = StageAppearance()
        let controller = WorkspaceSurfaceController(appearance: appearance)
        defer { controller.close() }

        var selectedIDs: [WindowID] = []
        controller.model.select = { selectedIDs.append($0) }

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let visible = CGRect(x: 0, y: 30, width: 1280, height: 770)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: visible, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let wsID = state.workspaces[0].id
        state.adoptExistingWindow(.init(id: WindowID(1), pid: 101, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.adoptExistingWindow(.init(id: WindowID(2), pid: 202, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.adoptExistingWindow(.init(id: WindowID(3), pid: 202, bundleID: nil, frame: frame), workspaceHint: wsID)

        let ws = try #require(state.workspace(wsID))
        let initial = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: WindowID(1),
                                                    appName: { $0 == 101 ? "Alpha" : "Beta" })
        controller.show(initial, visibleFrame: visible, demo: true)
        #expect(controller.taskbarView.currentContent?.focusedPID == 101)
        let rectB = try #require(controller.taskbarView.pillFrame(for: 202))

        // Natural focus switch to Beta doc 2 (WindowID(2)).
        let ok = controller.fastUpdateFocus(workspace: wsID, focusedPID: 202, focusedWindow: WindowID(2), expectedMemberCount: 3)
        #expect(ok)
        #expect(controller.taskbarView.currentContent?.focusedPID == 202)
        #expect(controller.taskbarView.currentContent?.focusedWindow == WindowID(2))
        #expect(controller.taskbarView.focusIndicatorFrame == rectB)

        // Clicking Beta again must cycle to doc 3 (WindowID(3)), not re-select doc 2.
        controller.taskbarView.performTaskSelect(for: 202)
        #expect(selectedIDs == [WindowID(3)])

        // Context menu on Beta must check WindowID(2).
        let menu = try #require(controller.taskbarView.contextMenu(for: 202))
        let checked = menu.items.enumerated().filter { $0.element.state == .on }.map(\.offset)
        #expect(checked == [0]) // sorted [WindowID(2), WindowID(3)] -> index 0 is doc 2
    }

    @Test func minimizeAndCommitNoneInvalidateCachedSplits() throws {
        // [P2-5]: Minimizing a tiled app's sole window (commit(.none)) must clear cachedSplits.
        let coord = Coordinator(demo: true)
        coord.setUpStage()
        defer {
            coord.tearDownStage()
            SettingsStore.demo = nil
        }
        coord.pointerMoved()
        #expect(coord.cachedSplits?.splits.isEmpty == false)
        // Window 2 is Terminal in Demo Workspace 1 ("Code") with 2 tiled windows.
        coord.trackerWindowMinimized(WindowID(2), minimized: true)
        #expect(coord.cachedSplits == nil)
        coord.pointerMoved()
        #expect(coord.cachedSplits?.splits.isEmpty == true)
    }

    @Test func supervisorSkipsStaleSecondRefusalInSameBatchAfterReflow() throws {
        // [P2-6]: A synchronous reflow inside the first onRefusal must cancel stale later refusals in the batch.
        let supervisor = PlacementSupervisor(placer: WindowPlacer())
        let el = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let cell1 = CGRect(x: 0, y: 0, width: 200, height: 400)
        let cell2 = CGRect(x: 210, y: 0, width: 200, height: 400)
        let req1 = PlacementSupervisor.Request(id: WindowID(1), pid: 101, element: el, target: .shown(cell1), followup: .check)
        let req2 = PlacementSupervisor.Request(id: WindowID(2), pid: 102, element: el, target: .shown(cell2), followup: .check)

        let t1 = supervisor.seedEpisodeForTest(req1)
        let t2 = supervisor.seedEpisodeForTest(req2)
        let tokens = [WindowID(1): t1, WindowID(2): t2]
        let oversized1 = CGRect(x: 0, y: 0, width: 320, height: 400)
        let oversized2 = CGRect(x: 210, y: 0, width: 260, height: 400)

        var refusals: [WindowID] = []
        supervisor.onRefusal = { id, _ in
            refusals.append(id)
            // First callback reflows layout and assigns window 2 a new cell/episode.
            let reflowed1 = CGRect(x: 0, y: 0, width: 320, height: 400)
            let reflowed2 = CGRect(x: 330, y: 0, width: 80, height: 400)
            supervisor.apply([
                .init(id: WindowID(1), pid: 101, element: el, target: .shown(reflowed1), followup: .check),
                .init(id: WindowID(2), pid: 102, element: el, target: .shown(reflowed2), followup: .check),
            ], focus: nil)
        }

        let start = Date()
        supervisor.judgeBatch(tokens, frames: [WindowID(1): oversized1, WindowID(2): oversized2], now: start)
        // Only window 1 (whichever iterates first in dictionary) may trigger onRefusal; the second
        // pre-reflow measurement must be skipped once reflow changes targets/episodes.
        supervisor.judgeBatch(tokens, frames: [WindowID(1): oversized1, WindowID(2): oversized2], now: start.addingTimeInterval(1.0))
        #expect(refusals.count == 1)
    }

    @Test func voiceOverAccessibilityPerformPressWorksOnAllTaskbarButtons() throws {
        // [P2-9]: Task pills, switcher button, and layout button must respond to accessibilityPerformPress().
        let appearance = StageAppearance()
        let controller = WorkspaceSurfaceController(appearance: appearance)
        defer { controller.close() }

        var selected: [WindowID] = []
        controller.model.select = { selected.append($0) }

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let visible = CGRect(x: 0, y: 30, width: 1280, height: 770)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: visible, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let wsID = state.workspaces[0].id
        state.adoptExistingWindow(.init(id: WindowID(1), pid: 501, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.adoptExistingWindow(.init(id: WindowID(2), pid: 502, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.setFullscreen(WindowID(2), true)
        let ws = try #require(state.workspace(wsID))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: nil, appName: { "App\($0)" })
        controller.show(content, visibleFrame: visible, demo: true)

        var presentedMenus = 0
        controller.taskbarView.presentMenu = { _, _ in presentedMenus += 1 }

        func find(id: String, in root: NSView) -> NSView? {
            if root.accessibilityIdentifier() == id { return root }
            for child in root.subviews { if let found = find(id: id, in: child) { return found } }
            return nil
        }

        let switcher = try #require(find(id: "workspace-switcher", in: controller.taskbarView))
        let layoutBtn = try #require(find(id: "workspace-layout", in: controller.taskbarView))
        let normalPill = try #require(find(id: "workspace-task-501", in: controller.taskbarView))
        let fsPill = try #require(find(id: "workspace-task-502", in: controller.taskbarView))

        #expect(switcher.accessibilityPerformPress())
        #expect(layoutBtn.accessibilityPerformPress())
        #expect(presentedMenus == 2)

        #expect(normalPill.accessibilityPerformPress())
        #expect(selected == [WindowID(1)])

        #expect(!fsPill.accessibilityPerformPress())
        #expect(fsPill.isAccessibilityEnabled() == false)
    }

    @Test func appearanceThemeSwitchUpdatesForegroundTextColorsImmediately() throws {
        // [P2-10]: Dark -> Light theme switch must update text colors even under reduceTransparency.
        let appearance = StageAppearance()
        let controller = WorkspaceSurfaceController(appearance: appearance)
        defer { controller.close() }

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let visible = CGRect(x: 0, y: 30, width: 1280, height: 770)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: visible, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let wsID = state.workspaces[0].id
        state.adoptExistingWindow(.init(id: WindowID(1), pid: 601, bundleID: nil, frame: frame), workspaceHint: wsID)
        let ws = try #require(state.workspace(wsID))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: WindowID(1), appName: { _ in "Notes" })

        appearance.reduceTransparency = true
        appearance.apply(theme: .dark)
        controller.updateAppearance()
        controller.show(content, visibleFrame: visible, demo: true)
        let darkSwitcher = try #require(controller.taskbarView.switcherLabelColor?.usingColorSpace(.genericGray))
        let darkPill = try #require(controller.taskbarView.pillTitleColor(for: 601)?.usingColorSpace(.genericGray))
        #expect(darkSwitcher.whiteComponent > 0.8)
        #expect(darkPill.whiteComponent > 0.8)

        appearance.apply(theme: .light)
        controller.updateAppearance()
        let lightSwitcher = try #require(controller.taskbarView.switcherLabelColor?.usingColorSpace(.genericGray))
        let lightPill = try #require(controller.taskbarView.pillTitleColor(for: 601)?.usingColorSpace(.genericGray))
        #expect(lightSwitcher.whiteComponent < 0.2)
        #expect(lightPill.whiteComponent < 0.2)
    }

    @Test func realModeTaskbarUsesNormalLevelAndStepsBehindCoveringWindows() throws {
        // [P2-11]: Real mode sits at .normal and steps behind overlapping layer-0 dialogs; demo sits above DemoDesktop.
        let appearance = StageAppearance()
        let controller = WorkspaceSurfaceController(appearance: appearance)
        defer { controller.close() }

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let visible = CGRect(x: 0, y: 30, width: 1280, height: 770)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: visible, isMain: true)
        let state = WorkspaceState(config: config, displays: [display])
        let ws = try #require(state.workspace(state.workspaces[0].id))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: nil, appName: { _ in "App" })

        let band = StageGeometry.taskbarFrame(visibleFrame: visible)
        let coverID: UInt32 = 99999
        controller.windowsOnScreen = {
            [ScreenWindow(id: coverID, layer: 0, frame: CGRect(x: band.midX - 100, y: band.minY, width: 200, height: 60), alpha: 1)]
        }

        controller.show(content, visibleFrame: visible, demo: false)
        #expect(controller.taskbarLevel == .normal)
        #expect(controller.taskbarCover == coverID)

        controller.windowsOnScreen = { [] }
        controller.updateCover()
        #expect(controller.taskbarCover == nil)

        controller.show(content, visibleFrame: visible, demo: true)
        #expect(controller.taskbarLevel.rawValue == StageLevel.demoDesktop.rawValue + 1)
    }

    @Test func unnamedWorkspaceUpdatesCardAndMenuBarOnFocusChangeEvenWithOverlaysClosed() throws {
        // [P3-12] & [P3-13]: Focus change on unnamed workspace updates label; demo split handle sits above demoDesktop.
        let coord = Coordinator(demo: true)
        coord.setUpStage()
        defer {
            coord.tearDownStage()
            SettingsStore.demo = nil
        }

        // [P3-13]: Demo split handle must be above DemoDesktop (18) so drags/double-clicks reach it.
        #expect(coord.stage.splitHandle.level.rawValue > StageLevel.demoDesktop.rawValue)

        // [P3-12]: Workspace 5 in DemoContent has name == nil and hosts Music (9005, id 8) & Terminal (9002, id 9).
        let unnamed = coord.state.workspaces.sorted { $0.index < $1.index }[4]
        #expect(unnamed.name == nil)
        coord.select(unnamed.id)
        let initialLabel = coord.stage.model.card(unnamed.id)?.label
        #expect(initialLabel != nil)

        let members = unnamed.windowOrder
        #expect(members.count == 2)
        let other = try #require(members.first { $0 != unnamed.windowOrder.first })
        let otherName = coord.appName(for: try #require(coord.state.windows[other]).pid)
        _ = coord.state.noteFocus(other, now: Date())
        coord.refreshFocusOnly()
        #expect(coord.stage.model.card(unnamed.id)?.label == otherName)
    }

    @Test func shelfLaunchesPinnedTogglesInSettingsAndShowsDirectly() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        // 1. Launch with shelfPinned = true -> shelf must be visible and laid out with non-zero size on first refresh.
        var pinnedSettings = DemoContent.settings()
        pinnedSettings.shelf[orNew: .init()].pinned = true
        let pinnedCoord = Coordinator(demo: true)
        let pinnedConfig = ConfigLoader.resolve(pinnedSettings).config
        var pinnedState = WorkspaceState(config: pinnedConfig, displays: pinnedCoord.state.displays)
        pinnedCoord.demo?.populate(&pinnedState)
        pinnedCoord.state = pinnedState
        SettingsStore.demo = pinnedSettings
        pinnedCoord.setUpStage()
        pinnedCoord.rebuildHotkeyCache()
        pinnedCoord.refreshUI(animated: false)
        defer { pinnedCoord.tearDownStage() }

        #expect(pinnedCoord.stage.shelf.shelf.pinned == true)
        #expect(pinnedCoord.stage.shelf.isVisible == true)
        #expect(pinnedCoord.stage.shelf.frame.width > 0)
        #expect(pinnedCoord.stage.shelf.frame.height > 0)
        #expect(pinnedCoord.stage.stageCardsDirty == false)
        #expect(pinnedCoord.stage.model.cards.contains { !$0.slots.isEmpty })

        // 2. Launch unpinned -> shelf starts 0x0 and hidden; enabling in Settings immediately lays out and shows it.
        var unpinnedSettings = DemoContent.settings()
        unpinnedSettings.shelf[orNew: .init()].pinned = false
        SettingsStore.demo = unpinnedSettings
        let coord = Coordinator(demo: true)
        coord.setUpStage()
        coord.rebuildHotkeyCache()
        coord.refreshUI(animated: false)
        defer { coord.tearDownStage() }

        #expect(coord.stage.shelf.shelf.pinned == false)
        #expect(coord.stage.shelf.isVisible == false)
        #expect(coord.stage.shelf.frame == .zero)
        #expect(coord.stage.stageCardsDirty == true)

        coord.updateSettings { $0.shelf[orNew: .init()].pinned = true }
        #expect(coord.state.stage.shelfPinned == true)
        #expect(coord.stage.shelf.shelf.pinned == true)
        #expect(coord.stage.shelf.isVisible == true)
        #expect(coord.stage.shelf.frame.width > 0)
        #expect(coord.stage.shelf.frame.height > 0)
        #expect(coord.stage.stageCardsDirty == false)

        // Toggling off in Settings also updates the shelf controller back to unpinned.
        coord.updateSettings { $0.shelf[orNew: .init()].pinned = false }
        #expect(coord.state.stage.shelfPinned == false)
        #expect(coord.stage.shelf.shelf.pinned == false)

        // 3. Direct `show(.browse)` on an unlaid-out coordinator must populate cards and size the shelf.
        SettingsStore.demo = unpinnedSettings
        let directCoord = Coordinator(demo: true)
        directCoord.setUpStage()
        directCoord.rebuildHotkeyCache()
        directCoord.refreshUI(animated: false)
        defer { directCoord.tearDownStage() }

        #expect(directCoord.stage.shelf.frame == .zero)
        #expect(directCoord.stage.stageCardsDirty == true)
        directCoord.stage.shelf.show(.browse)
        #expect(directCoord.stage.shelf.isVisible == true)
        #expect(directCoord.stage.shelf.frame.width > 0)
        #expect(directCoord.stage.shelf.frame.height > 0)
        #expect(directCoord.stage.stageCardsDirty == false)
        #expect(directCoord.stage.model.cards.contains { !$0.slots.isEmpty })
    }

    @Test func minimizingFocusedWindowFocusesSoleRemainingAppInCoordinator() throws {
        let prev = SettingsStore.demo
        let coord = Coordinator(demo: true)
        coord.setUpStage()
        coord.refreshUI(animated: false)
        defer {
            coord.tearDownStage()
            SettingsStore.demo = prev
        }

        // Demo Workspace 1 ("Code") has 2 apps: Xcode (WindowID 1, pid 9001) and Terminal (WindowID 2, pid 9002, focused).
        #expect(coord.state.focusedWindow == WindowID(2))
        coord.observedFocus = WindowID(2)
        coord.trackerWindowMinimized(WindowID(2), minimized: true)

        #expect(coord.observedFocus == nil)
        #expect(coord.state.focusedWindow == WindowID(1))
        #expect(coord.stage.workspaceSurface.taskbarView.currentContent?.focusedPID == 9001)
        #expect(coord.stage.workspaceSurface.taskbarView.currentContent?.focusedWindow == WindowID(1))

        // Demo Workspace 3 ("Research") has 3 apps: minimizing the focused window leaves 2 apps, so focus clears.
        let research = coord.state.workspaces.sorted { $0.index < $1.index }[2]
        coord.select(research.id)
        let focusedInResearch = try #require(coord.state.focusedWindow)
        coord.trackerWindowMinimized(focusedInResearch, minimized: true)
        #expect(coord.state.focusedWindow == nil)
        #expect(coord.stage.workspaceSurface.taskbarView.currentContent?.focusedPID == nil)
    }

    @Test func compactShelfHasSlimHeightHitTestsAndPagesAcrossWorkspaces() throws {
        let stage = StageModel()
        stage.cards = (1...24).map { index in
            WorkspaceCard(id: WorkspaceID(index), index: index, label: "Workspace \(index)", isNamed: true,
                          color: .default(forIndex: index), layout: .bsp, slots: [], windowCount: index % 3)
        }
        let controller = ShelfController(model: stage)
        defer { controller.close() }
        let band = CGRect(x: 80, y: 34, width: 720, height: StageGeometry.compactShelfHeight + 2)
        controller.layout(band: band, cards: stage.cards, pinned: false, activeID: stage.cards[0].id)
        controller.shelf.visible = true
        controller.shelf.mode = .drop
        let layout = controller.shelf.layout
        #expect(layout.glassSize.height == ShelfLayout.compactDockHeight)
        #expect(layout.glassSize.width <= band.width)
        #expect(layout.isPaged)

        let first = try #require(controller.thumbFrame(of: stage.cards[0].id, in: stage.cards))
        #expect(first.height == ShelfLayout.compactPillHeight)
        #expect(controller.workspace(at: CGPoint(x: first.midX, y: first.midY), in: stage.cards) == stage.cards[0].id)

        let nextArrow = CGPoint(
            x: controller.frame.maxX - ShelfLayout.margin - ShelfLayout.compactPaddingX - ShelfLayout.compactArrowWidth / 2,
            y: first.midY
        )
        #expect(controller.workspace(at: nextArrow, in: stage.cards) == nil)
        #expect(controller.shelf.page == 1)
        let secondPageFirstID = stage.cards[layout.pageRange(for: 1).lowerBound].id
        let secondPageFrame = try #require(controller.thumbFrame(of: secondPageFirstID, in: stage.cards))
        #expect(controller.workspace(at: CGPoint(x: secondPageFrame.midX, y: secondPageFrame.midY), in: stage.cards) == secondPageFirstID)
    }

    @Test func coordinatorUsesCompactShelfAcrossPinnedAndDropStates() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo
        let prevLang = L10n.language
        defer {
            SettingsStore.demo = prev
            L10n.language = prevLang
        }

        let coord = Coordinator(demo: true)
        coord.setUpStage()
        coord.rebuildHotkeyCache()
        coord.updateSettings { $0.shelf[orNew: .init()].pinned = true }
        defer { coord.tearDownStage() }

        #expect(coord.stage.shelf.shelf.layout.glassSize.height == ShelfLayout.compactDockHeight)

        coord.updateSettings { $0.shelf[orNew: .init()].pinned = false }
        coord.stage.shelf.show(.browse)
        #expect(coord.stage.shelf.isVisible == true)
        #expect(coord.stage.shelf.shelf.layout.glassSize.height == ShelfLayout.compactDockHeight)
    }

    private static func makeSolidIcon(color: NSColor, size: Int) -> CGImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    @Test(arguments: [false, true])
    func workspaceIconsRenderWithoutInnerBackground(isDark: Bool) throws {
        let model = StageModel()
        let icon = Self.makeSolidIcon(color: .white, size: 32)
        model.icon = { _ in icon }
        let card = WorkspaceCard(
            id: WorkspaceID(1), index: 1, label: "Code", isNamed: true,
            color: .default(forIndex: 1), layout: .bsp,
            slots: [SlotModel(id: WindowID(1), rect: CGRect(x: 0, y: 0, width: 1, height: 1), pid: 101)],
            windowCount: 1
        )
        let backdrop = Color(red: 0.08, green: 0.35, blue: 0.82)
        func sampleBackdropPixel(withIcons: Bool) throws -> NSColor {
            let content = withIcons
                ? AnyView(WorkspaceIcons(card: card, model: model, width: 180, height: 96).background(backdrop))
                : AnyView(backdrop.frame(width: 180, height: 96))
            let renderer = ImageRenderer(content: content.environment(\.colorScheme, isDark ? .dark : .light))
            renderer.scale = 1
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            return try #require(bitmap.colorAt(x: 24, y: 48)?.usingColorSpace(.sRGB))
        }
        let color = try sampleBackdropPixel(withIcons: true)
        let expected = try sampleBackdropPixel(withIcons: false)
        #expect(abs(color.redComponent - expected.redComponent) < 0.01)
        #expect(abs(color.greenComponent - expected.greenComponent) < 0.01)
        #expect(abs(color.blueComponent - expected.blueComponent) < 0.01)

        // Transparent icon center must also show pure backdrop without any opaque icon-tile fill.
        model.icon = { _ in Self.makeSolidIcon(color: .clear, size: 32) }
        let clearContent = AnyView(WorkspaceIcons(card: card, model: model, width: 180, height: 96).background(backdrop))
        let clearRenderer = ImageRenderer(content: clearContent.environment(\.colorScheme, isDark ? .dark : .light))
        clearRenderer.scale = 1
        let clearBitmap = NSBitmapImageRep(cgImage: try #require(clearRenderer.cgImage))
        let centerPixel = try #require(clearBitmap.colorAt(x: 90, y: 48)?.usingColorSpace(.sRGB))
        #expect(abs(centerPixel.redComponent - expected.redComponent) < 0.01)
        #expect(abs(centerPixel.greenComponent - expected.greenComponent) < 0.01)
        #expect(abs(centerPixel.blueComponent - expected.blueComponent) < 0.01)
    }

    @Test(arguments: [false, true])
    func panelCardAppIconsDoNotOverlapLayoutIndicator(isDark: Bool) throws {
        let model = StageModel()
        let redIcon = Self.makeSolidIcon(color: .red, size: 32)
        model.icon = { _ in redIcon }
        let wsID = WorkspaceID(1)
        let cardWidth: CGFloat = 118
        let headerBottomY = Int(5 + PanelCard.layoutHeaderHeight)

        func renderCard(appCount: Int, isZoomed: Bool = false) throws -> NSBitmapImageRep {
            let slots = (0..<appCount).map { i in
                SlotModel(
                    id: WindowID(UInt32(i + 1)),
                    rect: CGRect(x: 0, y: 0, width: 1, height: 1),
                    pid: pid_t(200 + i)
                )
            }
            let card = WorkspaceCard(
                id: wsID, index: 1, label: "Code", isNamed: true,
                color: .default(forIndex: 1), layout: .bsp,
                slots: slots, windowCount: appCount,
                isZoomed: isZoomed, zoomedPID: isZoomed && appCount > 0 ? pid_t(200) : nil
            )
            let view = PanelCard(card: card, model: model, select: {}, moveHere: {})
                .frame(width: cardWidth, height: PanelCard.height)
                .background(isDark ? Color.black : Color.white)
                .environment(\.colorScheme, isDark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }

        func isRedIconPixel(_ c: NSColor) -> Bool {
            c.redComponent > 0.7 && c.greenComponent < 0.25 && c.blueComponent < 0.25
        }

        let baseline = try renderCard(appCount: 0)
        // Confirm top-right layout indicator region has pixels distinct from plain top-left fill.
        let fillRef = try #require(baseline.colorAt(x: 12, y: 10)?.usingColorSpace(.sRGB))
        var indicatorPixels = 0
        for y in 5..<headerBottomY {
            for x in 88..<112 {
                let px = try #require(baseline.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let diff = max(
                    abs(px.redComponent - fillRef.redComponent),
                    abs(px.greenComponent - fillRef.greenComponent),
                    abs(px.blueComponent - fillRef.blueComponent)
                )
                if diff > 0.05 { indicatorPixels += 1 }
            }
        }
        #expect(indicatorPixels > 0, "Expected layout indicator symbol in top-right header region")

        for count in [1, 2, 3, 4, 6] {
            let bmp = try renderCard(appCount: count)
            var redPixelCount = 0
            var minRedY = Int.max
            for y in 0..<bmp.pixelsHigh {
                for x in 0..<bmp.pixelsWide {
                    if let px = bmp.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), isRedIconPixel(px) {
                        redPixelCount += 1
                        minRedY = min(minRedY, y)
                    }
                }
            }
            #expect(redPixelCount > 0, "Expected red app-icon pixels for \(count) apps")
            #expect(minRedY >= headerBottomY, "Red app-icon pixel at y=\(minRedY) overlaps header band (y < \(headerBottomY)) for \(count) apps")

            for y in 5..<headerBottomY {
                for x in 88..<112 {
                    let px = try #require(bmp.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let base = try #require(baseline.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    #expect(abs(px.redComponent - base.redComponent) < 0.02, "Header pixel (\(x),\(y)) R drifted for \(count) apps")
                    #expect(abs(px.greenComponent - base.greenComponent) < 0.02, "Header pixel (\(x),\(y)) G drifted for \(count) apps")
                    #expect(abs(px.blueComponent - base.blueComponent) < 0.02, "Header pixel (\(x),\(y)) B drifted for \(count) apps")
                }
            }
        }

        // Also check zoomed state with 4 apps.
        let zoomedBmp = try renderCard(appCount: 4, isZoomed: true)
        var zoomedRedCount = 0
        var zoomedMinRedY = Int.max
        for y in 0..<zoomedBmp.pixelsHigh {
            for x in 0..<zoomedBmp.pixelsWide {
                if let px = zoomedBmp.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), isRedIconPixel(px) {
                    zoomedRedCount += 1
                    zoomedMinRedY = min(zoomedMinRedY, y)
                }
            }
        }
        #expect(zoomedRedCount > 0, "Expected red app-icon pixels for zoomed 4-app card")
        #expect(zoomedMinRedY >= headerBottomY, "Red app-icon pixel at y=\(zoomedMinRedY) overlaps header band (y < \(headerBottomY)) for zoomed 4-app card")
    }

    @Test(arguments: [false, true])
    func keyCapUsesTranslucentGlassAndRespectsReduceTransparency(isDark: Bool) throws {
        let backdrop = Color(red: 0.08, green: 0.35, blue: 0.82)

        func renderEdgePixel(reduceTransparency: Bool) throws -> NSColor {
            let appearance = StageAppearance()
            appearance.theme = isDark ? .dark : .light
            appearance.effectiveIsDark = isDark
            appearance.reduceTransparency = reduceTransparency
            let view = KeyCap(text: "⌥1", size: 16)
                .background(backdrop)
                .environment(appearance)
                .environment(\.colorScheme, isDark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            return try #require(bitmap.colorAt(x: 3, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }

        let glassColor = try renderEdgePixel(reduceTransparency: false)
        #expect(glassColor.blueComponent - glassColor.redComponent > 0.15)

        let opaqueColor = try renderEdgePixel(reduceTransparency: true)
        #expect(abs(opaqueColor.blueComponent - opaqueColor.redComponent) < 0.05)
    }

    @Test func overviewViewRendersAcrossAppearances() throws {
        let model = StageModel()
        let icon = Self.makeSolidIcon(color: .systemTeal, size: 32)
        model.icon = { _ in icon }
        let ws1 = WorkspaceID(1), ws2 = WorkspaceID(2)
        model.cards = [
            WorkspaceCard(
                id: ws1, index: 1, label: "coding", isNamed: true, color: .default(forIndex: 1), layout: .bsp,
                slots: [SlotModel(id: WindowID(1), rect: CGRect(x: 0, y: 0, width: 1, height: 1), pid: 101)],
                windowCount: 1
            ),
            WorkspaceCard(
                id: ws2, index: 2, label: "browse", isNamed: true, color: .default(forIndex: 2), layout: .stack,
                slots: [
                    SlotModel(id: WindowID(2), rect: CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.84), pid: 102, shade: 0.24),
                    SlotModel(id: WindowID(3), rect: CGRect(x: 0.0, y: 0.16, width: 1.0, height: 0.84), pid: 101, shade: 0.0),
                ],
                windowCount: 2
            ),
        ]
        model.activeID = ws1

        let overview = OverviewModel()
        overview.isOpen = true
        overview.entered = true
        overview.selected = ws1

        for isDark in [false, true] {
            for rt in [false, true] {
                let appearance = StageAppearance()
                appearance.theme = isDark ? .dark : .light
                appearance.effectiveIsDark = isDark
                appearance.reduceTransparency = rt
                let view = OverviewView(model: model, overview: overview)
                    .environment(appearance)
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .frame(width: 960, height: 600)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                #expect(renderer.cgImage != nil)
            }
        }
    }

    @Test func taskbarZoomButtonPeersContextMenuAndSettingsSearch() throws {
        let prevLang = L10n.language
        defer { L10n.language = prevLang }

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code","layout":"tiles"},{"name":"Deck","layout":"deck"},{"name":"Free","layout":"free"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: frame, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let codeID = state.workspaces[0].id
        state.adoptExistingWindow(.init(id: WindowID(1), pid: 101, bundleID: nil, frame: frame), workspaceHint: codeID)

        let model = WorkspaceSurfaceModel()
        let taskbar = WorkspaceTaskbarView(model: model, appearance: StageAppearance())
        let controller = WorkspaceSurfaceController(appearance: StageAppearance())
        defer { controller.close() }

        // Single-window BSP hides zoom button.
        L10n.language = .en
        let single = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(codeID)), windows: state.windows,
                                                   focus: WindowID(1), appName: { _ in "Xcode" }, canZoom: state.canToggleZoom(in: codeID, allowFallback: true))
        taskbar.update(single, force: true)
        #expect(!taskbar.isZoomButtonVisible)

        // Multi-window BSP shows compact zoom button.
        state.adoptExistingWindow(.init(id: WindowID(2), pid: 102, bundleID: nil, frame: frame), workspaceHint: codeID)
        state.adoptExistingWindow(.init(id: WindowID(3), pid: 103, bundleID: nil, frame: frame), workspaceHint: codeID)
        let multi = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(codeID)), windows: state.windows,
                                                  focus: WindowID(1), appName: { $0 == 101 ? "Xcode" : ($0 == 102 ? "Ghostty" : "Safari") },
                                                  canZoom: state.canToggleZoom(in: codeID, allowFallback: true))
        taskbar.update(multi, force: true)
        #expect(taskbar.isZoomButtonVisible)
        #expect(taskbar.zoomButtonAccessibilityLabel == "Zoom window")
        #expect(taskbar.zoomButtonAccessibilityValue == "Off")
        #expect(taskbar.contextMenu(for: 101)?.items.contains(where: { $0.title == "Zoom Window" }) == true)
        var toggled = 0
        model.toggleZoom = { toggled += 1 }
        taskbar.performZoomToggle()
        #expect(toggled == 1)

        // Deck & Free hide zoom button.
        let deckContent = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(state.workspaces[1].id)), windows: state.windows,
                                                        focus: nil, appName: { _ in "App" }, canZoom: state.canToggleZoom(in: state.workspaces[1].id, allowFallback: true))
        taskbar.update(deckContent, force: true)
        #expect(!taskbar.isZoomButtonVisible)
        let freeContent = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(state.workspaces[2].id)), windows: state.windows,
                                                        focus: nil, appName: { _ in "App" }, canZoom: state.canToggleZoom(in: state.workspaces[2].id, allowFallback: true))
        taskbar.update(freeContent, force: true)
        #expect(!taskbar.isZoomButtonVisible)

        // Zoomed state shows Restore pill (+2 tucked), softens peers without eye.slash, and breaks fastUpdateFocus.
        _ = state.focusWindow(WindowID(1))
        _ = state.toggleZoom(now: Date())
        let zoomedEN = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(codeID)), windows: state.windows,
                                                     focus: WindowID(1), appName: { $0 == 101 ? "Xcode" : ($0 == 102 ? "Ghostty" : "Safari") },
                                                     zoomedWindow: state.zoomedWindow(in: codeID),
                                                     tuckedWindows: Set(state.tuckedTiledWindows(in: codeID)),
                                                     canZoom: state.canToggleZoom(in: codeID, allowFallback: true))
        taskbar.update(zoomedEN, force: true)
        #expect(taskbar.isZoomButtonVisible)
        #expect(taskbar.zoomButtonAccessibilityLabel == "Restore tiled layout")
        #expect(taskbar.zoomButtonAccessibilityValue == "Zoomed · 2 tucked")
        #expect(taskbar.pillIconOpacity(for: 101) == 1.0)
        #expect((taskbar.pillIconOpacity(for: 102) ?? 1.0) < 0.75)
        #expect(taskbar.contextMenu(for: 101)?.items.contains(where: { $0.title == "Restore Tiled Layout" }) == true)
        #expect(taskbar.contextMenu(for: 102)?.items.contains(where: { $0.title == "Zoom Window" }) == true)

        controller.show(multi, visibleFrame: frame, demo: true)
        #expect(!controller.fastUpdateFocus(workspace: codeID, focusedPID: 101, focusedWindow: WindowID(1),
                                            expectedMemberCount: 3, expectedZoomedWindow: WindowID(1), expectedCanZoom: true))

        L10n.language = .zh
        let zoomedZH = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(codeID)), windows: state.windows,
                                                     focus: WindowID(1), appName: { $0 == 101 ? "Xcode" : ($0 == 102 ? "Ghostty" : "Safari") },
                                                     zoomedWindow: state.zoomedWindow(in: codeID),
                                                     tuckedWindows: Set(state.tuckedTiledWindows(in: codeID)),
                                                     canZoom: state.canToggleZoom(in: codeID, allowFallback: true))
        taskbar.update(zoomedZH, force: true)
        #expect(taskbar.zoomButtonAccessibilityLabel == "恢复平铺布局")
        #expect(taskbar.zoomButtonAccessibilityValue == "已放大 · 暂存 2 个窗口")

        // WorkspaceCard summary includes Zoomed / 已放大.
        let cardZH = WorkspaceCard(id: codeID, index: 1, label: "Code", isNamed: true, color: .default(forIndex: 1),
                                   layout: .bsp, slots: [], windowCount: 3, isZoomed: true, zoomedPID: 101, tuckedCount: 2)
        #expect(cardZH.summary(current: true).contains("已放大"))
        L10n.language = .en
        #expect(cardZH.summary(current: true).contains("Zoomed"))

        // SettingsModel exposes .toggleZoom under Layout with EN/ZH searchable descriptions.
        let settingsModel = SettingsModel()
        settingsModel.load(config, warnings: []) { cmd in
            cmd == .toggleZoom ? tr("Zoom or restore window", "切换窗口全屏放大") : ""
        }
        let layoutSection = try #require(settingsModel.hotkeySections.last)
        let row = try #require(layoutSection.rows.first(where: { $0.command == .toggleZoom }))
        #expect(row.action.localizedCaseInsensitiveContains("zoom"))
        L10n.language = .zh
        settingsModel.load(config, warnings: []) { cmd in
            cmd == .toggleZoom ? tr("Zoom or restore window", "切换窗口全屏放大") : ""
        }
        let rowZH = try #require(settingsModel.hotkeySections.last?.rows.first(where: { $0.command == .toggleZoom }))
        #expect(rowZH.action.contains("全屏") && rowZH.action.contains("放大"))
    }

    @Test func contextMenuZoomTargetsFocusedWindowAfterFastUpdateFocusAndFallsBack() throws {
        let prevLang = L10n.language
        defer { L10n.language = prevLang }
        L10n.language = .en

        let config = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code","layout":"tiles"}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let display = DisplayInfo(id: 1, name: "Screen", frame: frame, visibleFrame: frame, isMain: true)
        var state = WorkspaceState(config: config, displays: [display])
        let wsID = state.workspaces[0].id
        state.adoptExistingWindow(.init(id: WindowID(101), pid: 501, bundleID: nil, frame: frame), workspaceHint: wsID)
        state.adoptExistingWindow(.init(id: WindowID(102), pid: 501, bundleID: nil, frame: frame), workspaceHint: wsID)

        let controller = WorkspaceSurfaceController(appearance: StageAppearance())
        defer { controller.close() }
        var zoomedTarget: WindowID?
        controller.model.zoomWindow = { zoomedTarget = $0 }
        controller.model.title = { "Win \($0.rawValue)" }

        let initial = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(wsID)), windows: state.windows,
                                                    focus: WindowID(101), appName: { _ in "Ghostty" },
                                                    canZoom: state.canToggleZoom(in: wsID, allowFallback: true))
        controller.show(initial, visibleFrame: frame, demo: true)

        // Move focus to sibling 102 via fastUpdateFocus (task.windows order stays [101, 102]).
        let fastOK = controller.fastUpdateFocus(workspace: wsID, focusedPID: 501, focusedWindow: WindowID(102),
                                                expectedMemberCount: 2, expectedZoomedWindow: nil, expectedCanZoom: true)
        #expect(fastOK)

        let menu = try #require(controller.taskbarView.contextMenu(for: 501))
        let checked = try #require(menu.items.first(where: { $0.state == .on }))
        #expect(checked.title == "Win 102")
        let zoomIndex = try #require(menu.items.firstIndex(where: { $0.title == "Zoom Window" }))
        menu.performActionForItem(at: zoomIndex)
        #expect(zoomedTarget == WindowID(102))

        // Fallback when focusedWindow belongs to another app (still zooms eligible tiled window 101).
        zoomedTarget = nil
        state.adoptExistingWindow(.init(id: WindowID(201), pid: 502, bundleID: nil, frame: frame), workspaceHint: wsID)
        let otherFocused = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(wsID)), windows: state.windows,
                                                         focus: WindowID(201), appName: { $0 == 501 ? "Ghostty" : "Safari" },
                                                         canZoom: state.canToggleZoom(in: wsID, allowFallback: true))
        controller.show(otherFocused, visibleFrame: frame, demo: true)
        let fallbackMenu = try #require(controller.taskbarView.contextMenu(for: 501))
        let fallbackZoomIdx = try #require(fallbackMenu.items.firstIndex(where: { $0.title == "Zoom Window" }))
        fallbackMenu.performActionForItem(at: fallbackZoomIdx)
        #expect(zoomedTarget == WindowID(101))

        // Fallback when focusedWindow is floating on the same PID (picks eligible tiled window, never the floating one).
        zoomedTarget = nil
        state.adoptExistingWindow(.init(id: WindowID(103), pid: 501, bundleID: nil, frame: CGRect(x: 50, y: 50, width: 300, height: 200), isResizable: false), workspaceHint: wsID)
        let floatFocused = WorkspaceSurfaceModel.Content(workspace: try #require(state.workspace(wsID)), windows: state.windows,
                                                         focus: WindowID(103), appName: { $0 == 501 ? "Ghostty" : "Safari" },
                                                         canZoom: state.canToggleZoom(in: wsID, allowFallback: true))
        controller.show(floatFocused, visibleFrame: frame, demo: true)
        let floatMenu = try #require(controller.taskbarView.contextMenu(for: 501))
        let floatZoomIdx = try #require(floatMenu.items.firstIndex(where: { $0.title == "Zoom Window" }))
        floatMenu.performActionForItem(at: floatZoomIdx)
        #expect(zoomedTarget == WindowID(101))
    }
}
