import AppKit
import WorkspaceCore

/// Everything on screen that is not a window: the menu bar marks and panel, the shelf, the
/// overview, the switch curtain, the deck fan, drag and drop feedback, settings and onboarding.
@MainActor
final class StageSurfaces {
    let model: StageModel
    let menuBar: MenuBarController
    let shelf: ShelfController
    let overview: OverviewController
    let curtain: SwitchCurtain
    let fan: DeckFanController
    let toast = ToastController()
    let dropZones = DropZonesController()
    let splitHandle = SplitHandleController()
    let flyer: FlyController
    let deckBand = DeckBandController()
    let settings = SettingsWindowController()
    let onboarding = OnboardingController()
    let snapshot = ScreenSnapshot()
    let modifiers = ModifierWatcher()
    /// Keys that exist only while the overview or the deck fan is open.
    let transientKeys = HotkeyCenter(signature: OSType(0x4253_5454)) // "BSTT"
    var demoDesktop: DemoDesktop?

    var overviewTimer: DispatchWorkItem?
    var fanTimer: DispatchWorkItem?
    /// The fan was opened by holding ⌃⌥, so letting go chooses; opened from the panel it waits for a click.
    var fanHeldByKeys = false
    var curtainPending = false
    /// A window is being dragged over the shelf.
    var shelfDrop = false
    var freeDrag: (window: WindowID, timer: Timer)?
    var mouseMonitor: Any?
    /// Full-resolution desktop picture behind the curtain and the demo desktop.
    var wallpaper: CGImage?

    init(hub: PreviewHub) {
        model = StageModel(hub: hub)
        menuBar = MenuBarController(model: model)
        shelf = ShelfController(model: model)
        overview = OverviewController(model: model)
        curtain = SwitchCurtain(hub: hub)
        fan = DeckFanController(hub: hub)
        flyer = FlyController(hub: hub)
    }

    /// Our own overlays, left out of the picture the curtain shows.
    var ownWindowNumbers: [Int] {
        [overview.windowNumber, fan.windowNumber, toast.windowNumber, flyer.windowNumber, curtain.windowNumber, shelf.windowNumber]
    }

    var showsPreviews: Bool { shelf.isVisible || overview.isOpen || menuBar.isPanelShown }
}

extension Coordinator {
    // MARK: Setup

    func setUpStage() {
        let ui = stage
        ui.model.icon = { [weak self] pid in self?.icon(for: pid) }
        ui.shelf.shelf.onSelect = { [weak self] id in
            self?.stage.shelf.hide()
            self?.select(id)
        }
        ui.shelf.shelf.onMoveFocusedWindow = { [weak self] id in self?.perform(.moveWindow(id)) }
        ui.shelf.onVisibilityChange = { [weak self] in self?.updateCaptureSet() }
        ui.menuBar.onHover = { [weak self] inside in
            guard let self, !self.stage.overview.isOpen, !self.stage.menuBar.isPanelShown else { return }
            self.stage.shelf.pointerOnMarks(inside)
        }
        ui.menuBar.onPanelVisibilityChange = { [weak self] in
            if self?.stage.menuBar.isPanelShown == true { self?.stage.shelf.hide() }
            self?.updateCaptureSet()
        }
        ui.menuBar.actions = MenuBarActions(
            select: { [weak self] id in self?.select(id) },
            setLayout: { [weak self] mode in self?.perform(.setLayout(mode)) },
            setDim: { [weak self] on in self?.writeSetting(["dimInactiveWindows"], .bool(on)) },
            setLivePreview: { [weak self] on in self?.writeSetting(["shelf", "livePreview"], .bool(on)) },
            fanDeck: { [weak self] in self?.openFan() },
            notice: { action in
                switch action {
                case "accessibility": Permissions.openAccessibilitySettings()
                case "screen": Permissions.openScreenRecordingSettings()
                default: break
                }
            },
            openSettings: { [weak self] in self?.openSettings() },
            openConfig: { ConfigStore.reveal() },
            reloadConfig: { [weak self] in self?.reloadConfig() },
            toggleLaunchAtLogin: { [weak self] in self?.toggleLaunchAtLogin() },
            warnings: { [weak self] in self?.warnings ?? [] },
            quit: { NSApp.terminate(nil) })

        ui.overview.overview.onHover = { [weak self] id in self?.stage.overview.select(id) }
        ui.overview.overview.onCommit = { [weak self] id in
            self?.stage.overview.select(id)
            self?.commitOverview()
        }
        ui.overview.overview.onCancel = { [weak self] in self?.closeOverview() }

        ui.deckBand.model.onSelect = { [weak self] id in
            guard let self else { return }
            self.commit(self.state.bringToFront(id))
        }

        ui.fan.onPick = { [weak self] index in
            guard let self else { return }
            if index == self.stage.fan.fan.selected { self.commitFan() } else { self.stage.fan.select(index) }
        }

        ui.splitHandle.onDrag = { [weak self] split, point in self?.dragSplit(split, to: point) }
        ui.splitHandle.onDragEnded = { [weak self] in self?.splitDragEnded() }
        ui.splitHandle.onDoubleClick = { [weak self] split in self?.balanceSplit(split) }

        ui.settings.actions = SettingsActions(
            write: { [weak self] path, value in self?.writeSetting(path, value) },
            writeWorkspaces: { [weak self] rows in self?.writeWorkspaces(rows) },
            writeFloatRules: { [weak self] rows in self?.writeFloatRules(rows) },
            toggleLaunchAtLogin: { [weak self] in
                self?.toggleLaunchAtLogin()
                self?.refreshSettings()
            },
            openConfig: { ConfigStore.reveal() })
        ui.settings.model.isDemo = demo != nil
        if demo != nil { ui.settings.level = NSWindow.Level(rawValue: StageLevel.shelf.rawValue - 1) }

        ui.modifiers.onChange = { [weak self] held in self?.modifiersChanged(held) }
        ui.modifiers.onKeyDown = { [weak self] in
            self?.stage.overviewTimer?.cancel()
            self?.stage.fanTimer?.cancel()
        }
        ui.modifiers.start()

        ui.mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }

