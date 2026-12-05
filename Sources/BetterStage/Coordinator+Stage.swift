import AppKit
import WorkspaceCore

/// Everything on screen that is not a window: the menu bar marks and panel, the shelf, the
/// overview, the deck fan, drag and drop feedback, settings and onboarding.
@MainActor
final class StageSurfaces {
    let appearance = StageAppearance.shared
    let model: StageModel
    let menuBar: MenuBarController
    let shelf: ShelfController
    let overview: OverviewController
    let fan: DeckFanController
    let toast: ToastController
    let dropZones: DropZonesController
    let splitHandle = SplitHandleController()
    let flyer: FlyController
    let deckBand: DeckBandController
    let workspaceSurface: WorkspaceSurfaceController
    let settings = SettingsWindowController()
    let onboarding = OnboardingController()
    let modifiers = ModifierWatcher()
    /// Keys that exist only while the overview is open.
    let transientKeys = HotkeyCenter(signature: OSType(0x4253_5454)) // "BSTT"
    var demoDesktop: DemoDesktop?

    var overviewTimer: DispatchWorkItem?
    var fanTimer: DispatchWorkItem?
    /// The fan was opened by holding ⌃⌥, so letting go chooses; opened from the panel it waits for a click.
    var fanHeldByKeys: Bool { fan.fan.heldByKeys }
    var fanWorkspace: WorkspaceID?
    /// A window is being dragged over the shelf.
    var shelfDrop = false
    var freeDrag: (window: WindowID, timer: Timer)?
    var mouseMonitor: Any?
    var stageCardsDirty = true
    var splitPointerBounds: CGRect = .null
    var lastPointerMoveTime: ContinuousClock.Instant = .now - .seconds(1)
    var pointerThrottleWork: DispatchWorkItem?
    var currentPointerLocation: () -> CGPoint = { ScreenSpace.toAX(NSEvent.mouseLocation) }
    /// Full-resolution desktop picture behind the demo desktop.
    var wallpaper: CGImage?

    init() {
        model = StageModel()
        menuBar = MenuBarController(model: model, appearance: appearance)
        shelf = ShelfController(model: model, appearance: appearance)
        overview = OverviewController(model: model, appearance: appearance)
        fan = DeckFanController(appearance: appearance)
        toast = ToastController(appearance: appearance)
        dropZones = DropZonesController(appearance: appearance)
        flyer = FlyController(appearance: appearance)
        deckBand = DeckBandController(appearance: appearance)
        workspaceSurface = WorkspaceSurfaceController(appearance: appearance)
    }
}

extension Coordinator {
    // MARK: Setup

    func setUpStage() {
        let ui = stage
        ui.appearance.onChange = { [weak ui] in
            ui?.fan.updateAppearance()
            ui?.splitHandle.updateAppearance()
            ui?.workspaceSurface.updateAppearance()
            ui?.demoDesktop?.updateAppearance()
        }
        ui.model.icon = { [weak self] pid in self?.icon(for: pid) }
        let surface = ui.workspaceSurface.model
        surface.icon = ui.model.icon
        surface.title = { [weak self] id in self?.title(of: id) }
        surface.prepareTitles = { [weak self] ids in self?.prepareTitlesForDisplay(ids) }
        surface.select = { [weak self] id in self?.selectTaskWindow(id) }
        surface.setLayout = { [weak self] mode in self?.perform(.setLayout(mode)) }
        surface.switchWorkspace = { [weak self] id in self?.select(id) }
        surface.openOverview = { [weak self] in self?.openOverview() }
        ui.shelf.shelf.onSelect = { [weak self] id in
            self?.stage.shelf.hide()
            self?.select(id)
        }
        ui.shelf.shelf.onMoveFocusedWindow = { [weak self] id in self?.perform(.moveWindow(id)) }
        ui.shelf.onBeforeShow = { [weak self] in self?.ensureStageCardsFresh() }
        ui.shelf.stepsBehindCovers = demo == nil
        ui.menuBar.onHover = { [weak self] inside in
            guard let self, !self.stage.overview.isOpen, !self.stage.menuBar.isPanelShown else { return }
            if inside { self.ensureStageCardsFresh() }
            self.stage.shelf.pointerOnMarks(inside)
        }
        ui.menuBar.onPanelVisibilityChange = { [weak self] in
            guard let self else { return }
            if self.stage.menuBar.isPanelShown {
                self.ensureStageCardsFresh()
                self.stage.shelf.hide()
                self.refreshNotices()
                let panel = self.stage.menuBar.panel
                if panel.notices != self.cachedNotices { panel.notices = self.cachedNotices }
            }
        }
        ui.menuBar.actions = MenuBarActions(
            select: { [weak self] id in self?.select(id) },
            setLayout: { [weak self] mode in self?.perform(.setLayout(mode)) },
            setDim: { [weak self] on in self?.updateSettings { $0.dimInactiveWindows = on } },
            fanDeck: { [weak self] in self?.openFan() },
            notice: { action in
                switch action {
                case "accessibility": Permissions.askForAccessibility()
                default: break
                }
            },
            openSettings: { [weak self] in self?.openSettings() },
            toggleLaunchAtLogin: { [weak self] in self?.toggleLaunchAtLogin() },
            warnings: { [weak self] in self?.warnings ?? [] },
            quit: { NSApp.terminate(nil) })

        ui.overview.overview.onSelect = { [weak self] id in self?.stage.overview.select(id) }
        ui.overview.overview.onCommit = { [weak self] id in
            self?.stage.overview.select(id)
            self?.commitOverview()
        }
        ui.overview.overview.onCancel = { [weak self] in self?.closeOverview() }

        ui.deckBand.model.onSelect = { [weak self] id in
            guard let self else { return }
            self.commit(self.state.bringToFront(id))
        }
        ui.deckBand.model.onOpenFan = { [weak self] in self?.openFan() }

        ui.fan.onPick = { [weak self] index in
            guard let self else { return }
            if index == self.stage.fan.fan.selected { self.commitFan() } else { self.stage.fan.select(index) }
        }
        ui.fan.onCancel = { [weak self] in self?.cancelFan() }

        ui.splitHandle.onDrag = { [weak self] split, point in self?.dragSplit(split, to: point) }
        ui.splitHandle.onDragEnded = { [weak self] in self?.splitDragEnded() }
        ui.splitHandle.onDoubleClick = { [weak self] split in self?.balanceSplit(split) }

        ui.settings.actions = SettingsActions(
            update: { [weak self] change in self?.updateSettings(change) },
            writeWorkspaces: { [weak self] rows in self?.writeWorkspaces(rows) },
            writeFloatRules: { [weak self] rows in self?.writeFloatRules(rows) },
            setShortcuts: { [weak self] combos, command in self?.setShortcuts(combos, for: command) },
            removeAllShortcuts: { [weak self] in self?.updateSettings { $0.hotkeys = nil } },
            pauseShortcuts: { [weak self] paused in self?.pauseShortcuts(paused) },
            toggleLaunchAtLogin: { [weak self] in
                self?.toggleLaunchAtLogin()
                self?.refreshSettings()
            })
        ui.settings.model.isDemo = demo != nil
        if demo != nil {
            ui.settings.level = NSWindow.Level(rawValue: StageLevel.shelf.rawValue - 1)
            ui.splitHandle.level = NSWindow.Level(rawValue: StageLevel.demoDesktop.rawValue + 1)
        }

        ui.modifiers.onChange = { [weak self] held in self?.modifiersChanged(held) }
        ui.modifiers.onKeyDown = { [weak self] in
            self?.stage.overviewTimer?.cancel()
            self?.stage.fanTimer?.cancel()
        }
        ui.modifiers.start()

        if let demo {
            ui.demoDesktop = DemoDesktop(demo: demo, appearance: ui.appearance)
            ui.demoDesktop?.onSelect = surface.select
            if let main = state.mainDisplay {
                WallpaperCache.image(for: main, maxPixels: 2880) { [weak self] image in
                    guard let self else { return }
                    self.stage.wallpaper = image
                    self.refreshUI(animated: false)
                }
            }
        }
        refreshSettings()
        updatePointerMonitor()
    }

