import AppKit
import WorkspaceCore

@MainActor
final class StageSurfaces {
    let appearance = StageAppearance.shared, model = StageModel()
    let menuBar: MenuBarController, shelf: ShelfController, overview: OverviewController, fan: DeckFanController
    let toast: ToastController, dropZones: DropZonesController, splitHandle = SplitHandleController()
    let flyer: FlyController, deckBand: DeckBandController, workspaceSurface: WorkspaceSurfaceController
    let settings = SettingsWindowController(), onboarding = OnboardingController()
    let modifiers = ModifierWatcher(), transientKeys = HotkeyCenter(signature: OSType(0x4253_5454))
    var demoDesktop: DemoDesktop?, overviewTimer: DispatchWorkItem?, fanTimer: DispatchWorkItem?
    var fanHeldByKeys: Bool { fan.fan.heldByKeys }
    var fanWorkspace: WorkspaceID?, shelfDrop = false, freeDrag: (window: WindowID, timer: Timer)?
    var mouseMonitor: Any?, stageCardsDirty = true, splitPointerBounds: CGRect = .null
    var lastPointerMoveTime: ContinuousClock.Instant = .now - .seconds(1), pointerThrottleWork: DispatchWorkItem?
    var currentPointerLocation: () -> CGPoint = { ScreenSpace.toAX(NSEvent.mouseLocation) }, wallpaper: CGImage?

    init() {
        menuBar = MenuBarController(model: model, appearance: appearance); shelf = ShelfController(model: model, appearance: appearance)
        overview = OverviewController(model: model, appearance: appearance); fan = DeckFanController(appearance: appearance)
        toast = ToastController(appearance: appearance); dropZones = DropZonesController(appearance: appearance)
        flyer = FlyController(appearance: appearance); deckBand = DeckBandController(appearance: appearance)
        workspaceSurface = WorkspaceSurfaceController(appearance: appearance)
    }
}