        if demo != nil {
            ui.demoDesktop = DemoDesktop(hub: hub)
        }
        if let main = state.mainDisplay {
            WallpaperCache.image(for: main, maxPixels: 2880) { [weak self] image in
                guard let self else { return }
                self.stage.wallpaper = image
                self.stage.model.wallpaper = self.state.stage.showsWallpaper ? image : nil
                self.refreshUI(animated: false)
            }
        }
        ui.snapshot.refresh()
        refreshSettings()
    }

    func tearDownStage() {
        stage.modifiers.stop()
        if let monitor = stage.mouseMonitor { NSEvent.removeMonitor(monitor) }
        stage.transientKeys.unregisterAll()
        stage.shelf.close()
        stage.demoDesktop?.close()
    }

    // MARK: Refresh

    /// Cards, shelf, menu bar and demo desktop follow the state.
    func refreshStage(animated: Bool) {
        guard let main = state.mainDisplay, let display = state.display(main), let area = state.availableFrame(for: main) else { return }
        let ui = stage
        let workspaces = state.workspaces(on: main).sorted { $0.index < $1.index }
        let cards = workspaces.map { card(for: $0, in: area) }
        var hotkeys: [WorkspaceID: String] = [:]
        for binding in config.hotkeys {
            if case .switchTo(let id) = binding.command, hotkeys[id] == nil { hotkeys[id] = binding.combo.description }
        }
        ui.model.windowCorner = 14
        if ui.model.wallpaper == nil, state.stage.showsWallpaper, let image = ui.wallpaper { ui.model.wallpaper = image }
        if !state.stage.showsWallpaper, ui.model.wallpaper != nil { ui.model.wallpaper = nil }
        ui.model.update(cards: cards, activeID: state.activeWorkspace[main], previousID: state.previousWorkspace[main],
                        aspect: area.width / max(area.height, 1), areaWidth: area.width, hotkeys: hotkeys,
                        animation: animated ? Motion.select : nil)

        if let band = state.shelfFrame(for: main) {
            ui.shelf.layout(band: band, count: cards.count, aspect: area.width / max(area.height, 1), pinned: state.stage.shelfPinned)
        }

        let active = state.activeWorkspace[main]
        let marks = cards.map { MarksView.Mark(color: $0.color, isActive: $0.id == active, isEmpty: $0.isEmpty) }
        ui.menuBar.update(marks, label: cards.first { $0.id == active }?.label ?? "")
        let panel = ui.menuBar.panel
        let notices = currentNotices()
        if panel.notices != notices { panel.notices = notices }
        let layout = active.flatMap(state.workspace)?.layout
        if panel.currentLayout != layout { panel.currentLayout = layout }
        if panel.dimEnabled != config.dim.enabled { panel.dimEnabled = config.dim.enabled }
        if panel.livePreview != state.stage.livePreview { panel.livePreview = state.stage.livePreview }
        panel.isDemo = demo != nil
        if panel.warningCount != warnings.count { panel.warningCount = warnings.count }
        let canFan = active.map { state.deck(of: $0).count > 1 } ?? false
        if panel.canFan != canFan { panel.canFan = canFan }

        if let desktop = ui.demoDesktop, let active, let ws = state.workspace(active) {
            // Under the curtain the simulated windows just take their places, as real ones do;
            // their own movement would show once the curtain lifts.
            desktop.show(slots: slots(for: ws, in: area, onScreen: true), screen: display.frame, area: area, wallpaper: ui.wallpaper,
                         icon: { [weak self] in self?.icon(for: $0) }, corner: 14, animated: animated && !ui.curtain.isRunning)
        }

        // The edges of the cards behind a deck's front window, in the band above it.
        if let active, let band = state.deckBand(of: active) {
            let cards = state.deck(of: active).dropFirst().compactMap { id -> DeckBandCard? in
                guard let window = state.windows[id] else { return nil }
                return DeckBandCard(id: id, icon: icon(for: window.pid), app: appName(for: window.pid), title: title(of: id))
            }
            ui.deckBand.show(cards, at: band, above: ui.demoDesktop.map { (StageLevel.demoDesktop, $0.windowNumber) })
        } else {
            ui.deckBand.hide()
        }
    }

    func card(for ws: Workspace, in area: CGRect) -> WorkspaceCard {
        let slots = slots(for: ws, in: area, onScreen: false)
        let front = ws.windowOrder.first { state.windows[$0]?.isSuspended == false }
        let label = ws.name ?? front.flatMap { state.windows[$0] }.map { appName(for: $0.pid) } ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)")
        return WorkspaceCard(id: ws.id, index: ws.index, label: label, isNamed: ws.name != nil, color: ws.color, layout: ws.layout,
                             slots: slots, floatingCount: state.floatingWindows(in: ws.id).count)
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
            let behind = onScreen ? [] : Array(deck.dropFirst())
            if let band = state.deckBand(of: ws.id) {
                for (offset, id) in behind.enumerated() {
                    let inset = CGFloat(min(offset + 1, 8)) * 14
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
            guard let window = state.windows[id], let f = frames[id] else { return nil }
            let rect = CGRect(x: (f.minX - area.minX) / area.width, y: (f.minY - area.minY) / area.height,
                              width: f.width / area.width, height: f.height / area.height)
            return SlotModel(id: id, rect: rect, pid: window.pid, status: window.isSuspended ? .minimized : hub.status(for: id),
                             shade: shades[id] ?? 0)
        }
    }

    /// Slots of a workspace for the curtain: as it will be on screen.
    func slots(of id: WorkspaceID) -> [SlotModel] {
        guard let ws = state.workspace(id), let area = state.area(of: id) else { return [] }
        return slots(for: ws, in: area, onScreen: true)
    }

    func currentNotices() -> [PanelState.Notice] {
        guard demo == nil else { return [] }
        var notices: [PanelState.Notice] = []
        if !Permissions.hasAccessibility {
            notices.append(.init(text: tr("Accessibility permission is needed to manage windows. Click to open Settings",
                                          "需要“辅助功能”权限来管理窗口，点按前往设置"), symbol: "hand.raised.fill", action: "accessibility"))
        }
        if !Permissions.hasScreenRecordingRecently {
            notices.append(.init(text: tr("Screen Recording permission is needed for previews and smooth switching. Click to open Settings",
                                          "需要“屏幕录制”权限来显示预览和流畅切换，点按前往设置"), symbol: "record.circle", action: "screen"))
        }
        if Permissions.systemStageManagerEnabled {
            notices.append(.init(text: tr("Stage Manager is on. Turn it off so it does not conflict with workspaces",
                                          "系统“台前调度”已开启，请关闭以免与工作区冲突"), symbol: "exclamationmark.triangle.fill", action: ""))
        }
        return notices
    }

    // MARK: Hold ⌥ and ⌃⌥

    func modifiersChanged(_ held: ModifierWatcher.Held) {
        let ui = stage
        switch held {
        case .option:
            // Letting go of ⌃ first ends a fan held with ⌃⌥.
            if ui.fan.isOpen, ui.fanHeldByKeys {
                commitFan()
                return
            }
            guard state.stage.overviewKey == .option, !ui.overview.isOpen, !ui.fan.isOpen, canShowStage else { return }
            ui.overviewTimer?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.openOverview() }
            ui.overviewTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        case .controlOption:
            ui.overviewTimer?.cancel()
            guard !ui.overview.isOpen, !ui.fan.isOpen, let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }),
                  state.deck(of: active).count > 1 else { return }
            ui.fanTimer?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.openFan() }
            ui.fanTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        case .none, .other:
            ui.overviewTimer?.cancel()
            ui.fanTimer?.cancel()
            if held == .none, ui.overview.isOpen { commitOverview() }
            if ui.fan.isOpen, ui.fanHeldByKeys { commitFan() }
        }
    }

    /// Windows can be shown and moved: tracking runs, or the demo.
    var canShowStage: Bool { demo != nil || trackingStarted }

    func openOverview() {
        guard let main = state.mainDisplay, let screen = state.display(main)?.frame, !stage.overview.isOpen else { return }
        stage.shelf.hide()
        stage.splitHandle.hide()
        // Previews of the workspace on screen are as old as the switch to it.
        outdatedPreviews.formUnion(state.workspace(state.activeWorkspace[main] ?? WorkspaceID(0))?.windowOrder ?? [])
        stage.overview.open(on: screen, selecting: state.activeWorkspace[main])
        let step = { [weak self] (offset: Int) in self?.stepOverview(by: offset) }
        stage.transientKeys.register([
            (KeyCombo(key: "left", modifiers: [.option]), { step(-1) }),
            (KeyCombo(key: "right", modifiers: [.option]), { step(1) }),
            (KeyCombo(key: "up", modifiers: [.option]), { step(-1) }),
            (KeyCombo(key: "down", modifiers: [.option]), { step(1) }),
            (KeyCombo(key: "escape", modifiers: [.option]), { [weak self] in self?.closeOverview() }),
            (KeyCombo(key: "return", modifiers: [.option]), { [weak self] in self?.commitOverview() }),
        ])
        updateCaptureSet()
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
        updateCaptureSet()
    }

    func commitOverview() {
        guard stage.overview.isOpen else { return }
        let target = stage.overview.overview.selected
        closeOverview()
        if let target { select(target) }
    }

    func openFan() {
        guard let main = state.mainDisplay, let screen = state.display(main)?.frame, let area = state.availableFrame(for: main),
              let active = state.activeWorkspace[main], !stage.fan.isOpen else { return }
        let deck = state.deck(of: active)
        guard deck.count > 1 else { return }
        stage.fanHeldByKeys = stage.modifiers.held == .controlOption
        let cards = deck.compactMap { id -> FanModel.Card? in
            guard let window = state.windows[id] else { return nil }
            return FanModel.Card(id: id, app: appName(for: window.pid), title: title(of: id), pid: window.pid)
        }
        // The cards fan out from where the front window is, below the band.
        stage.fan.open(cards, screen: screen, area: state.placedFrame(of: deck[0]) ?? area, icon: { [weak self] in self?.icon(for: $0) })
        stage.transientKeys.register([
            (KeyCombo(key: "escape", modifiers: [.control, .option]), { [weak self] in self?.cancelFan() }),
            (KeyCombo(key: "escape", modifiers: []), { [weak self] in self?.cancelFan() }),
            (KeyCombo(key: "return", modifiers: []), { [weak self] in self?.commitFan() }),
            (KeyCombo(key: "left", modifiers: []), { [weak self] in self?.stage.fan.step(-1) }),
            (KeyCombo(key: "right", modifiers: []), { [weak self] in self?.stage.fan.step(1) }),
            (KeyCombo(key: "up", modifiers: []), { [weak self] in self?.stage.fan.step(-1) }),
            (KeyCombo(key: "down", modifiers: []), { [weak self] in self?.stage.fan.step(1) }),
        ])
        updateCaptureSet()
    }

    func commitFan() {
        guard stage.fan.isOpen else { return }
        let index = stage.fan.fan.selected
        let id = stage.fan.fan.cards.indices.contains(index) ? stage.fan.fan.cards[index].id : nil
        stage.fan.close(choosing: index)
        stage.transientKeys.unregisterAll()
        if index != 0, let id {
            commit(state.bringToFront(id)) { [weak self] in self?.stage.fan.placed() }
        } else {
            stage.fan.placed()
        }
        updateCaptureSet()
    }

    func cancelFan() {
        guard stage.fan.isOpen else { return }
        stage.fan.close(choosing: 0)
        stage.fan.placed()
        stage.transientKeys.unregisterAll()
        updateCaptureSet()
    }

    /// Commands arriving while the overview or the fan is open move their selection instead.
    /// Returns true when the command was used up.
    func routeToOpenSurface(_ command: Command) -> Bool {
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
           ui.modifiers.held == .controlOption, canShowStage,
           let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), state.deck(of: active).count > 1 {
            // ↑ ↓ with ⌃⌥ held fan the deck out at once and look through it; letting go picks.
            ui.overviewTimer?.cancel()
            ui.fanTimer?.cancel()
            openFan()
            if ui.fan.isOpen {
                ui.fan.step(direction == .up ? -1 : 1)
                return true
            }
        }
        if ui.fan.isOpen {
            switch command {
            case .focus(.up), .focus(.left): ui.fan.step(-1)
            case .focus(.down), .focus(.right): ui.fan.step(1)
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

    // MARK: Switching behind the curtain

    /// Switches with the curtain: what was on screen recedes and the new workspace slides in, in
    /// workspace order, while the windows move underneath. Anything that changes no workspace on
    /// screen just commits.
    func switchAnimated(_ change: @escaping (inout WorkspaceState) -> Transition) {
        guard let main = state.mainDisplay, let display = state.display(main), let area = state.availableFrame(for: main) else {
            commit(change(&state))
            return
        }
        var probe = state
        _ = change(&probe)
        guard let from = state.activeWorkspace[main], let to = probe.activeWorkspace[main], from != to,
              canShowStage, demo != nil || Permissions.hasScreenRecordingRecently else {
            commit(change(&state))
            return
        }
        let scene = SwitchCurtain.Scene(screen: display.frame, area: area, wallpaper: stage.wallpaper,
                                        icon: { [weak self] in self?.icon(for: $0) }, corner: 14)
        let curtain = stage.curtain
        if curtain.isRunning || stage.curtainPending {
            commit(change(&state)) { [weak self] in
                guard let self, let target = self.state.activeWorkspace[main] else { return }
                self.liftCurtainWhenSettled(target)
            }
            if let now = state.activeWorkspace[main], now != curtain.target {
                curtain.retarget(to: slots(of: now), workspace: now, scene: scene)
            }
            return
        }
        stage.curtainPending = true
        let begin = { [weak self] (source: CurtainSource?) in
            guard let self else { return }
            self.stage.curtainPending = false
            guard let source else {
                self.commit(change(&self.state))
                return
            }
            curtain.cover(with: source, scene: scene)
            let before = self.state.workspace(self.state.activeWorkspace[main] ?? from)?.index ?? 0
            let transition = change(&self.state)
            let target = self.state.activeWorkspace[main] ?? to
            let after = self.state.workspace(target)?.index ?? 0
            self.commit(transition) { [weak self] in self?.liftCurtainWhenSettled(target) }
            curtain.slide(to: self.slots(of: target), workspace: target, direction: after >= before ? 1 : -1, scene: scene)
        }
        if demo != nil {
            begin(.composite(slots(of: from)))
        } else {
            stage.snapshot.capture(display: main, excluding: stage.ownWindowNumbers) { image in
                begin(image.map(CurtainSource.image))
            }
        }
    }

    /// The curtain stays until every window of the new workspace stopped moving: apps apply sizes
    /// on their own time, and the checks that follow a placement correct them. Lifting it after
    /// the first pass would show windows still finding their size.
    func liftCurtainWhenSettled(_ target: WorkspaceID) {
        whenSettled(target) { [weak self] in self?.stage.curtain.placementsFinished() }
    }

    /// Runs `body` once every window shown in the workspace stopped moving, or after a second.
    func whenSettled(_ target: WorkspaceID, deadline: Date = Date().addingTimeInterval(1.0), _ body: @escaping () -> Void) {
        let windows = state.workspace(target)?.windowOrder.filter { state.isVisible($0) } ?? []
        if windows.allSatisfy(supervisor.isSettled) || Date() > deadline {
            // One more frame for the apps to draw at their new size.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: body)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.whenSettled(target, deadline: deadline, body)
        }
    }

    func toast(_ text: String, symbol: String? = nil) {
        guard let main = state.mainDisplay, let display = state.display(main) else { return }
        stage.toast.show(text, symbol: symbol, centeredOn: display.visibleFrame.midX, bottom: display.visibleFrame.maxY)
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
                ui.shelfDrop = true
                ui.shelf.show(.drop)
                // A fresh picture of the window to fly into the card.
                outdatedPreviews.insert(id)
                updateCaptureSet(extraStill: id)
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
        let start = tracker.element(for: id)?.frame ?? state.placedFrame(of: id) ?? .zero
        let end = stage.shelf.thumbFrame(of: target, in: stage.model.cards) ?? start
        let label = stage.model.card(target)?.label ?? ""
        let app = appName(for: window.pid)
        commit(state.moveWindow(id, to: target, now: Date()))
        stage.flyer.fly(id, icon: icon(for: window.pid), from: start, to: end, screen: screen) { [weak self] in
            guard let self else { return }
            self.stage.shelf.bump(target)
            self.toast(tr("Moved \(app) to \(label)", "已把「\(app)」移到 \(label)"), symbol: "arrow.up.forward.app")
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

    func pointerMoved() {
        let handle = stage.splitHandle
        guard !handle.isDragging else { return }
        guard NSEvent.pressedMouseButtons == 0, !stage.overview.isOpen, !stage.fan.isOpen,
              let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }) else {
            handle.hide(after: 0.2)
            return
        }
        let point = ScreenSpace.toAX(NSEvent.mouseLocation)
        if let split = state.splits(in: active).first(where: { $0.divider.insetBy(dx: -3, dy: -3).contains(point) }) {
            handle.show(split)
        } else if let shown = handle.split, !shown.divider.insetBy(dx: -10, dy: -10).contains(point) {
            handle.hide(after: 0.25)
        }
    }

    func dragSplit(_ split: BSPSplit, to point: CGPoint) {
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }) else { return }
        let ratio = split.ratio(at: point, gap: CGFloat(state.layout.innerGap))
        guard state.setSplitRatio(in: active, at: split.path, to: ratio) else { return }
        if let moved = state.splits(in: active).first(where: { $0.path == split.path }) { stage.splitHandle.follow(moved) }
        reflowWorkspace(active)
        refreshUI(animated: false)
    }

    func splitDragEnded() {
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

    /// Saved to the config file (the demo keeps it in memory) and applied at once.
    func writeSetting(_ path: [String], _ value: ConfigValue) {
        apply(ConfigStore.set(path, to: value))
    }

    func writeWorkspaces(_ rows: [SettingsModel.WorkspaceRow]) {
        let entries: [ConfigValue] = rows.map { row in
            var members: [(String, ConfigValue)] = []
            if !row.name.isEmpty { members.append(("name", .string(row.name))) }
            if let layout = row.layout { members.append(("layout", .string(layout.configName))) }
            if row.color != .default(forIndex: row.index) { members.append(("color", .string(row.color.hex))) }
            return .object(members)
        }
        let rules: [ConfigValue] = rows.flatMap { row in
            row.apps.map { app -> ConfigValue in
                var members: [(String, ConfigValue)] = [("bundleId", .string(app.bundleID)),
                                                        ("workspace", .string(row.name.isEmpty ? String(row.index) : row.name))]
                if app.follow { members.append(("follow", .bool(true))) }
                return .object(members)
            }
        }
        apply(ConfigStore.edit([
            { ConfigEditor.setting(["workspaces"], to: .array(entries), in: $0) },
            { ConfigEditor.setting(["appRules"], to: .array(rules), in: $0) },
        ]))
    }

    func writeFloatRules(_ rows: [SettingsModel.FloatRow]) {
        let rules: [ConfigValue] = rows.map { row in
            .object([("bundleId", .string(row.bundleID))] + (row.title.map { [("title", ConfigValue.string($0))] } ?? []))
        }
        apply(ConfigStore.set(["floatRules"], to: .array(rules)))
    }

    private func apply(_ saved: Bool) {
        guard saved else {
            warnings.append(tr("Setting not saved: cannot write the config file", "设置未保存：无法写入配置文件"))
            refreshSettings()
            onChange?()
            return
        }
        configWatcher?.noteWritten()
        reloadConfig()
    }

    /// The command as the shortcuts list names it.
    func describe(_ command: Command) -> String {
        let name = { (id: WorkspaceID) in self.state.workspace(id)?.name ?? tr("Workspace \(self.state.workspace(id)?.index ?? 0)", "工作区 \(self.state.workspace(id)?.index ?? 0)") }
        switch command {
        case .switchTo(let id): return tr("Go to \(name(id))", "切换到 \(name(id))")
        case .switchNext: return tr("Next workspace", "下一个工作区")
        case .switchPrevious: return tr("Previous workspace", "上一个工作区")
        case .backAndForth: return tr("Back to the previous workspace", "回到上一个工作区")
        case .moveWindow(let id): return tr("Move window to \(name(id))", "把窗口移到 \(name(id))")
        case .moveWindowAndFollow(let id): return tr("Move window to \(name(id)) and follow", "把窗口移到 \(name(id)) 并跟过去")
        case .focus(let d): return tr("Focus \(d.rawValue)", "焦点移到\(d.title)")
        case .swap(let d): return tr("Swap \(d.rawValue)", "与\(d.title)交换")
        case .resize(let step): return step == .grow ? tr("Grow split", "扩大分割") : tr("Shrink split", "缩小分割")
        case .balance: return tr("Even out splits", "均分所有分割")
        case .rotate: return tr("Rotate", "旋转")
        case .toggleLayout: return tr("Next layout", "切换布局")
        case .setLayout(let mode): return tr("Layout: \(mode.title)", "布局：\(mode.title)")
        case .toggleFloat: return tr("Float or tile window", "浮动或平铺窗口")
        }
    }
}