    func tearDownStage() {
        cancelPendingPointerMove()
        stage.modifiers.stop()
        if let monitor = stage.mouseMonitor { NSEvent.removeMonitor(monitor) }
        stage.transientKeys.unregisterAll()
        stage.shelf.close()
        stage.workspaceSurface.close()
        stage.demoDesktop?.close()
    }

    // MARK: Refresh

    func rebuildHotkeyCache() {
        var hotkeys: [WorkspaceID: String] = [:]
        for binding in config.hotkeys {
            if case .switchTo(let id) = binding.command, hotkeys[id] == nil {
                hotkeys[id] = binding.combo.description
            }
        }
        cachedHotkeys = hotkeys
    }

    func refreshNotices() {
        cachedNotices = currentNotices()
    }

    /// Cards, shelf, menu bar and demo desktop follow the state.
    func refreshStage(animated: Bool) {
        guard let main = state.mainDisplay, let display = state.display(main), let area = state.availableFrame(for: main) else {
            stage.workspaceSurface.close()
            updatePointerMonitor()
            return
        }
        let ui = stage
        let workspaces = state.workspaces(on: main).sorted { $0.index < $1.index }
        let previewsVisible = ui.overview.isOpen || ui.shelf.isVisible || state.stage.shelfPinned || ui.menuBar.isPanelShown || ui.shelfDrop
        let hotkeys = cachedHotkeys
        let active = state.activeWorkspace[main]

        let cards: [WorkspaceCard]
        if previewsVisible {
            cards = workspaces.map { card(for: $0, in: area) }
            ui.model.update(cards: cards, activeID: active, previousID: state.previousWorkspace[main],
                            hotkeys: hotkeys, animation: animated ? Motion.select : nil)
            if let band = state.shelfFrame(for: main) {
                ui.shelf.layout(band: band, count: cards.count, pinned: state.stage.shelfPinned)
            }
            ui.stageCardsDirty = false
        } else {
            cards = workspaces.map { lightweightCard(for: $0, existing: ui.model.card($0.id)) }
            ui.model.update(cards: cards, activeID: active, previousID: state.previousWorkspace[main],
                            hotkeys: hotkeys, animation: nil)
            ui.stageCardsDirty = true
        }

        if canShowStage, let active, let ws = state.workspace(active) {
            let focus = demo == nil ? observedFocus : state.focusedWindow
            let summaries = cards.map {
                WorkspaceSummary(id: $0.id, index: $0.index, name: $0.label, color: $0.color,
                                 layout: $0.layout, windowCount: $0.windowCount, hotkey: hotkeys[$0.id],
                                 isActive: $0.id == active)
            }
            let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: focus,
                                                        appName: appName(for:), workspaces: summaries)
            ui.workspaceSurface.show(content, visibleFrame: display.visibleFrame, settings: state.stage, demo: demo != nil)
        } else {
            ui.workspaceSurface.close()
        }
        let marks = cards.map { MarksView.Mark(color: $0.color, isActive: $0.id == active, isEmpty: $0.isEmpty) }
        let layout = active.flatMap(state.workspace)?.layout
        ui.menuBar.update(marks, label: cards.first { $0.id == active }?.label ?? "", layout: layout)
        let panel = ui.menuBar.panel
        if panel.notices != cachedNotices { panel.notices = cachedNotices }
        if panel.currentLayout != layout { panel.currentLayout = layout }
        if panel.dimEnabled != config.dim.enabled { panel.dimEnabled = config.dim.enabled }
        if panel.warningCount != warnings.count { panel.warningCount = warnings.count }
        let canFan = active.map { state.deck(of: $0).count > 1 } ?? false
        if panel.canFan != canFan { panel.canFan = canFan }