extension Coordinator {
    func setUpStage() {
        let ui = stage
        ui.appearance.onChange = { [weak ui] in ui?.splitHandle.updateAppearance(); ui?.workspaceSurface.updateAppearance(); ui?.demoDesktop?.updateAppearance() }
        ui.appearance.onContainerChange = { [weak ui] in ui?.workspaceSurface.updateContainerAppearance(); ui?.demoDesktop?.updateAppearance() }
        ui.model.icon = { [weak self] in self?.icon(for: $0) }
        let s = ui.workspaceSurface.model
        s.icon = ui.model.icon; s.title = { [weak self] in self?.title(of: $0) }; s.prepareTitles = { [weak self] in self?.prepareTitlesForDisplay($0) }
        s.select = { [weak self] in self?.selectTaskWindow($0) }; s.setLayout = { [weak self] in self?.perform(.setLayout($0)) }
        s.switchWorkspace = { [weak self] in self?.select($0) }; s.moveWindow = { [weak self] id, ws in if let self { self.invalidatePendingSystemClicks(); self.commit(self.state.moveWindow(id, to: ws, now: Date())) } }; s.openOverview = { [weak self] in self?.openOverview() }
        s.toggleZoom = { [weak self] in self?.toggleZoom(allowFallback: true) }
        s.zoomWindow = { [weak self] id in self?.toggleZoom(target: id) }
        ui.shelf.shelf.onSelect = { [weak self] id in self?.stage.shelf.hide(); self?.select(id) }
        ui.shelf.shelf.onMoveFocusedWindow = { [weak self] in self?.perform(.moveWindow($0)) }
        ui.shelf.onBeforeShow = { [weak self] in self?.ensureStageCardsFresh() }; ui.shelf.stepsBehindCovers = demo == nil
        ui.menuBar.onHover = { [weak self] inside in
            guard let self, !self.stage.overview.isOpen, !self.stage.menuBar.isPanelShown else { return }
            guard self.config.stage.menuBarHoverEnabled else {
                self.stage.shelf.pointerOnMarks(false)
                return
            }
            if inside { self.ensureStageCardsFresh() }
            self.stage.shelf.pointerOnMarks(inside)
        }
        ui.menuBar.onPanelVisibilityChange = { [weak self] in
            guard let self, self.stage.menuBar.isPanelShown else { return }
            self.ensureStageCardsFresh(); self.stage.shelf.hide(); self.refreshNotices()
            self.stage.menuBar.panel.presets = self.workspacePresets()
            if self.stage.menuBar.panel.notices != self.cachedNotices { self.stage.menuBar.panel.notices = self.cachedNotices }
        }
        ui.menuBar.actions = MenuBarActions(
            select: { [weak self] in self?.select($0) }, setLayout: { [weak self] in self?.perform(.setLayout($0)) },
            setDim: { [weak self] on in self?.updateSettings { $0.dimInactiveWindows = on } },
            setShelfPinned: { [weak self] on in self?.updateSettings { $0.shelf[orNew: .init()].pinned = on } },
            moveFocusedWindow: { [weak self] in self?.perform(.moveWindow($0)) },
            openOverview: { [weak self] in self?.openOverview() },
            fanDeck: { [weak self] in self?.openFan() },
            toggleZoom: { [weak self] in self?.toggleZoom(allowFallback: true) },
            notice: { if $0 == "accessibility" { Permissions.askForAccessibility() } }, openSettings: { [weak self] in self?.openSettings() },
            toggleLaunchAtLogin: { [weak self] in self?.toggleLaunchAtLogin() }, warnings: { [weak self] in self?.warnings ?? [] }, quit: { NSApp.terminate(nil) },
            saveWorkspacePreset: { [weak self] in
                guard let self else { return }
                self.promptToSaveWorkspacePreset()
                self.stage.menuBar.panel.presets = self.workspacePresets()
            },
            restoreWorkspacePreset: { [weak self] in
                self?.promptToRestoreWorkspacePreset()
            },
            deleteWorkspacePreset: { [weak self] in
                self?.promptToDeleteWorkspacePreset()
            },
            restoreWorkspacePresetByID: { [weak self] id in
                guard let self else { return }
                self.restoreWorkspacePreset(id: id)
            },
            deleteWorkspacePresetByID: { [weak self] id in
                guard let self else { return }
                self.promptToDeleteWorkspacePreset(id: id)
                self.stage.menuBar.panel.presets = self.workspacePresets()
            })
        ui.overview.overview.onSelect = { [weak self] in self?.stage.overview.select($0) }
        ui.overview.overview.onCommit = { [weak self] id in self?.stage.overview.select(id); self?.commitOverview() }
        ui.overview.overview.onCancel = { [weak self] in self?.closeOverview() }
        ui.deckBand.model.onSelect = { [weak self] id in if let self { self.invalidatePendingSystemClicks(); self.commit(self.state.bringToFront(id)) } }
        ui.deckBand.model.onOpenFan = { [weak self] in self?.openFan() }
        ui.fan.onPick = { [weak self] idx in guard let self else { return }; if idx == self.stage.fan.fan.selected { self.commitFan() } else { self.stage.fan.select(idx) } }
        ui.fan.onCancel = { [weak self] in self?.cancelFan() }
        ui.splitHandle.onDrag = { [weak self] sp, p in self?.dragSplit(sp, to: p) }
        ui.splitHandle.onDragEnded = { [weak self] in self?.splitDragEnded() }
        ui.splitHandle.onDoubleClick = { [weak self] in self?.balanceSplit($0) }
        ui.settings.actions = SettingsActions(
            update: { [weak self] in self?.updateSettings($0) },
            previewContainer: { [weak self] in self?.previewContainer($0) },
            commitContainer: { [weak self] in self?.commitContainer($0) },
            writeWorkspaces: { [weak self] in self?.writeWorkspaces($0) },
            writeFloatRules: { [weak self] in self?.writeFloatRules($0) },
            setShortcuts: { [weak self] c, cmd in self?.setShortcuts(c, for: cmd) },
            removeAllShortcuts: { [weak self] in self?.updateSettings { $0.hotkeys = nil } },
            pauseShortcuts: { [weak self] in self?.pauseShortcuts($0) },
            toggleLaunchAtLogin: { [weak self] in self?.toggleLaunchAtLogin(); self?.refreshSettings() },
            saveWorkspacePreset: { [weak self] in
                guard let self else { return }
                self.promptToSaveWorkspacePreset()
                self.refreshSettings()
            },
            restoreWorkspacePreset: { [weak self] id in
                guard let self else { return }
                self.restoreWorkspacePreset(id: id)
                self.refreshSettings()
            },
            renameWorkspacePreset: { [weak self] id in
                guard let self else { return }
                self.promptToRenameWorkspacePreset(id: id)
                self.refreshSettings()
            },
            deleteWorkspacePreset: { [weak self] id in
                guard let self else { return }
                self.promptToDeleteWorkspacePreset(id: id)
                self.refreshSettings()
            }
        )
        ui.settings.model.isDemo = demo != nil
        if demo != nil { ui.settings.level = NSWindow.Level(rawValue: StageLevel.shelf.rawValue - 1); ui.splitHandle.level = NSWindow.Level(rawValue: StageLevel.demoDesktop.rawValue + 1) }
        ui.settings.onVisibilityChange = { [weak self] in
            guard let self, !self.isShutDown else { return }
            self.updateTileFocusHighlight(animated: false)
            self.updateDimming(animated: false)
        }
        ui.modifiers.onChange = { [weak self] in self?.modifiersChanged($0) }
        ui.modifiers.onKeyDown = { [weak self] in
            self?.stage.overviewTimer?.cancel()
            self?.stage.fanTimer?.cancel()
            if self?.lastMenuBarExtraClick?.hadPreClickPopup == true { self?.lastMenuBarExtraClick = nil }
        }
        ui.modifiers.start()
        if let demo {
            ui.demoDesktop = DemoDesktop(demo: demo, appearance: ui.appearance); ui.demoDesktop?.onSelect = s.select
            if let main = state.mainDisplay { WallpaperCache.image(for: main, maxPixels: 2880) { [weak self] img in self?.stage.wallpaper = img; self?.refreshUI(animated: false) } }
        }
        refreshSettings(); updatePointerMonitor()
    }

    func tearDownStage() {
        cancelPendingPointerMove(); stage.modifiers.stop(); if let m = stage.mouseMonitor { NSEvent.removeMonitor(m) }
        stage.transientKeys.unregisterAll(); stage.shelf.close(); stage.workspaceSurface.close(); stage.demoDesktop?.close()
    }

    // MARK: Refresh

    func rebuildHotkeyCache() {
        var h: [WorkspaceID: String] = [:]
        for b in config.hotkeys { if case .switchTo(let id) = b.command, h[id] == nil { h[id] = b.combo.description } }
        cachedHotkeys = h
        cachedZoomHotkey = config.hotkeys.first(where: { $0.command == .toggleZoom })?.combo.description
    }

    func refreshNotices() { cachedNotices = currentNotices() }