extension Direction {
    /// Chinese side name, used in the shortcuts list.
    var title: String {
        switch self {
        case .left: "左边"
        case .right: "右边"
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
            (0.0, { [weak self] in self?.toast(tr("Hold ⌥: every workspace in a row", "按住 ⌥：所有工作区排成一排")) }),
            (0.6, { [weak self] in self?.openOverview() }),
            (1.4, { [weak self] in self?.stepOverview(by: 1) }),
            (0.7, { [weak self] in self?.stepOverview(by: 1) }),
            (1.0, { [weak self] in self?.commitOverview() }),
            (2.2, { [weak self] in self?.toast(tr("Hold ⌃⌥: the deck fans out", "按住 ⌃⌥：牌组展开")) }),
            (0.6, { [weak self] in self?.openFan() }),
            (1.3, { [weak self] in self?.stage.fan.step(1) }),
            (0.9, { [weak self] in self?.stage.fan.step(1) }),
            (1.1, { [weak self] in self?.commitFan() }),
            (1.6, { [weak self] in self?.toast(tr("The tag on the title bar counts the cards", "标题栏上的小标签写着牌组有几张")) }),
            (2.2, { [weak self] in self?.toast(tr("Point at the menu bar dots: the shelf drops down", "指向菜单栏的小点：预览架落下")) }),
            (0.4, { [weak self] in self?.stage.shelf.show(.browse) }),
            (1.2, { [weak self] in self?.stage.shelf.setHot(ids[3]) }),
            (0.8, { [weak self] in
                self?.stage.shelf.setHot(nil)
                self?.stage.shelf.hide()
                self?.select(ids[3])
            }),
            (2.0, { [weak self] in self?.toast(tr("A quick ⌥1 goes straight back", "快速按 ⌥1 直接回去")) }),
            (0.6, { [weak self] in self?.select(ids[0]) }),
            (2.0, { [weak self] in self?.toast(tr("Layouts change in place", "布局原地切换")) }),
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