        if let desktop = ui.demoDesktop, let active, let ws = state.workspace(active) {
            let glassFrame = StageGeometry.workspaceGlassFrame(visibleFrame: display.visibleFrame, settings: state.stage)
            desktop.show(slots: slots(for: ws, in: area, onScreen: true), screen: display.frame, area: area,
                         glassFrame: glassFrame, wallpaper: ui.wallpaper, tint: ws.color, corner: 14, animated: animated)
        }

        // The edges of the cards behind a deck's front window, in the band above it.
        if let active, let ws = state.workspace(active), let band = state.deckBand(of: active) {
            let allPeeking = Array(state.deck(of: active).dropFirst())
            let visibleCards = allPeeking.prefix(WindowStack.maxVisiblePeeking).compactMap { id -> DeckBandCard? in
                guard let window = state.windows[id] else { return nil }
                return DeckBandCard(id: id, icon: icon(for: window.pid), app: appName(for: window.pid), title: title(of: id))
            }
            let overflow = max(0, allPeeking.count - WindowStack.maxVisiblePeeking)
            if ui.deckBand.model.fanOnHold != state.stage.fanDeckOnHold { ui.deckBand.model.fanOnHold = state.stage.fanDeckOnHold }
            ui.deckBand.show(visibleCards, allPeekingIDs: allPeeking, overflowCount: overflow, accent: ws.color,
                             at: band, above: ui.demoDesktop.map { (StageLevel.demoDesktop, $0.windowNumber) },
                             workspace: active, animated: animated)
            if demo == nil {
                let staleDeckIDs = allPeeking.prefix(WindowStack.maxVisiblePeeking).filter {
                    !tracker.observesTitleNotifications(for: $0) || cardTitles[$0] == nil
                }
                scheduleTitleRefresh(for: staleDeckIDs, force: false, minInterval: .seconds(5))
            }
        } else {
            ui.deckBand.hide()
        }
        if let cachedSplits, cachedSplits.workspace != active {
            self.cachedSplits = nil
        }
        updatePointerMonitor()
    }

    func ensureStageCardsFresh(animated: Bool = false) {
        guard stage.stageCardsDirty || stage.shelf.frame.isEmpty, let main = state.mainDisplay, let area = state.availableFrame(for: main) else { return }
        let workspaces = state.workspaces(on: main).sorted { $0.index < $1.index }
        let cards = workspaces.map { card(for: $0, in: area) }
        stage.model.update(cards: cards, activeID: state.activeWorkspace[main], previousID: state.previousWorkspace[main],
                           hotkeys: cachedHotkeys, animation: animated ? Motion.select : nil)
        if let band = state.shelfFrame(for: main) {
            stage.shelf.layout(band: band, count: cards.count, pinned: state.stage.shelfPinned)
        }
        stage.stageCardsDirty = false
    }

    private func lightweightCard(for ws: Workspace, existing: WorkspaceCard?) -> WorkspaceCard {
        let front = ws.windowOrder.first { state.windows[$0]?.isSuspended == false }
        let label = ws.name ?? front.flatMap { state.windows[$0] }.map { appName(for: $0.pid) }
            ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)")
        return WorkspaceCard(
            id: ws.id,
            index: ws.index,
            label: label,
            isNamed: ws.name != nil,
            color: ws.color,
            layout: ws.layout,
            slots: existing?.slots ?? [],
            floatingCount: existing?.floatingCount ?? 0,
            windowCount: ws.windowOrder.count
        )
    }

    /// Lightweight focus-only update: skips rebuilding cards/slots/menuBar/demoDesktop unless preview surfaces are open.
    func refreshFocusOnly() {
        let ui = stage
        if ui.overview.isOpen || ui.shelf.isVisible || state.stage.shelfPinned || ui.menuBar.isPanelShown {
            refreshUI(animated: true)
            return
        }
        guard let main = state.mainDisplay, let display = state.display(main),
              canShowStage, let active = state.activeWorkspace[main], let ws = state.workspace(active) else {
            ui.workspaceSurface.close()
            updateDimming()
            onChange?()
            return
        }
        if ws.name == nil {
            let front = ws.windowOrder.first { state.windows[$0]?.isSuspended == false }
            let expectedLabel = front.flatMap { state.windows[$0] }.map { appName(for: $0.pid) }
                ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)")
            if ui.model.card(active)?.label != expectedLabel {
                refreshUI(animated: true)
                return
            }
        }
        let focus = demo == nil ? observedFocus : state.focusedWindow
        let member = focus.flatMap { state.windows[$0] }
        let focusedPID = (member?.workspace == active && member?.isSuspended == false) ? member?.pid : nil
        let focusedWin = focusedPID == nil ? nil : focus
        if !ui.workspaceSurface.fastUpdateFocus(workspace: active, focusedPID: focusedPID,
                                                focusedWindow: focusedWin, expectedMemberCount: ws.windowOrder.count) {
            let hotkeys = cachedHotkeys
            let summaries = ui.model.cards.map {
                WorkspaceSummary(id: $0.id, index: $0.index, name: $0.label, color: $0.color,
                                 layout: $0.layout, windowCount: $0.windowCount, hotkey: hotkeys[$0.id],
                                 isActive: $0.id == active)
            }
            let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: focus,
                                                        appName: appName(for:), workspaces: summaries)
            ui.workspaceSurface.show(content, visibleFrame: display.visibleFrame, settings: state.stage, demo: demo != nil)
        }
        updateDimming()
        onChange?()
    }

    /// Restore a hidden or minimized document before asking the normal placement path to focus it.
    func selectTaskWindow(_ id: WindowID) {
        guard let window = state.windows[id], state.isActive(window.workspace), !window.isFullscreen else { return }
        if window.isAppHidden {
            guard tracker.application(for: window.pid)?.unhide() == true else { return }
            state.setAppHidden(pid: window.pid, false)
        }
        if window.isMinimized {
            guard tracker.element(for: id)?.setBool(kAXMinimizedAttribute, false) == true else { return }
            supervisor.invalidate(id)
            state.setMinimized(id, false)
        }
        commit(state.focusWindow(id))
    }

    func card(for ws: Workspace, in area: CGRect) -> WorkspaceCard {
        let slots = slots(for: ws, in: area, onScreen: false)
        let front = ws.windowOrder.first { state.windows[$0]?.isSuspended == false }
        let label = ws.name ?? front.flatMap { state.windows[$0] }.map { appName(for: $0.pid) } ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)")
        return WorkspaceCard(id: ws.id, index: ws.index, label: label, isNamed: ws.name != nil, color: ws.color, layout: ws.layout,
                             slots: slots, floatingCount: state.floatingWindows(in: ws.id).count, windowCount: ws.windowOrder.count)
    }

    /// The windows of a workspace, back to front. On screen a deck shows only its front card, the
    /// band above it drawn by its own panel; in a thumbnail the cards behind peek out where their
    /// edges are in the band, narrower and darker the deeper they lie.
    func slots(for ws: Workspace, in area: CGRect, onScreen: Bool) -> [SlotModel] {
        var frames = state.placedFrames(in: ws.id)
        var order = state.previewOrder(of: ws.id)
        var shades: [WindowID: Float] = [:]
        let deck = state.deck(of: ws.id)
        if let front = deck.first, let frame = frames[front] {
            let behind = onScreen ? [] : Array(deck.dropFirst().prefix(WindowStack.maxVisiblePeeking))
            if let band = state.deckBand(of: ws.id) {
                for (offset, id) in behind.enumerated() {
                    let inset = CGFloat(min(offset + 1, 4)) * min(12, band.width * 0.023)
                    let y = band.maxY - CGFloat(offset + 1) * WindowStack.peekHeight
                    frames[id] = CGRect(x: band.minX + inset, y: y, width: band.width - 2 * inset, height: frame.maxY - y)
                    shades[id] = min(0.18 + 0.06 * Float(offset), 0.42)
                }
            }
            order.removeAll { deck.contains($0) }
            let firstFloating = order.firstIndex { state.windows[$0]?.isSuspended == false } ?? order.endIndex
            order.insert(contentsOf: behind.reversed() + [front], at: firstFloating)
        }
        return order.compactMap { id -> SlotModel? in
            guard let window = state.windows[id], let f = frames[id],
                  !onScreen || (!window.isSuspended && state.isVisible(id)) else { return nil }
            let rect = CGRect(x: (f.minX - area.minX) / area.width, y: (f.minY - area.minY) / area.height,
                              width: f.width / area.width, height: f.height / area.height)
            return SlotModel(id: id, rect: rect, pid: window.pid, shade: shades[id] ?? 0)
        }
    }

    func currentNotices() -> [PanelState.Notice] {
        guard demo == nil else { return [] }
        var notices: [PanelState.Notice] = []
        if !Permissions.hasAccessibility {
            notices.append(.init(text: tr("Accessibility permission is required to manage windows. Click to grant.",
                                          "需要“辅助功能”权限才能管理窗口，点按授权。"), symbol: "hand.raised.fill", action: "accessibility"))
        }
        if Permissions.systemStageManagerEnabled {
            notices.append(.init(text: tr("Stage Manager is on. Turn it off to avoid conflicts.",
                                          "系统“台前调度”已开启，请关闭以免冲突。"), symbol: "exclamationmark.triangle.fill", action: ""))
        }
        return notices
    }

    // MARK: Hold ⌥ and ⌃⌥

    func modifiersChanged(_ held: ModifierWatcher.Held) {
        let ui = stage
        guard !shortcutsPaused else { return }
        switch held {
        case .option:
            ui.fanTimer?.cancel()
            // Letting go of ⌃ first ends a fan held with ⌃⌥.
            if ui.fan.isOpen, ui.fanHeldByKeys {
                commitFan()
                return
            }
            guard state.stage.overviewKey == .option, !ui.overview.isOpen, !ui.fan.isOpen, canShowStage else { return }
            ui.overviewTimer?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.openOverview() }
            ui.overviewTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + state.stage.holdDelay, execute: work)
        case .controlOption:
            ui.overviewTimer?.cancel()
            guard state.stage.fanDeckOnHold, !ui.overview.isOpen, !ui.fan.isOpen, let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }),
                  state.deck(of: active).count > 1 else { return }
            ui.fanTimer?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.openFan(heldByKeys: true) }
            ui.fanTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + state.stage.holdDelay, execute: work)
        case .none, .other, .controlOptionWithOtherModifiers:
            ui.overviewTimer?.cancel()
            ui.fanTimer?.cancel()
            if held == .none, ui.overview.isOpen { commitOverview() }
            if held != .controlOptionWithOtherModifiers, ui.fan.isOpen, ui.fanHeldByKeys { commitFan() }
        }
    }

    /// Windows can be shown and moved: tracking runs, or the demo.
    var canShowStage: Bool { demo != nil || trackingStarted }

    func openOverview() {
        guard let main = state.mainDisplay, let screen = state.display(main)?.frame, !stage.overview.isOpen else { return }
        ensureStageCardsFresh()
        stage.shelf.hide()
        stage.splitHandle.hide()
        stage.overview.open(on: screen, selecting: state.activeWorkspace[main])
        updateDimming(animated: false)
        updatePointerMonitor()
        let step = { [weak self] (offset: Int) in self?.stepOverview(by: offset) }
        stage.transientKeys.register([
            KeyCombo(key: "left", modifiers: [.option]): { step(-1) },
            KeyCombo(key: "right", modifiers: [.option]): { step(1) },
            KeyCombo(key: "up", modifiers: [.option]): { step(-1) },
            KeyCombo(key: "down", modifiers: [.option]): { step(1) },
            KeyCombo(key: "escape", modifiers: [.option]): { [weak self] in self?.closeOverview() },
            KeyCombo(key: "return", modifiers: [.option]): { [weak self] in self?.commitOverview() },
        ])
    }

    func stepOverview(by offset: Int) {
        let cards = stage.model.cards
        guard !cards.isEmpty, let i = cards.firstIndex(where: { $0.id == stage.overview.overview.selected }) else { return }
        stage.overview.select(cards[min(max(i + offset, 0), cards.count - 1)].id)
    }

    func closeOverview() {
        guard stage.overview.isOpen else { return }
        stage.overview.close()
        stage.transientKeys.unregisterAll()
        updateDimming(animated: true)
        updatePointerMonitor()
    }

    func commitOverview() {
        guard stage.overview.isOpen else { return }
        let target = stage.overview.overview.selected
        closeOverview()
        if let target { select(target) }
    }

    func openFan(heldByKeys: Bool = false) {
        guard let main = state.mainDisplay, let screen = state.display(main)?.frame, let area = state.availableFrame(for: main),
              let active = state.activeWorkspace[main], !stage.fan.isOpen else { return }
        let deck = state.deck(of: active)
        guard deck.count > 1 else { return }
        stage.fanWorkspace = active
        let cards = deck.compactMap { id -> FanModel.Card? in
            guard let window = state.windows[id] else { return nil }
            return FanModel.Card(id: id, app: appName(for: window.pid), title: title(of: id), pid: window.pid)
        }
        // The cards fan out from where the front window is, below the band.
        let accent = state.workspace(active)?.color ?? StageColor.palette[0]
        stage.fan.open(cards, heldByKeys: heldByKeys, screen: screen, area: state.placedFrame(of: deck[0]) ?? area,
                       accent: accent, icon: { [weak self] in self?.icon(for: $0) })
        updateDimming(animated: false)
        updatePointerMonitor()
        registerHotkeys()
        refreshTitlesAsync(for: deck)
    }

    func commitFan() {
        guard stage.fan.isOpen else { return }
        let index = stage.fan.fan.selected
        let cards = stage.fan.fan.cards
        let pid = cards.indices.contains(index) ? cards[index].pid : nil
        // An app may have changed documents while its card was highlighted.
        let id = stage.fanWorkspace.flatMap { state.deck(of: $0).first { state.windows[$0]?.pid == pid } }
        stage.fanWorkspace = nil
        stage.fan.close(choosing: index)
        updatePointerMonitor()
        registerHotkeys()
        if let id {
            commit(state.bringToFront(id)) { [weak self] in self?.stage.fan.placed() }
        } else {
            stage.fan.placed()
            updateDimming(animated: true)
        }
    }

    func cancelFan() {
        guard stage.fan.isOpen else { return }
        stage.fanWorkspace = nil
        stage.fan.close(choosing: 0)
        stage.fan.placed()
        updateDimming(animated: true)
        updatePointerMonitor()
        registerHotkeys()
    }

    /// Commands arriving while the overview or the fan is open move their selection instead.
    /// Returns true when the command was used up.
    func routeToOpenSurface(_ command: Command, shortcut: KeyCombo?) -> Bool {
        let ui = stage
        if ui.overview.isOpen {
            switch command {
            case .switchTo(let id): ui.overview.select(id)
            case .switchNext: stepOverview(by: 1)
            case .switchPrevious: stepOverview(by: -1)
            case .backAndForth: ui.overview.select(ui.model.previousID)
            default: return false
            }
            return true
        }
        if case .focus(let direction) = command, !ui.fan.isOpen, direction == .up || direction == .down,
           shortcut == KeyCombo(key: direction.rawValue, modifiers: [.control, .option]),
           state.stage.fanDeckOnHold, ui.modifiers.held == .controlOption, canShowStage,
           let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), state.deck(of: active).count > 1 {
            // ↑ ↓ with ⌃⌥ held fan the deck out at once and look through it; letting go picks.
            ui.overviewTimer?.cancel()
            ui.fanTimer?.cancel()
            openFan(heldByKeys: true)
            if ui.fan.isOpen {
                ui.fan.step(direction == .up ? -1 : 1)
                return true
            }
        }
        if ui.fan.isOpen {
            switch command {
            case .focus(.up), .focus(.left), .previousDeckApp: ui.fan.step(-1)
            case .focus(.down), .focus(.right), .nextDeckApp: ui.fan.step(1)
            default:
                cancelFan()
                return false
            }
            return true
        }
        // A quick ⌥N or ⌃⌥↑ acts at once; the hold it started is not one.
        ui.overviewTimer?.cancel()
        ui.fanTimer?.cancel()
        return false
    }

    func toast(_ text: String, symbol: String? = nil) {
        guard let main = state.mainDisplay, let display = state.display(main) else { return }
        let taskbarTop = StageGeometry.taskbarFrame(visibleFrame: display.visibleFrame).minY
        stage.toast.show(text, symbol: symbol, centeredOn: display.visibleFrame.midX, bottom: taskbarTop - 8)
    }

    // MARK: Dragging windows

    /// The pointer moved while a window is dragged: near the top the shelf drops down as a drop
    /// target; over another tiled window its drop zones show.
    func dragMoved(_ id: WindowID, at point: CGPoint) {
        guard let main = state.mainDisplay, let visible = state.display(main)?.visibleFrame else { return }
        let ui = stage
        let nearTop = point.y < visible.minY + 44
        if nearTop || (ui.shelfDrop && ui.shelf.contains(point)) {
            if !ui.shelfDrop {
                ensureStageCardsFresh()
                ui.shelfDrop = true
                ui.shelf.show(.drop)
            }
            let hot = ui.shelf.workspace(at: point, in: ui.model.cards)
            ui.shelf.setHot(hot == state.windows[id]?.workspace ? nil : hot)
            ui.dropZones.hide()
            return
        }
        if ui.shelfDrop {
            ui.shelfDrop = false
            ui.shelf.setHot(nil)
            ui.shelf.hide(after: 0.15)
        }
        if let target = state.dropTarget(for: id, at: point), let ws = state.windows[id].flatMap({ state.workspace($0.workspace) }) {
            ui.dropZones.show(over: target.frame, zone: target.zone, allowsSides: ws.layout == .bsp)
        } else {
            ui.dropZones.hide()
        }
    }

    /// The drag ended. Returns true when the window was dropped on the shelf and moved.
    func dragEnded(_ id: WindowID) -> Bool {
        let ui = stage
        ui.dropZones.hide()
        guard ui.shelfDrop else { return false }
        ui.shelfDrop = false
        let hot = ui.shelf.shelf.hot
        ui.shelf.setHot(nil)
        guard let hot, hot != state.windows[id]?.workspace else {
            ui.shelf.hide(after: 0.2)
            return false
        }
        flyAndMove(id, to: hot)
        return true
    }

    func flyAndMove(_ id: WindowID, to target: WorkspaceID) {
        guard let window = state.windows[id], let main = state.mainDisplay, let screen = state.display(main)?.frame else { return }
        ensureStageCardsFresh()
        let start = tracker.element(for: id)?.frame ?? state.placedFrame(of: id) ?? .zero
        let end = stage.shelf.thumbFrame(of: target, in: stage.model.cards) ?? start
        let label = stage.model.card(target)?.label ?? ""
        let app = appName(for: window.pid)
        let accent = state.workspace(target)?.color ?? StageColor.palette[0]
        commit(state.moveWindow(id, to: target, now: Date()))
        stage.flyer.fly(icon: icon(for: window.pid), from: start, to: end, screen: screen, accent: accent) { [weak self] in
            guard let self else { return }
            self.stage.shelf.bump(target)
            self.toast(tr("Moved \(app) to \(label)", "已将「\(app)」移至 \(label)"), symbol: "arrow.up.forward.app")
            self.stage.shelf.hide(after: 0.9)
        }
    }

    /// Free windows are followed while the button is down, for dropping them on the shelf.
    func beginFreeDrag(_ id: WindowID) {
        guard stage.freeDrag?.window != id else { return }
        stage.freeDrag?.timer.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackFreeDrag() }
        }
        RunLoop.main.add(timer, forMode: .common)
        stage.freeDrag = (id, timer)
    }

    func trackFreeDrag() {
        guard let drag = stage.freeDrag else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finishFreeDrag()
            return
        }
        dragMoved(drag.window, at: ScreenSpace.toAX(NSEvent.mouseLocation))
    }

    func finishFreeDrag() {
        guard let drag = stage.freeDrag else { return }
        drag.timer.invalidate()
        stage.freeDrag = nil
        if dragEnded(drag.window) {
            // Its new place is in the other workspace, not where the pointer left it.
            pendingFrames.removeValue(forKey: drag.window)?.cancel()
            userTouched.remove(drag.window)
        }
    }

    // MARK: Split lines

    func updatePointerMonitor() {
        let ui = stage
        let shouldMonitor: Bool = {
            guard !ui.overview.isOpen, !ui.fan.isOpen,
                  let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }),
                  let ws = state.workspace(active), ws.layout == .bsp else { return false }
            return ws.tree.windows.count > 1
        }()

        if !shouldMonitor || cachedSplits == nil {
            cancelPendingPointerMove()
        }
        if shouldMonitor {
            if ui.mouseMonitor == nil {
                ui.mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pointerMoved() }
                }
            }
        } else {
            ui.splitPointerBounds = .null
            if let monitor = ui.mouseMonitor {
                NSEvent.removeMonitor(monitor)
                ui.mouseMonitor = nil
            }
            if ui.splitHandle.split != nil, !ui.splitHandle.isDragging {
                ui.splitHandle.hide(after: 0.15)
            }
        }
    }

    func cancelPendingPointerMove() {
        stage.pointerThrottleWork?.cancel()
        stage.pointerThrottleWork = nil
    }

    func pointerMoved() {
        pointerMoved(fromTrailingTimer: false)
    }

    private func pointerMoved(fromTrailingTimer: Bool) {
        let handle = stage.splitHandle
        guard !handle.isDragging else {
            cancelPendingPointerMove()
            return
        }
        let now = ContinuousClock.now
        if !fromTrailingTimer, cachedSplits != nil {
            let elapsed = stage.lastPointerMoveTime.duration(to: now)
            if elapsed < .milliseconds(16) {
                if stage.pointerThrottleWork == nil {
                    let remaining = .milliseconds(16) - elapsed
                    let delay = max(0.001, Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18)
                    let work = DispatchWorkItem { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.stage.pointerThrottleWork = nil
                            self.pointerMoved(fromTrailingTimer: true)
                        }
                    }
                    stage.pointerThrottleWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
                return
            }
        }
        cancelPendingPointerMove()
        guard NSEvent.pressedMouseButtons == 0, !stage.overview.isOpen, !stage.fan.isOpen,
              let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }),
              let ws = state.workspace(active), ws.layout == .bsp else {
            if handle.split != nil { handle.hide(after: 0.2) }
            return
        }
        stage.lastPointerMoveTime = now

        let splits: [BSPSplit]
        if let cachedSplits, cachedSplits.workspace == active {
            splits = cachedSplits.splits
        } else {
            let computed = state.splits(in: active)
            cachedSplits = (active, computed)
            var bounds = CGRect.null
            for split in computed {
                bounds = bounds.union(split.divider.insetBy(dx: -10, dy: -10))
            }
            stage.splitPointerBounds = bounds
            splits = computed
        }
        guard !splits.isEmpty else {
            if handle.split != nil { handle.hide(after: 0.15) }
            return
        }
        let point = stage.currentPointerLocation()
        if handle.split == nil && !stage.splitPointerBounds.isNull && !stage.splitPointerBounds.contains(point) {
            return
        }
        if let split = splits.first(where: { $0.divider.insetBy(dx: -3, dy: -3).contains(point) }) {
            handle.show(split, accent: ws.color)
        } else if let shown = handle.split, !shown.divider.insetBy(dx: -10, dy: -10).contains(point) {
            handle.hide(after: 0.25)
        }
    }

    func dragSplit(_ split: BSPSplit, to point: CGPoint) {
        cancelPendingPointerMove()
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }) else { return }
        let ratio = split.ratio(at: point, gap: CGFloat(state.layout.innerGap))
        if splitBaseline == nil { splitBaseline = state.workspace(active)?.tree }
        guard state.setSplitRatio(in: active, at: split.path, to: ratio, from: splitBaseline) else { return }
        cachedSplits = nil
        if let moved = state.splits(in: active).first(where: { $0.path == split.path }) { stage.splitHandle.follow(moved) }
        reflowWorkspace(active)
        stage.stageCardsDirty = true
        if let desktop = stage.demoDesktop, let main = state.mainDisplay, let display = state.display(main),
           let area = state.availableFrame(for: main), let ws = state.workspace(active) {
            let glassFrame = StageGeometry.workspaceGlassFrame(visibleFrame: display.visibleFrame, settings: state.stage)
            desktop.show(slots: slots(for: ws, in: area, onScreen: true), screen: display.frame, area: area,
                         glassFrame: glassFrame, wallpaper: stage.wallpaper, tint: ws.color, corner: 14, animated: false)
        }
    }

    func splitDragEnded() {
        splitBaseline = nil
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }) else { return }
        state.workspace(active)?.windowOrder.forEach { supervisor.invalidate($0) }
        commit(.init(layoutChanged: true))
    }

    func balanceSplit(_ split: BSPSplit) {
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }),
              state.setSplitRatio(in: active, at: split.path, to: 0.5) else { return }
        if let moved = state.splits(in: active).first(where: { $0.path == split.path }) { stage.splitHandle.follow(moved) }
        commit(.init(layoutChanged: true))
    }

    // MARK: Settings

    func openSettings() {
        refreshSettings()
        stage.settings.show()
    }

    func refreshSettings() {
        stage.settings.model.load(config, warnings: warnings) { [weak self] in self?.describe($0) ?? "" }
    }

    /// Saved (the demo keeps it in memory) and applied at once.
    func updateSettings(_ change: (inout StoredSettings) -> Void) {
        SettingsStore.update(change)
        applySettings()
    }

    func writeWorkspaces(_ rows: [SettingsModel.WorkspaceRow]) {
        let workspaces = config.workspaces
        updateSettings { settings in
            settings.workspaces = rows.map { row in
                StoredSettings.WorkspaceEntry(name: row.name.isEmpty ? nil : row.name, layout: row.layout?.configName,
                                              color: row.color == .default(forIndex: row.index) ? nil : row.color.hex)
            }
            // By number, so renaming a workspace keeps its apps.
            settings.appRules = rows.flatMap { row in
                row.apps.map { StoredSettings.AppRule(bundleId: $0.bundleID, workspace: String(row.index), follow: $0.follow ? true : nil) }
            }
            if let hotkeys = settings.hotkeys {
                settings.hotkeys = ConfigLoader.hotkeyEntries(hotkeys, from: workspaces, keeping: rows.count)
            }
        }
    }

    func writeFloatRules(_ rows: [SettingsModel.FloatRow]) {
        updateSettings { settings in
            settings.floatRules = rows.map { StoredSettings.FloatRuleEntry(bundleId: $0.bundleID, title: $0.title) }
        }
    }

    /// Gives `command` exactly `combos`, taking them from any command that had them.
    func setShortcuts(_ combos: [KeyCombo], for command: Command) {
        let bindings = config.hotkeys.filter { $0.command != command && !combos.contains($0.combo) }
            + combos.map { HotkeyBinding(combo: $0, command: command) }
        let workspaces = config.workspaces
        updateSettings { $0.hotkeys = ConfigLoader.hotkeyEntries(for: bindings, workspaces: workspaces) }
    }

    /// The command as the shortcuts list names it.
    func describe(_ command: Command) -> String {
        let name = { (id: WorkspaceID) in self.state.workspace(id)?.name ?? tr("Workspace \(self.state.workspace(id)?.index ?? 0)", "工作区 \(self.state.workspace(id)?.index ?? 0)") }
        switch command {
        case .switchTo(let id): return tr("Switch to \(name(id))", "切换到 \(name(id))")
        case .switchNext: return tr("Next workspace", "下一个工作区")
        case .switchPrevious: return tr("Previous workspace", "上一个工作区")
        case .previousDeckApp: return tr("Previous app", "上一个程序")
        case .nextDeckApp: return tr("Next app", "下一个程序")
        case .backAndForth: return tr("Back to previous workspace", "返回上一个工作区")
        case .moveWindow(let id): return tr("Move window to \(name(id))", "将窗口移至 \(name(id))")
        case .moveWindowAndFollow(let id): return tr("Move window to \(name(id)) and follow", "将窗口移至 \(name(id)) 并跟随")
        case .focus(let d): return tr("Focus \(d.rawValue)", "聚焦\(d.title)")
        case .swap(let d): return tr("Swap \(d.rawValue)", "与\(d.title)交换")
        case .resize(let step): return step == .grow ? tr("Grow split", "扩大分割") : tr("Shrink split", "缩小分割")
        case .balance: return tr("Balance splits", "均分所有分割")
        case .rotate: return tr("Rotate", "旋转")
        case .toggleLayout: return tr("Next layout", "切换布局")
        case .setLayout(let mode): return tr("Layout: \(mode.title)", "布局：\(mode.title)")
        case .toggleFloat: return tr("Float or tile window", "切换窗口浮动")
        }
    }
}