    private func workspaceLabel(for ws: Workspace) -> String {
        let front = ws.windowOrder.first { state.windows[$0]?.isSuspended == false }
        return ws.name ?? front.flatMap { state.windows[$0] }.map { appName(for: $0.pid) } ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)")
    }

    private func makeCard(for ws: Workspace, slots: [SlotModel]) -> WorkspaceCard {
        WorkspaceCard(id: ws.id, index: ws.index, label: workspaceLabel(for: ws), isNamed: ws.name != nil,
                      color: ws.color, layout: ws.layout, slots: slots, windowCount: ws.windowOrder.count,
                      isZoomed: ws.zoomedWindow != nil,
                      zoomedPID: ws.zoomedWindow.flatMap { state.windows[$0]?.pid },
                      tuckedCount: state.tuckedTiledWindows(in: ws.id).count)
    }

    private func publishCards(on main: DisplayID, area: CGRect, buildSlots: Bool, animated: Bool) -> [WorkspaceCard] {
        let cards = state.workspaces(on: main).sorted { $0.index < $1.index }.map {
            buildSlots ? card(for: $0, in: area) : makeCard(for: $0, slots: stage.model.card($0.id)?.slots ?? [])
        }
        stage.model.update(cards: cards, activeID: state.activeWorkspace[main], previousID: state.previousWorkspace[main],
                           animation: animated ? Motion.select : nil)
        if buildSlots, let band = state.shelfFrame(for: main) {
            stage.shelf.layout(band: band, cards: cards, pinned: state.stage.shelfPinned, activeID: state.activeWorkspace[main])
        }
        stage.stageCardsDirty = !buildSlots; return cards
    }

    private func surfaceContent(for ws: Workspace, active: WorkspaceID, cards: [WorkspaceCard], focus: WindowID?) -> WorkspaceSurfaceModel.Content {
        let summaries = cards.map { WorkspaceSummary(id: $0.id, index: $0.index, name: $0.label, color: $0.color, layout: $0.layout, windowCount: $0.windowCount, hotkey: cachedHotkeys[$0.id], isActive: $0.id == active) }
        return WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: focus, appName: appName(for:), workspaces: summaries,
                                             zoomedWindow: ws.zoomedWindow, tuckedWindows: Set(state.tuckedTiledWindows(in: ws.id)),
                                             canZoom: state.canToggleZoom(in: ws.id, allowFallback: true), zoomHotkey: cachedZoomHotkey)
    }

    func refreshStage(animated: Bool) {
        guard let main = state.mainDisplay, let display = state.display(main), let area = state.availableFrame(for: main) else {
            stage.workspaceSurface.close(); updatePointerMonitor(); return
        }
        let ui = stage, active = state.activeWorkspace[main]
        let full = ui.overview.isOpen || ui.shelf.isVisible || state.stage.shelfPinned || ui.menuBar.isPanelShown || ui.shelfDrop
        let cards = publishCards(on: main, area: area, buildSlots: full, animated: full && animated)

        if canShowStage, let active, let ws = state.workspace(active) {
            let focusFrame = resolveTileFocusFrame(in: active, display: display, useLiveWindowFrames: true)
            ui.workspaceSurface.show(surfaceContent(for: ws, active: active, cards: cards, focus: demo == nil ? observedFocus : state.focusedWindow),
                                     visibleFrame: display.visibleFrame, settings: state.stage, demo: demo != nil,
                                     focusFrame: focusFrame, animatedFocus: animated)
        } else { ui.workspaceSurface.close() }

        let marks = cards.map { MarksView.Mark(color: $0.color, isActive: $0.id == active, isEmpty: $0.isEmpty) }, layout = active.flatMap(state.workspace)?.layout
        let isZoomed = active.map { state.isZoomed($0) } ?? false
        let canZoom = active.map { state.canToggleZoom(in: $0, allowFallback: true) } ?? false
        let tuckedCount = active.map { state.tuckedTiledWindows(in: $0).count } ?? 0
        ui.menuBar.update(marks, label: cards.first { $0.id == active }?.label ?? "", layout: layout, isZoomed: isZoomed)
        let panel = ui.menuBar.panel
        if panel.notices != cachedNotices { panel.notices = cachedNotices }
        if panel.currentLayout != layout { panel.currentLayout = layout }
        if panel.dimEnabled != config.dim.enabled { panel.dimEnabled = config.dim.enabled }
        if panel.shelfPinned != state.stage.shelfPinned { panel.shelfPinned = state.stage.shelfPinned }
        if panel.fanOnHold != state.stage.fanDeckOnHold { panel.fanOnHold = state.stage.fanDeckOnHold }
        if panel.warningCount != warnings.count { panel.warningCount = warnings.count }
        let canFan = active.map { state.deck(of: $0).count > 1 } ?? false; if panel.canFan != canFan { panel.canFan = canFan }
        if panel.canZoom != canZoom { panel.canZoom = canZoom }
        if panel.isZoomed != isZoomed { panel.isZoomed = isZoomed }
        if panel.tuckedCount != tuckedCount { panel.tuckedCount = tuckedCount }
        if panel.zoomHotkey != cachedZoomHotkey { panel.zoomHotkey = cachedZoomHotkey }

        if let desktop = ui.demoDesktop, let active, let ws = state.workspace(active) {
            let focusFrame = resolveTileFocusFrame(in: active, display: display, useLiveWindowFrames: false)
            desktop.show(slots: slots(for: ws, in: area, onScreen: true), screen: display.frame, area: area,
                         glassFrame: StageGeometry.workspaceGlassFrame(visibleFrame: display.visibleFrame, settings: state.stage),
                         wallpaper: ui.wallpaper, tint: ws.color, corner: 14, animated: animated, workspace: active, focusFrame: focusFrame)
        }
        if let active, let ws = state.workspace(active), let band = state.deckBand(of: active) {
            let allPeeking = Array(state.deck(of: active).dropFirst())
            let visible = allPeeking.prefix(WindowStack.maxVisiblePeeking).compactMap { id -> DeckBandCard? in
                guard let w = state.windows[id] else { return nil }
                return DeckBandCard(id: id, icon: icon(for: w.pid), app: appName(for: w.pid), title: title(of: id))
            }
            if ui.deckBand.model.fanOnHold != state.stage.fanDeckOnHold { ui.deckBand.model.fanOnHold = state.stage.fanDeckOnHold }
            ui.deckBand.show(visible, allPeekingIDs: allPeeking, overflowCount: max(0, allPeeking.count - WindowStack.maxVisiblePeeking),
                             accent: ws.color, at: band, above: ui.demoDesktop.map { (StageLevel.demoDesktop, $0.windowNumber) }, workspace: active, animated: animated)
            if demo == nil {
                scheduleTitleRefresh(for: allPeeking.prefix(WindowStack.maxVisiblePeeking).filter { !tracker.observesTitleNotifications(for: $0) || cardTitles[$0] == nil }, force: false, minInterval: .seconds(5))
            }
        } else { ui.deckBand.hide() }
        if let cachedSplits, cachedSplits.workspace != active { self.cachedSplits = nil }
        updatePointerMonitor()
    }

    func ensureStageCardsFresh(animated: Bool = false) {
        guard stage.stageCardsDirty || stage.shelf.frame.isEmpty, let main = state.mainDisplay, let area = state.availableFrame(for: main) else { return }
        _ = publishCards(on: main, area: area, buildSlots: true, animated: animated)
    }

    func refreshFocusOnly() {
        let ui = stage
        if ui.overview.isOpen || ui.shelf.isVisible || state.stage.shelfPinned || ui.menuBar.isPanelShown { refreshUI(animated: true); return }
        guard let main = state.mainDisplay, let display = state.display(main), canShowStage, let active = state.activeWorkspace[main], let ws = state.workspace(active) else {
            ui.workspaceSurface.close(); updateTileFocusHighlight(animated: false); updateDimming(); onChange?(); return
        }
        if ws.name == nil, ui.model.card(active)?.label != workspaceLabel(for: ws) { refreshUI(animated: true); return }
        let focus = demo == nil ? observedFocus : state.focusedWindow, member = focus.flatMap { state.windows[$0] }
        let focusedPID = (member?.workspace == active && member?.isSuspended == false) ? member?.pid : nil
        if !ui.workspaceSurface.fastUpdateFocus(workspace: active, focusedPID: focusedPID, focusedWindow: focusedPID == nil ? nil : focus,
                                                expectedMemberCount: ws.windowOrder.count, expectedZoomedWindow: ws.zoomedWindow,
                                                expectedCanZoom: state.canToggleZoom(in: ws.id, allowFallback: true)) {
            let focusFrame = resolveTileFocusFrame(in: active, display: display, useLiveWindowFrames: true)
            ui.workspaceSurface.show(surfaceContent(for: ws, active: active, cards: ui.model.cards, focus: focus),
                                     visibleFrame: display.visibleFrame, settings: state.stage, demo: demo != nil,
                                     focusFrame: focusFrame, animatedFocus: true)
            if ui.demoDesktop != nil { updateTileFocusHighlight(animated: true) }
        } else {
            updateTileFocusHighlight(animated: true)
        }
        updateDimming(); onChange?()
    }

    func tileFocusReferenceWindow() -> WindowID? {
        demo != nil ? state.focusedWindow : dimReferenceWindow()
    }

    func resolveTileFocusFrame(in workspaceID: WorkspaceID, display: DisplayInfo, useLiveWindowFrames: Bool) -> CGRect? {
        guard !stage.overview.isOpen, !stage.fan.isOpen, interaction == nil,
              let focused = state.focusedTiledWindow(in: workspaceID, focus: tileFocusReferenceWindow()) else { return nil }
        let visibleTiled = state.visibleTiledWindows(in: workspaceID)
        let planned = state.placedFrames(in: workspaceID)
        let shouldQueryLive = useLiveWindowFrames && demo == nil
        let queryIDs = shouldQueryLive ? visibleTiled.filter { !supervisor.isPlacing($0) } : []
        let live = queryIDs.isEmpty ? [:] : resolveDimFrames(queryIDs)
        var resolved: [WindowID: CGRect] = [:]
        resolved.reserveCapacity(visibleTiled.count)
        for id in visibleTiled {
            if shouldQueryLive && !supervisor.isPlacing(id) {
                if let f = live[id], !ParkingGeometry.looksParked(f, displays: screenFrames) {
                    resolved[id] = f
                }
            } else if let p = planned[id] {
                resolved[id] = p
            }
        }
        guard let focusedFrame = resolved[focused] else { return nil }
        let otherFrames = visibleTiled.compactMap { $0 == focused ? nil : resolved[$0] }
        let outerBounds = StageGeometry.workspaceGlassFrame(visibleFrame: display.visibleFrame, settings: state.stage)
        return StageGeometry.focusedTileContainerFrame(windowFrame: focusedFrame, otherTiledFrames: otherFrames, outerBounds: outerBounds)
    }

    func updateTileFocusHighlight(animated: Bool, useLiveWindowFrames: Bool = true) {
        guard canShowStage, let main = state.mainDisplay, let display = state.display(main),
              let active = state.activeWorkspace[main], let ws = state.workspace(active) else {
            stage.demoDesktop?.updateFocus(frame: nil, tint: StageColor.palette[0], animated: false)
            return
        }
        let focusFrame = resolveTileFocusFrame(in: active, display: display, useLiveWindowFrames: useLiveWindowFrames)
        if let desktop = stage.demoDesktop {
            desktop.updateFocus(frame: focusFrame, tint: ws.color, animated: animated)
        } else {
            stage.workspaceSurface.updateFocusHighlight(frame: focusFrame, color: ws.color, visibleFrame: display.visibleFrame, animated: animated)
        }
    }

    func selectTaskWindow(_ id: WindowID) {
        invalidatePendingSystemClicks()
        guard let w = state.windows[id], state.isActive(w.workspace), !w.isFullscreen else { return }
        if w.isAppHidden {
            guard tracker.application(for: w.pid) != nil || NSRunningApplication(processIdentifier: w.pid) != nil else { return }
            stageUnhideTime[w.pid] = .now; _ = unhideApp(w.pid); state.setAppHidden(pid: w.pid, false)
        }
        if w.isMinimized { guard tracker.element(for: id)?.setBool(kAXMinimizedAttribute, false) == true else { return }; supervisor.invalidate(id); state.setMinimized(id, false) }
        commit(state.focusWindow(id))
    }

    func card(for ws: Workspace, in area: CGRect) -> WorkspaceCard { makeCard(for: ws, slots: slots(for: ws, in: area, onScreen: false)) }

    func slots(for ws: Workspace, in area: CGRect, onScreen: Bool) -> [SlotModel] {
        var frames = state.placedFrames(in: ws.id), order = state.previewOrder(of: ws.id), shades: [WindowID: Float] = [:]
        let deck = state.deck(of: ws.id)
        if let front = deck.first, let frame = frames[front] {
            let behind = onScreen ? [] : Array(deck.dropFirst().prefix(WindowStack.maxVisiblePeeking))
            if let band = state.deckBand(of: ws.id) {
                for (offset, id) in behind.enumerated() {
                    let inset = CGFloat(min(offset + 1, 4)) * min(12, band.width * 0.023), y = band.maxY - CGFloat(offset + 1) * WindowStack.peekHeight
                    frames[id] = CGRect(x: band.minX + inset, y: y, width: band.width - 2 * inset, height: frame.maxY - y); shades[id] = min(0.18 + 0.06 * Float(offset), 0.42)
                }
            }
            order.removeAll { deck.contains($0) }
            order.insert(contentsOf: behind.reversed() + [front], at: order.firstIndex { state.windows[$0]?.isSuspended == false } ?? order.endIndex)
        }
        return order.compactMap { id in
            guard let w = state.windows[id], let f = frames[id], !onScreen || (!w.isSuspended && state.isVisible(id)) else { return nil }
            return SlotModel(id: id, rect: CGRect(x: (f.minX - area.minX) / area.width, y: (f.minY - area.minY) / area.height, width: f.width / area.width, height: f.height / area.height), pid: w.pid, shade: shades[id] ?? 0)
        }
    }

    func currentNotices() -> [PanelState.Notice] {
        guard demo == nil else { return [] }; var n: [PanelState.Notice] = []
        if !Permissions.hasAccessibility { n.append(.init(text: tr("Accessibility permission is required to manage windows. Click to grant.", "需要“辅助功能”权限才能管理窗口，点按授权。"), symbol: "hand.raised.fill", action: "accessibility")) }
        if Permissions.systemStageManagerEnabled { n.append(.init(text: tr("Stage Manager is on. Turn it off to avoid conflicts.", "系统“台前调度”已开启，请关闭以免冲突。"), symbol: "exclamationmark.triangle.fill", action: "")) }
        return n
    }

    // MARK: Hold ⌥ and ⌃⌥, Overview & Fan

    func modifiersChanged(_ held: ModifierWatcher.Held) {
        let ui = stage; guard !shortcutsPaused else { return }
        switch held {
        case .option:
            ui.fanTimer?.cancel(); if ui.fan.isOpen, ui.fanHeldByKeys { commitFan(); return }
            guard state.stage.overviewKey == .option, !ui.overview.isOpen, !ui.fan.isOpen, canShowStage else { return }
            ui.overviewTimer?.cancel(); let w = DispatchWorkItem { [weak self] in self?.openOverview() }; ui.overviewTimer = w
            DispatchQueue.main.asyncAfter(deadline: .now() + state.stage.holdDelay, execute: w)
        case .controlOption:
            ui.overviewTimer?.cancel()
            guard state.stage.fanDeckOnHold, !ui.overview.isOpen, !ui.fan.isOpen,
                  let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), state.deck(of: active).count > 1 else { return }
            ui.fanTimer?.cancel(); let w = DispatchWorkItem { [weak self] in self?.openFan(heldByKeys: true) }; ui.fanTimer = w
            DispatchQueue.main.asyncAfter(deadline: .now() + state.stage.holdDelay, execute: w)
        case .none, .other, .controlOptionWithOtherModifiers:
            ui.overviewTimer?.cancel(); ui.fanTimer?.cancel()
            if held == .none, ui.overview.isOpen { commitOverview() }
            if held != .controlOptionWithOtherModifiers, ui.fan.isOpen, ui.fanHeldByKeys { commitFan() }
        }
    }

    var canShowStage: Bool { demo != nil || trackingStarted }

    func openOverview() {
        guard let main = state.mainDisplay, let screen = state.display(main)?.frame, !stage.overview.isOpen else { return }
        ensureStageCardsFresh(); stage.shelf.hide(); stage.splitHandle.hide(); stage.overview.open(on: screen, selecting: state.activeWorkspace[main])
        updateTileFocusHighlight(animated: false); updateDimming(animated: false); updatePointerMonitor()
        let step = { [weak self] (d: Int) in self?.stepOverview(by: d) }
        stage.transientKeys.register([
            KeyCombo(key: "left", modifiers: [.option]): { step(-1) }, KeyCombo(key: "right", modifiers: [.option]): { step(1) },
            KeyCombo(key: "up", modifiers: [.option]): { step(-1) }, KeyCombo(key: "down", modifiers: [.option]): { step(1) },
            KeyCombo(key: "escape", modifiers: [.option]): { [weak self] in self?.closeOverview() },
            KeyCombo(key: "return", modifiers: [.option]): { [weak self] in self?.commitOverview() },
        ])
    }

    func stepOverview(by offset: Int) {
        let cards = stage.model.cards
        if !cards.isEmpty, let i = cards.firstIndex(where: { $0.id == stage.overview.overview.selected }) { stage.overview.select(cards[min(max(i + offset, 0), cards.count - 1)].id) }
    }

    func closeOverview() {
        guard stage.overview.isOpen else { return }; stage.overview.close(); stage.transientKeys.unregisterAll(); updateTileFocusHighlight(animated: false); updateDimming(animated: true); updatePointerMonitor()
    }

    func commitOverview() { guard stage.overview.isOpen else { return }; let target = stage.overview.overview.selected; closeOverview(); if let target { select(target) } }

    func openFan(heldByKeys: Bool = false) {
        guard let main = state.mainDisplay, let screen = state.display(main)?.frame, let area = state.availableFrame(for: main), let active = state.activeWorkspace[main], !stage.fan.isOpen else { return }
        let deck = state.deck(of: active); guard deck.count > 1 else { return }; stage.fanWorkspace = active
        let cards = deck.compactMap { id in state.windows[id].map { FanModel.Card(id: id, app: appName(for: $0.pid), title: title(of: id), pid: $0.pid) } }
        stage.fan.open(cards, heldByKeys: heldByKeys, screen: screen, area: state.placedFrame(of: deck[0]) ?? area, accent: state.workspace(active)?.color ?? StageColor.palette[0], icon: { [weak self] in self?.icon(for: $0) })
        updateTileFocusHighlight(animated: false); updateDimming(animated: false); updatePointerMonitor(); registerHotkeys(); refreshTitlesAsync(for: deck)
    }

    func commitFan() {
        invalidatePendingSystemClicks()
        guard stage.fan.isOpen else { return }; let index = stage.fan.fan.selected, cards = stage.fan.fan.cards, pid = cards.indices.contains(index) ? cards[index].pid : nil
        let id = stage.fanWorkspace.flatMap { state.deck(of: $0).first { state.windows[$0]?.pid == pid } }
        stage.fanWorkspace = nil; stage.fan.close(choosing: index); updatePointerMonitor(); registerHotkeys()
        if let id { commit(state.bringToFront(id)) { [weak self] in self?.stage.fan.placed() } } else { stage.fan.placed(); updateTileFocusHighlight(animated: false); updateDimming(animated: true) }
    }

    func cancelFan() {
        guard stage.fan.isOpen else { return }; stage.fanWorkspace = nil; stage.fan.close(choosing: 0); stage.fan.placed()
        updateTileFocusHighlight(animated: false); updateDimming(animated: true); updatePointerMonitor(); registerHotkeys()
    }

    func routeToOpenSurface(_ command: Command, shortcut: KeyCombo?) -> Bool {
        let ui = stage
        if ui.overview.isOpen {
            switch command {
            case .switchTo(let id): ui.overview.select(id); case .switchNext: stepOverview(by: 1)
            case .switchPrevious: stepOverview(by: -1); case .backAndForth: ui.overview.select(ui.model.previousID); default: return false
            }
            return true
        }
        if case .focus(let d) = command, !ui.fan.isOpen, d == .up || d == .down, shortcut == KeyCombo(key: d.rawValue, modifiers: [.control, .option]),
           state.stage.fanDeckOnHold, ui.modifiers.held == .controlOption, canShowStage, let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), state.deck(of: active).count > 1 {
            ui.overviewTimer?.cancel(); ui.fanTimer?.cancel(); openFan(heldByKeys: true); if ui.fan.isOpen { ui.fan.step(d == .up ? -1 : 1); return true }
        }
        if ui.fan.isOpen {
            switch command {
            case .focus(.up), .focus(.left), .previousDeckApp: ui.fan.step(-1); return true
            case .focus(.down), .focus(.right), .nextDeckApp: ui.fan.step(1); return true
            default: cancelFan(); return false
            }
        }
        ui.overviewTimer?.cancel(); ui.fanTimer?.cancel(); return false
    }

    func toast(_ text: String, symbol: String? = nil) {
        guard let main = state.mainDisplay, let d = state.display(main) else { return }
        stage.toast.show(text, symbol: symbol, centeredOn: d.visibleFrame.midX, bottom: StageGeometry.taskbarFrame(visibleFrame: d.visibleFrame).minY - 8)
    }

    // MARK: Dragging & Split Lines

    func dragMoved(_ id: WindowID, at point: CGPoint) {
        guard let main = state.mainDisplay, let vis = state.display(main)?.visibleFrame else { return }; let ui = stage
        if point.y > vis.maxY - 44 || (ui.shelfDrop && ui.shelf.contains(point)) {
            if !ui.shelfDrop { ensureStageCardsFresh(); ui.shelfDrop = true; ui.shelf.show(.drop) }
            let hot = ui.shelf.workspace(at: point, in: ui.model.cards); ui.shelf.setHot(hot == state.windows[id]?.workspace ? nil : hot); ui.dropZones.hide(); return
        }
        if ui.shelfDrop { ui.shelfDrop = false; ui.shelf.setHot(nil); ui.shelf.hide(after: 0.15) }
        if let t = state.dropTarget(for: id, at: point), let ws = state.windows[id].flatMap({ state.workspace($0.workspace) }) { ui.dropZones.show(over: t.frame, zone: t.zone, allowsSides: ws.layout == .bsp) } else { ui.dropZones.hide() }
    }

    func dragEnded(_ id: WindowID) -> Bool {
        let ui = stage; ui.dropZones.hide(); guard ui.shelfDrop else { return false }; ui.shelfDrop = false
        let hot = ui.shelf.shelf.hot; ui.shelf.setHot(nil); guard let hot, hot != state.windows[id]?.workspace else { ui.shelf.hide(after: 0.2); return false }
        flyAndMove(id, to: hot); return true
    }

    func flyAndMove(_ id: WindowID, to target: WorkspaceID) {
        invalidatePendingSystemClicks()
        guard let w = state.windows[id], let main = state.mainDisplay, let screen = state.display(main)?.frame else { return }; ensureStageCardsFresh()
        let start = tracker.element(for: id)?.frame ?? state.placedFrame(of: id) ?? .zero, end = stage.shelf.thumbFrame(of: target, in: stage.model.cards) ?? start
        let label = stage.model.card(target)?.label ?? "", app = appName(for: w.pid), accent = state.workspace(target)?.color ?? StageColor.palette[0]
        commit(state.moveWindow(id, to: target, now: Date()))
        stage.flyer.fly(icon: icon(for: w.pid), from: start, to: end, screen: screen, accent: accent) { [weak self] in
            self?.stage.shelf.bump(target); self?.toast(tr("Moved \(app) to \(label)", "已将「\(app)」移至 \(label)"), symbol: "arrow.up.forward.app"); self?.stage.shelf.hide(after: 0.9)
        }
    }

    func beginFreeDrag(_ id: WindowID) {
        guard stage.freeDrag?.window != id else { return }; stage.freeDrag?.timer.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.trackFreeDrag() } }
        RunLoop.main.add(timer, forMode: .common); stage.freeDrag = (id, timer)
    }

    func trackFreeDrag() {
        guard let drag = stage.freeDrag else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { finishFreeDrag(); return }; dragMoved(drag.window, at: ScreenSpace.toAX(NSEvent.mouseLocation))
    }

    func finishFreeDrag() {
        guard let drag = stage.freeDrag else { return }; drag.timer.invalidate(); stage.freeDrag = nil
        if dragEnded(drag.window) { pendingFrames.removeValue(forKey: drag.window)?.cancel(); userTouched.remove(drag.window) }
    }

    func updatePointerMonitor() {
        let ui = stage
        let shouldMonitor = !ui.overview.isOpen && !ui.fan.isOpen && {
            guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), let ws = state.workspace(active) else { return false }
            return ws.layout == .bsp && ws.zoomedWindow == nil && ws.tree.windows.count > 1
        }()
        if !shouldMonitor || cachedSplits == nil { cancelPendingPointerMove() }
        if shouldMonitor {
            if ui.mouseMonitor == nil { ui.mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } } }
        } else {
            cachedSplits = nil; splitBaseline = nil
            ui.splitPointerBounds = .null; if let m = ui.mouseMonitor { NSEvent.removeMonitor(m); ui.mouseMonitor = nil }
            let activeZoomed = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }).map({ state.isZoomed($0) }) == true
            if ui.splitHandle.isDragging || activeZoomed { ui.splitHandle.cancelAndHide() }
            else if ui.splitHandle.split != nil { ui.splitHandle.hide(after: 0.15) }
        }
    }

    func cancelPendingPointerMove() { stage.pointerThrottleWork?.cancel(); stage.pointerThrottleWork = nil }
    func pointerMoved() { pointerMoved(fromTrailingTimer: false) }

    private func pointerMoved(fromTrailingTimer: Bool) {
        let handle = stage.splitHandle; guard !handle.isDragging else { cancelPendingPointerMove(); return }; let now = ContinuousClock.now
        if !fromTrailingTimer, cachedSplits != nil {
            let elapsed = stage.lastPointerMoveTime.duration(to: now)
            if elapsed < .milliseconds(16) {
                if stage.pointerThrottleWork == nil {
                    let rem = .milliseconds(16) - elapsed, delay = max(0.001, Double(rem.components.seconds) + Double(rem.components.attoseconds) / 1e18)
                    let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.stage.pointerThrottleWork = nil; self?.pointerMoved(fromTrailingTimer: true) } }
                    stage.pointerThrottleWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
                return
            }
        }
        cancelPendingPointerMove()
        guard NSEvent.pressedMouseButtons == 0, !stage.overview.isOpen, !stage.fan.isOpen,
              let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), let ws = state.workspace(active), ws.layout == .bsp, ws.zoomedWindow == nil else {
            if handle.split != nil { handle.hide(after: 0.2) }; return
        }
        stage.lastPointerMoveTime = now
        let splits: [BSPSplit]
        if let cachedSplits, cachedSplits.workspace == active { splits = cachedSplits.splits } else {
            let c = state.splits(in: active); cachedSplits = (active, c)
            stage.splitPointerBounds = c.reduce(.null) { $0.union($1.divider.insetBy(dx: -10, dy: -10)) }
            splits = c
        }
        guard !splits.isEmpty else { if handle.split != nil { handle.hide(after: 0.15) }; return }
        let point = stage.currentPointerLocation(); if handle.split == nil && !stage.splitPointerBounds.isNull && !stage.splitPointerBounds.contains(point) { return }
        if let s = splits.first(where: { $0.divider.insetBy(dx: -3, dy: -3).contains(point) }) { handle.show(s, accent: ws.color) }
        else if let shown = handle.split, !shown.divider.insetBy(dx: -10, dy: -10).contains(point) { handle.hide(after: 0.25) }
    }

    func dragSplit(_ split: BSPSplit, to point: CGPoint) {
        cancelPendingPointerMove()
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), !state.isZoomed(active) else {
            splitBaseline = nil; cachedSplits = nil; stage.splitHandle.cancelAndHide(); return
        }
        let ratio = split.ratio(at: point, gap: CGFloat(state.layout.innerGap)); if splitBaseline == nil { splitBaseline = state.workspace(active)?.tree }
        guard state.setSplitRatio(in: active, at: split.path, to: ratio, from: splitBaseline) else { return }
        cachedSplits = nil; if let moved = state.split(in: active, at: split.path) { stage.splitHandle.follow(moved) }
        reflowWorkspace(active); stage.stageCardsDirty = true
        if let desktop = stage.demoDesktop, let main = state.mainDisplay, let d = state.display(main), let area = state.availableFrame(for: main), let ws = state.workspace(active) {
            let focusFrame = resolveTileFocusFrame(in: active, display: d, useLiveWindowFrames: false)
            desktop.show(slots: slots(for: ws, in: area, onScreen: true), screen: d.frame, area: area,
                         glassFrame: StageGeometry.workspaceGlassFrame(visibleFrame: d.visibleFrame, settings: state.stage), wallpaper: stage.wallpaper, tint: ws.color, corner: 14, animated: false, workspace: active, focusFrame: focusFrame)
        } else {
            updateTileFocusHighlight(animated: false, useLiveWindowFrames: false)
        }
    }

    func splitDragEnded() {
        splitBaseline = nil
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), !state.isZoomed(active) else {
            cachedSplits = nil; stage.splitHandle.cancelAndHide(); return
        }
        state.workspace(active)?.windowOrder.forEach { supervisor.invalidate($0) }; commit(.init(layoutChanged: true))
    }

    func balanceSplit(_ split: BSPSplit) {
        guard let active = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }), !state.isZoomed(active), state.setSplitRatio(in: active, at: split.path, to: 0.5) else { return }
        if let moved = state.split(in: active, at: split.path) { stage.splitHandle.follow(moved) }; commit(.init(layoutChanged: true))
    }

    // MARK: Settings & Tour

    func openSettings() { refreshSettings(); stage.settings.show() }
    func refreshSettings() {
        stage.settings.model.load(config, warnings: warnings) { [weak self] in
            self?.describe($0) ?? ""
        }

        stage.settings.model.presets = workspacePresets().map {
            SettingsModel.PresetRow(
                id: $0.id,
                name: $0.name,
                createdAt: $0.createdAt
            )
        }
    }
    func updateSettings(_ change: (inout StoredSettings) -> Void) { SettingsStore.update(change); applySettings() }
    func previewContainer(_ container: ContainerSettings) { stage.appearance.applyContainer(container.clamped) }
    func commitContainer(_ container: ContainerSettings) {
        let clamped = container.clamped
        let previousConfigWarnings = Set(SettingsStore.load().warnings)
        let runtimeWarnings = warnings.filter { !previousConfigWarnings.contains($0) }
        SettingsStore.update { $0.container = .init(style: clamped.style.rawValue, opacity: clamped.opacity, blur: clamped.blur) }
        let updatedConfigWarnings = SettingsStore.load().warnings
        warnings = updatedConfigWarnings + runtimeWarnings.filter { !updatedConfigWarnings.contains($0) }
        setContainerConfig(clamped)
        stage.appearance.applyContainer(clamped)
        stage.settings.model.containerStyle = clamped.style
        stage.settings.model.containerOpacity = clamped.opacity
        stage.settings.model.containerBlur = clamped.blur
        stage.settings.model.warnings = warnings
        stage.menuBar.panel.warningCount = warnings.count
    }

    func writeWorkspaces(_ rows: [SettingsModel.WorkspaceRow]) {
        let workspaces = config.workspaces
        updateSettings { s in
            s.workspaces = rows.map { .init(name: $0.name.isEmpty ? nil : $0.name, layout: $0.layout?.configName, color: $0.color == .default(forIndex: $0.index) ? nil : $0.color.hex) }
            s.appRules = rows.flatMap { r in r.apps.map { .init(bundleId: $0.bundleID, workspace: String(r.index), follow: $0.follow ? true : nil) } }
            if let hotkeys = s.hotkeys { s.hotkeys = ConfigLoader.hotkeyEntries(hotkeys, from: workspaces, keeping: rows.count) }
        }
    }

    func writeFloatRules(_ rows: [SettingsModel.FloatRow]) { updateSettings { $0.floatRules = rows.map { .init(bundleId: $0.bundleID, title: $0.title) } } }

    func setShortcuts(_ combos: [KeyCombo], for command: Command) {
        let bindings = config.hotkeys.filter { $0.command != command && !combos.contains($0.combo) } + combos.map { HotkeyBinding(combo: $0, command: command) }
        let workspaces = config.workspaces; updateSettings { $0.hotkeys = ConfigLoader.hotkeyEntries(for: bindings, workspaces: workspaces) }
    }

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
        case .resize(let s): return s == .grow ? tr("Grow split", "扩大分割") : tr("Shrink split", "缩小分割")
        case .balance: return tr("Balance splits", "均分所有分割")
        case .rotate: return tr("Rotate", "旋转")
        case .toggleLayout: return tr("Next layout", "切换布局")
        case .setLayout(let m): return tr("Layout: \(m.title)", "布局：\(m.title)")
        case .toggleFloat: return tr("Float or tile window", "切换窗口浮动")
        case .toggleZoom: return tr("Zoom or restore window", "切换窗口全屏放大")
        }
    }
}

extension Direction {
    var title: String { switch self { case .left: "左侧"; case .right: "右侧"; case .up: "上方"; case .down: "下方" } }
}

extension Coordinator {
    func runTour() {
        let ids = state.workspaces.sorted { $0.index < $1.index }.map(\.id); guard ids.count >= 4 else { return }
        let steps: [(TimeInterval, @MainActor @Sendable () -> Void)] = [
            (0.0, { [weak self] in self?.toast(tr("Hold ⌥: view all workspaces", "按住 ⌥：一览所有工作区")) }),
            (0.6, { [weak self] in self?.openOverview() }), (1.4, { [weak self] in self?.stepOverview(by: 1) }),
            (0.7, { [weak self] in self?.stepOverview(by: 1) }), (1.0, { [weak self] in self?.commitOverview() }),
            (2.2, { [weak self] in self?.toast(tr("Hold ⌃⌥: fan out the deck", "按住 ⌃⌥：展开牌组")) }),
            (0.6, { [weak self] in self?.openFan() }), (1.3, { [weak self] in self?.stage.fan.step(1) }),
            (0.9, { [weak self] in self?.stage.fan.step(1) }), (1.1, { [weak self] in self?.commitFan() }),
            (1.6, { [weak self] in self?.toast(tr("Deck: windows stack like cards, titles peeking out", "牌组：窗口叠放如卡牌，露出的标题点按即可置前")) }),
            (2.2, { [weak self] in self?.toast(tr("Point at the menu bar dots: the shelf drops down", "指向菜单栏指示器：预览架落下")) }),
            (0.4, { [weak self] in self?.stage.shelf.show(.browse) }), (1.2, { [weak self] in self?.stage.shelf.setHot(ids[3]) }),
            (0.8, { [weak self] in self?.stage.shelf.setHot(nil); self?.stage.shelf.hide(); self?.select(ids[3]) }),
            (2.0, { [weak self] in self?.toast(tr("Quick ⌥1 switches straight back", "快速按 ⌥1 直接返回")) }),
            (0.6, { [weak self] in self?.select(ids[0]) }),
            (2.0, { [weak self] in self?.toast(tr("Layouts switch in place", "布局原地切换")) }),
            (0.5, { [weak self] in self?.perform(.setLayout(.float)) }), (1.4, { [weak self] in self?.perform(.setLayout(.bsp)) }),
        ]
        var delay: TimeInterval = 0; for (wait, step) in steps { delay += wait; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: step) }
    }
}