extension Direction {
    /// Chinese side name, used in the shortcuts list.
    var title: String {
        switch self {
        case .left: "左侧"
        case .right: "右侧"
        case .up: "上方"
        case .down: "下方"
        }
    }
}

extension Coordinator {
    /// `--demo --tour`: plays every gesture once, with a caption for each.
    func runTour() {
        let ids = state.workspaces.sorted { $0.index < $1.index }.map(\.id)
        guard ids.count >= 4 else { return }
        let steps: [(TimeInterval, () -> Void)] = [
            (0.0, { [weak self] in self?.toast(tr("Hold ⌥: view all workspaces", "按住 ⌥：一览所有工作区")) }),
            (0.6, { [weak self] in self?.openOverview() }),
            (1.4, { [weak self] in self?.stepOverview(by: 1) }),
            (0.7, { [weak self] in self?.stepOverview(by: 1) }),
            (1.0, { [weak self] in self?.commitOverview() }),
            (2.2, { [weak self] in self?.toast(tr("Hold ⌃⌥: fan out the deck", "按住 ⌃⌥：展开牌组")) }),
            (0.6, { [weak self] in self?.openFan() }),
            (1.3, { [weak self] in self?.stage.fan.step(1) }),
            (0.9, { [weak self] in self?.stage.fan.step(1) }),
            (1.1, { [weak self] in self?.commitFan() }),
            (1.6, { [weak self] in self?.toast(tr("Deck: windows stack like cards, titles peeking out", "牌组：窗口叠放如卡牌，露出的标题点按即可置前")) }),
            (2.2, { [weak self] in self?.toast(tr("Point at the menu bar dots: the shelf drops down", "指向菜单栏指示器：预览架落下")) }),
            (0.4, { [weak self] in self?.stage.shelf.show(.browse) }),
            (1.2, { [weak self] in self?.stage.shelf.setHot(ids[3]) }),
            (0.8, { [weak self] in
                self?.stage.shelf.setHot(nil)
                self?.stage.shelf.hide()
                self?.select(ids[3])
            }),
            (2.0, { [weak self] in self?.toast(tr("Quick ⌥1 switches straight back", "快速按 ⌥1 直接返回")) }),
            (0.6, { [weak self] in self?.select(ids[0]) }),
            (2.0, { [weak self] in self?.toast(tr("Layouts switch in place", "布局原地切换")) }),
            (0.5, { [weak self] in self?.perform(.setLayout(.float)) }),
            (1.4, { [weak self] in self?.perform(.setLayout(.bsp)) }),
        ]
        var delay: TimeInterval = 0
        for (wait, step) in steps {
            delay += wait
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { step() }
        }
    }
}
