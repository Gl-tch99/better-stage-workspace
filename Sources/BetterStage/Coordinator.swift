import AppKit
import WorkspaceCore

@MainActor
protocol FrameSource: AnyObject {
    var framesPerSecond: Double { get set }
    /// Windows to capture continuously, and windows that need one still frame, with pixel sizes.
    func setDesired(live: [WindowID: CGSize], still: [WindowID: CGSize])
    func stopAll()
}

extension WindowCaptureService: FrameSource {}

/// Glue between the pure workspace model and the system: window events in, window placement,
/// focus, previews and strips out. Tiled windows are placed by their workspace's BSP tree; the
/// user's drags and edge resizes on them are translated back into tree operations.
@MainActor
final class Coordinator: WindowTrackerDelegate {
    private enum Placement: Equatable {
        case shown(CGRect)
        case parked(CGPoint)
    }

    private(set) var state: WorkspaceState
    private(set) var config: ResolvedConfig
    private(set) var warnings: [String] = []
    let demo: DemoContent?

    let hub = PreviewHub()
    private let frames: FrameSource
    private let tracker = WindowTracker()
    private let placer = WindowPlacer()
    private let hotkeys = HotkeyCenter()
    private let dimmer = Dimmer()
    private let recovery = RecoveryStore.standard
    private var strips: [DisplayID: StripController] = [:]
    private var placements: [WindowID: Placement] = [:]
    /// Windows with placer operations still running; their frame notifications are our own echoes.
    private var inFlight: Set<WindowID> = []
    private var pendingFrames: [WindowID: DispatchWorkItem] = [:]
    /// Windows we just placed and when; the next settle checks whether the app accepted the frame.
    private var justPlaced: [WindowID: Date] = [:]
    /// Free windows whose frame changed while the mouse button was down: moved or resized by the user.
    private var userTouched: Set<WindowID> = []
    /// A tiled window the user is dragging, by its title bar or an edge.
    private struct Interaction {
        let window: WindowID
        /// Its cell when the drag began.
        let start: CGRect
        var lastFrame: CGRect
        var resized = false
    }
    private var interaction: Interaction?
    private var interactionTimer: Timer?
    /// Live reflow placements still running; a newer request waits for them instead of piling up.
    private var reflowInFlight = false
    private var reflowPending = false
    private var recoverySnapshot = RecoveryStore.Snapshot()
    /// Windows whose preview predates their last time on screen; they need a new frame.
    private var outdatedPreviews: Set<WindowID> = []
    private var lastActiveWorkspaces: Set<WorkspaceID> = []
    private var configWatcher: ConfigWatcher?
    private var saveScheduled = false
    private var uiRefreshScheduled = false
    private var trackingStarted = false
    private var permissionTimer: Timer?
    /// Small pre-rendered app icons; dropped once an app has no managed windows left.
    private var iconCache: [pid_t: CGImage] = [:]
    /// Last notice and when it was computed; permission and Stage Manager checks are system calls.
    private var noticeCache: (notice: StripNotice?, at: Date)?

    /// Called after every UI refresh, e.g. to update the status item.
    var onChange: (() -> Void)?

    init(demo: Bool) {
        let loaded = demo ? DemoContent.config() : ConfigStore.load()
        config = loaded.config
        warnings = loaded.warnings
        state = WorkspaceState(config: loaded.config, displays: Displays.current())
        if demo {
            let content = DemoContent(hub: hub)
            self.demo = content
            frames = content
            content.populate(&state)
        } else {
            self.demo = nil
            frames = WindowCaptureService(hub: hub)
        }
        frames.framesPerSecond = config.previewFramesPerSecond
    }

    // MARK: Lifecycle

    func start() {
        applyTheme()
        registerHotkeys()
        hub.onStatusChange = { [weak self] _, _ in self?.scheduleUIRefresh() }
        hub.onFrame = { [weak self] id in self?.outdatedPreviews.remove(id) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dimmer.invalidate()
                self?.refreshUI(animated: false)
            }
        }

        if demo != nil, CommandLine.arguments.contains("--cycle") {
            // Visual and performance check: keep switching workspaces.
            Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.perform(.switchNext) }
            }
        }
        if demo == nil {
            recoverySnapshot = recovery.load()
            let watcher = ConfigWatcher(url: ConfigStore.url) { [weak self] in self?.reloadConfig() }
            watcher.start()
            configWatcher = watcher
            if Permissions.hasAccessibility {
                startTracking()
            } else {
                Permissions.requestAccessibility()
                permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, Permissions.hasAccessibility else { return }
                        self.permissionTimer?.invalidate()
                        self.startTracking()
                    }
                }
            }
            if !Permissions.hasScreenRecording { Permissions.requestScreenRecording() }
        }
        refreshUI(animated: false)
    }

    private func startTracking() {
        guard !trackingStarted else { return }
        trackingStarted = true
        noticeCache = nil
        tracker.delegate = self
        tracker.start()
        refreshUI(animated: false)
    }

    /// Brings every parked window back on screen. Used on quit and from the menu.
    func restoreAllWindows() {
        var ops: [WindowPlacer.Operation] = []
        for (id, window) in state.windows where !window.isMinimized {
            guard case .parked = placements[id], let element = tracker.element(for: id) else { continue }
            let frame = state.placedFrame(of: id) ?? window.frame
            ops.append(.init(id: id, pid: window.pid, element: element, action: .show(frame)))
            placements[id] = .shown(frame)
        }
        placer.applyNow(ops)
        // Kept so the next launch restores membership and BSP layouts of windows that stay open.
        if demo == nil { recovery.save(state) }
    }

    func shutdown() {
        configWatcher?.stop()
        dimmer.removeAll()
        restoreAllWindows()
        frames.stopAll()
        tracker.stop()
        hotkeys.unregisterAll()
    }

    func reloadConfig() {
        let loaded = ConfigStore.load()
        warnings = loaded.warnings
        config = loaded.config
        // Rebuild membership by workspace index so windows stay where they are; existing layouts
        // and trees are kept, new gaps and defaults apply to them from now on.
        let old = state
        var fresh = WorkspaceState(config: loaded.config, displays: Displays.current())
        for ws in old.workspaces {
            let hint = fresh.workspaces.first { $0.index == ws.index }?.id
            for id in ws.windowOrder {
                guard let window = old.windows[id] else { continue }
                fresh.adoptExistingWindow(
                    WindowDescriptor(id: id, pid: window.pid, bundleID: window.bundleID, frame: window.frame),
                    workspaceHint: hint, floating: window.isFloating, hasFloatFrame: window.hasFloatFrame)
                fresh.setMinimized(id, window.isMinimized)
            }
            if let hint { fresh.restoreLayout(of: hint, mode: ws.layout, tree: ws.tree) }
        }
        for (display, active) in old.activeWorkspace {
            guard let index = old.workspace(active)?.index,
                  let id = fresh.workspaces.first(where: { $0.index == index && $0.display == display })?.id else { continue }
            _ = fresh.switchTo(id, now: .distantPast)
        }
        state = fresh
        applyTheme()
        frames.framesPerSecond = config.previewFramesPerSecond
        registerHotkeys()
        strips.values.forEach { $0.close() }
        strips.removeAll()
        commit(.init(layoutChanged: true))
    }

    /// Applies at once and is saved to the config file (the demo keeps it in memory only).
    func setTheme(_ theme: Theme) {
        config.theme = theme
        applyTheme()
        if demo == nil, !ConfigStore.setTheme(theme) {
            warnings.append("无法写入配置文件，主题设置未保存")
        }
        onChange?()
    }

    /// The sidebar, its glass and the menus all follow the app appearance.
    private func applyTheme() {
        switch config.theme {
        case .system: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
    }

    func setDimInactiveWindows(_ enabled: Bool) {
        guard demo == nil else { return }
        if !ConfigStore.setDimInactiveWindows(enabled) {
            warnings.append("无法写入配置文件，淡化设置未保存")
            onChange?()
        }
    }

    func toggleLaunchAtLogin() {
        guard LoginItem.isAvailable else { return }
        do {
            if LoginItem.isEnabled || LoginItem.needsApproval {
                try LoginItem.disable()
            } else {
                try LoginItem.enable()
                if LoginItem.needsApproval { LoginItem.openSettings() }
            }
        } catch {
            warnings.append("开机启动设置失败：\(error.localizedDescription)")
        }
        onChange?()
    }

    /// Saved to the config file, so the choice survives restarts; the file watcher reloads it.
    func setLivePreview(_ enabled: Bool) {
        guard demo == nil else { return }
        if !ConfigStore.setLivePreview(enabled) {
            warnings.append("无法写入配置文件，实时预览设置未保存")
            onChange?()
        }
    }

    private func registerHotkeys() {
        let failures = hotkeys.register(config.hotkeys) { [weak self] command in self?.perform(command) }
        warnings += failures
    }

    // MARK: Commands

    func perform(_ command: Command) {
        commit(state.perform(command, now: Date()))
    }

    func select(_ workspace: WorkspaceID) {
        commit(state.switchTo(workspace, now: Date()))
    }

    private func commit(_ transition: Transition) {
        reconcileWindows(focus: transition.focusWindow)
        refreshUI(animated: true)
        scheduleRecoverySave()
    }

    // MARK: Window placement

    private func reconcileWindows(focus: WindowID?) {
        let displayFrames = state.displays.map(\.frame)
        var ops: [WindowPlacer.Operation] = []
        var framesByWorkspace: [WorkspaceID: [WindowID: CGRect]] = [:]
        for (id, window) in state.windows where !window.isMinimized {
            guard let element = tracker.element(for: id) else { continue }
            let frames = framesByWorkspace[window.workspace] ?? state.placedFrames(in: window.workspace)
            framesByWorkspace[window.workspace] = frames
            let frame = frames[id] ?? window.frame
            let desired: Placement
            if state.isVisible(id) {
                desired = .shown(frame)
            } else {
                let display = state.displayOf(workspace: window.workspace)?.frame ?? displayFrames.first ?? .zero
                desired = .parked(ParkingGeometry.parkedOrigin(windowSize: frame.size, display: display,
                                                               allDisplays: displayFrames))
            }
            guard placements[id] != desired else { continue }
            placements[id] = desired
            pendingFrames.removeValue(forKey: id)?.cancel()
            switch desired {
            case .shown(let frame): ops.append(.init(id: id, pid: window.pid, element: element, action: .show(frame)))
            case .parked(let origin): ops.append(.init(id: id, pid: window.pid, element: element, action: .park(origin)))
            }
        }
        var focusTarget: WindowPlacer.Focus?
        if let focus, let window = state.windows[focus], let element = tracker.element(for: focus),
           let app = tracker.appElement(for: window.pid) {
            focusTarget = .init(app: app, window: element)
        }
        apply(ops, focus: focusTarget)
    }

    private func apply(_ ops: [WindowPlacer.Operation], focus: WindowPlacer.Focus?) {
        let ids = Set(ops.map(\.id))
        let shown = Set(ops.compactMap { op -> WindowID? in if case .show = op.action { op.id } else { nil } })
        inFlight.formUnion(ids)
        placer.apply(ops, focus: focus) { [weak self] in
            guard let self else { return }
            self.inFlight.subtract(ids)
            let now = Date()
            for id in shown { self.justPlaced[id] = now }
            // Re-check once AX has caught up, in case an app adjusted the size we asked for.
            for id in ids { self.scheduleSettle(id, after: 0.12) }
        }
    }

    // MARK: WindowTrackerDelegate

    func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool) {
        guard atLaunch else {
            windows.forEach(trackerWindowCreated)
            return
        }
        let displayFrames = state.displays.map(\.frame)
        for window in windows {
            let saved = recoverySnapshot.entry(for: window.id).flatMap { $0.pid == window.pid ? $0 : nil }
            let parked = ParkingGeometry.looksParked(window.frame, displays: displayFrames)
            var logical = saved?.frame ?? window.frame
            if saved == nil, parked, let main = state.mainDisplay, let area = state.availableFrame(for: main) {
                // Parked by a previous run we know nothing about: bring it to the middle of the main display.
                logical = CGRect(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2,
                                 width: window.frame.width, height: window.frame.height)
            }
            let hint = saved.flatMap { entry in state.workspaces.first { $0.index == entry.workspaceIndex }?.id }
            var descriptor = window.descriptor
            descriptor.frame = logical
            state.adoptExistingWindow(descriptor, workspaceHint: hint, floating: saved?.floating)
            state.setMinimized(window.id, window.isMinimized)
            placements[window.id] = parked ? .parked(window.frame.origin) : .shown(window.frame)
            if window.isMinimized { hub.setStatus(.minimized, for: window.id) }
        }
        for saved in recoverySnapshot.layouts {
            guard let ws = state.workspaces.first(where: { $0.index == saved.workspaceIndex }) else { continue }
            state.restoreLayout(of: ws.id, mode: saved.layout, tree: saved.tree)
        }
        recoverySnapshot = RecoveryStore.Snapshot()
        commit(.none)
    }

    func trackerWindowCreated(_ window: TrackedWindow) {
        guard state.windows[window.id] == nil else { return }
        let transition = state.assignNewWindow(window.descriptor, now: Date())
        placements[window.id] = .shown(window.frame)
        commit(transition)
    }

    func trackerWindowDestroyed(_ id: WindowID) {
        placements[id] = nil
        inFlight.remove(id)
        justPlaced[id] = nil
        userTouched.remove(id)
        if interaction?.window == id {
            interactionTimer?.invalidate()
            interactionTimer = nil
            interaction = nil
        }
        pendingFrames.removeValue(forKey: id)?.cancel()
        hub.forget(id)
        outdatedPreviews.remove(id)
        let pid = state.windows[id]?.pid
        commit(state.removeWindow(id, now: Date()))
        if let pid, !state.windows.values.contains(where: { $0.pid == pid }) { iconCache[pid] = nil }
    }

    func trackerWindowFocused(_ id: WindowID) {
        let transition = state.noteFocus(id, now: Date())
        if transition.layoutChanged {
            commit(transition)
        } else {
            // Focus order is the preview stacking order.
            scheduleUIRefresh()
        }
    }

    func trackerFocusLeftManagedWindows() {}

    func trackerWindowFrameChanged(_ id: WindowID) {
        guard !inFlight.contains(id) else { return }
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        if mouseDown, state.isTiled(id), state.isVisible(id) {
            beginInteraction(with: id)
            return
        }
        if interaction?.window == id { return }
        if mouseDown { userTouched.insert(id) }
        scheduleSettle(id, after: 0.06)
    }

    // MARK: Dragging tiled windows

    /// Follows a tiled window while the mouse button is down. AX notifications alone arrive too
    /// irregularly for a live reflow, so the frame is polled until the button is released.
    private func beginInteraction(with id: WindowID) {
        if interaction?.window == id {
            trackInteraction()
            return
        }
        if interaction != nil { finishInteraction() }
        guard case .shown(let placed) = placements[id] else { return }
        pendingFrames.removeValue(forKey: id)?.cancel()
        interaction = Interaction(window: id, start: placed, lastFrame: placed)
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackInteraction() }
        }
        RunLoop.main.add(timer, forMode: .common)
        interactionTimer = timer
        trackInteraction()
    }

    /// While an edge is dragged the split lines follow it and the neighbours resize live. A drag by
    /// the title bar only moves the window; what happens is decided on release.
    private func trackInteraction() {
        guard let current = interaction else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finishInteraction()
            return
        }
        guard let frame = tracker.element(for: current.window)?.frame, !frame.isAlmostEqual(to: current.lastFrame) else { return }
        interaction?.lastFrame = frame
        let resized = abs(frame.width - current.start.width) > 1 || abs(frame.height - current.start.height) > 1
        guard resized else { return }
        interaction?.resized = true
        // The pointer owns the dragged window; never place it while the button is down.
        placements[current.window] = .shown(frame)
        if state.resizeTiledWindow(current.window, to: frame) { reflowLive(around: current.window) }
    }

    /// Places the other windows of the dragged window's workspace, leaving the dragged one alone.
    private func reflowLive(around dragged: WindowID) {
        guard !reflowInFlight else {
            reflowPending = true
            return
        }
        guard let ws = state.windows[dragged]?.workspace, let order = state.workspace(ws)?.windowOrder else { return }
        var ops: [WindowPlacer.Operation] = []
        for id in order where id != dragged {
            guard let window = state.windows[id], !window.isMinimized, state.isVisible(id),
                  let frame = state.placedFrame(of: id), placements[id] != .shown(frame),
                  let element = tracker.element(for: id) else { continue }
            placements[id] = .shown(frame)
            ops.append(.init(id: id, pid: window.pid, element: element, action: .show(frame)))
        }
        guard !ops.isEmpty else { return }
        let ids = Set(ops.map(\.id))
        reflowInFlight = true
        inFlight.formUnion(ids)
        placer.apply(ops, focus: nil) { [weak self] in
            guard let self else { return }
            self.inFlight.subtract(ids)
            self.reflowInFlight = false
            self.updateDimming()
            if self.reflowPending, let current = self.interaction?.window {
                self.reflowPending = false
                self.reflowLive(around: current)
            }
        }
    }

    /// Mouse released: an edge drag settles the split lines; a title-bar drag swaps with the window
    /// under the pointer, joins another display or snaps back. Every window involved is placed
    /// again so each lands exactly in its cell and apps that refuse their cell are noticed.
    private func finishInteraction() {
        interactionTimer?.invalidate()
        interactionTimer = nil
        guard let done = interaction else { return }
        interaction = nil
        reflowPending = false
        let involved = state.windows[done.window].flatMap { state.workspace($0.workspace)?.windowOrder } ?? []
        if state.isTiled(done.window), let frame = tracker.element(for: done.window)?.frame {
            let resized = done.resized || abs(frame.width - done.start.width) > 1 || abs(frame.height - done.start.height) > 1
            if resized {
                _ = state.resizeTiledWindow(done.window, to: frame)
            } else if !frame.isAlmostEqual(to: done.start) {
                _ = state.dropTiledWindow(done.window, at: ScreenSpace.toAX(NSEvent.mouseLocation))
            }
        }
        for id in involved + [done.window] { placements[id] = nil }
        commit(.init(layoutChanged: true))
    }

    private func scheduleSettle(_ id: WindowID, after delay: TimeInterval) {
        guard state.isVisible(id), case .shown = placements[id] else { return }
        pendingFrames[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleFrame(of: id) }
        pendingFrames[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Accepts the user's move/resize once the mouse is released. Free windows are fitted into the
    /// window area and pushed out of the strip; tiled windows go through `settleTiled`.
    private func settleFrame(of id: WindowID) {
        pendingFrames[id] = nil
        guard !inFlight.contains(id), state.isVisible(id), case .shown(let placed) = placements[id] else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            // Still dragging or resizing: never fight the pointer.
            if state.isTiled(id) {
                beginInteraction(with: id)
                return
            }
            userTouched.insert(id)
            scheduleSettle(id, after: 0.08)
            return
        }
        let byUser = userTouched.remove(id) != nil
        // Only the settle right after our own placement may conclude that the app refused the frame.
        let afterPlacement = justPlaced.removeValue(forKey: id).map { Date().timeIntervalSince($0) < 1 } ?? false
        guard let element = tracker.element(for: id), let frame = element.frame, let window = state.windows[id] else { return }
        if frame.isAlmostEqual(to: placed) { return }
        if state.isTiled(id) {
            settleTiled(id, frame: frame, placed: placed, byUser: byUser, afterPlacement: afterPlacement)
            return
        }

        if let display = state.displayContaining(frame), display != state.workspace(window.workspace)?.display {
            state.moveWindowToActiveWorkspace(id, of: display)
        }
        if let corrected = state.updateFrame(id, to: frame) {
            if corrected.isAlmostEqual(to: placed) {
                // We already asked for this and the app refused (minimum size, character grid...).
                state.updateFrame(id, to: frame, constrain: false)
                placements[id] = .shown(frame)
            } else {
                placements[id] = .shown(corrected)
                apply([.init(id: id, pid: window.pid, element: element, action: .show(corrected))], focus: nil)
            }
        } else {
            placements[id] = .shown(frame)
        }
        refreshUI(animated: true)
        scheduleRecoverySave()
    }

    /// A drag swaps with the window under the pointer, joins another display or snaps back; an edge
    /// drag moves split lines. Changes the app makes on its own are accepted when they stay in the
    /// cell, floated when the app refuses the cell's size, and otherwise undone once.
    private func settleTiled(_ id: WindowID, frame: CGRect, placed: CGRect, byUser: Bool, afterPlacement: Bool) {
        if byUser {
            let resized = abs(frame.width - placed.width) > 1 || abs(frame.height - placed.height) > 1
            if resized {
                _ = state.resizeTiledWindow(id, to: frame)
            } else {
                _ = state.dropTiledWindow(id, at: ScreenSpace.toAX(NSEvent.mouseLocation))
            }
            // Wherever the window ended up, its (possibly new) cell is applied again.
            placements[id] = .shown(frame)
            commit(.init(layoutChanged: true))
            return
        }
        let refused = frame.width > placed.width + 2 || frame.height > placed.height + 2
        if afterPlacement, refused, state.floatWindowRefusingCell(id, actualSize: frame.size) {
            let app = state.windows[id].flatMap { tracker.application(for: $0.pid)?.localizedName } ?? "窗口"
            warnings.append("「\(app)」的最小尺寸放不进 BSP 格子，已改为浮动")
            placements[id] = .shown(frame)
            commit(.init(layoutChanged: true))
            return
        }
        if afterPlacement || placed.insetBy(dx: -2, dy: -2).contains(frame) {
            // Settled near its cell (character grids, size increments), or the app insists: accept it.
            placements[id] = .shown(frame)
            refreshUI(animated: true)
            return
        }
        guard let element = tracker.element(for: id), let pid = state.windows[id]?.pid else { return }
        apply([.init(id: id, pid: pid, element: element, action: .show(placed))], focus: nil)
    }

    func trackerWindowMinimized(_ id: WindowID, minimized: Bool) {
        state.setMinimized(id, minimized)
        hub.setStatus(minimized ? .minimized : .live, for: id)
        if minimized {
            placements[id] = nil
        } else if let frame = tracker.element(for: id)?.frame {
            placements[id] = .shown(frame)
        }
        commit(.none)
    }

    // MARK: Displays

    private func displaysChanged() {
        state.updateDisplays(Displays.current())
        dimmer.invalidate()
        // Parking spots depend on the display arrangement; re-park everything hidden.
        for (id, placement) in placements { if case .parked = placement { placements[id] = .parked(.zero) } }
        for (display, strip) in strips where state.display(display) == nil {
            strip.close()
            strips[display] = nil
        }
        commit(.init(layoutChanged: true))
    }

    // MARK: Strip UI

    private func scheduleUIRefresh() {
        guard !uiRefreshScheduled else { return }
        uiRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.uiRefreshScheduled = false
            self?.refreshUI(animated: true)
        }
    }

    func refreshUI(animated: Bool) {
        let notice = currentNotice()
        for display in state.displays {
            guard let available = state.availableFrame(for: display.id),
                  let stripFrame = state.stripFrame(for: display.id) else { continue }
            let controller = strips[display.id] ?? makeStrip(for: display.id)
            let model = controller.model
            let previewSize = StripMetrics.previewSize(strip: state.strip, aspect: available.width / max(available.height, 1))
            let cards = state.workspaces(on: display.id).sorted { $0.index < $1.index }.map { ws in
                cardModel(for: ws, in: available)
            }
            if model.notice != notice { model.notice = notice }
            model.update(cards: cards, activeID: state.activeWorkspace[display.id], previewSize: previewSize,
                         position: state.strip.position, animation: animated ? StripMotion.select : nil)
            controller.place(stripFrame)
        }
        updateCaptureSet()
        updateDimming()
        onChange?()
    }

    /// Overlays follow the frames we placed the windows at.
    private func updateDimming() {
        guard demo == nil else { return }
        dimmer.amount = config.dim.amount
        var targets: [WindowID: CGRect] = [:]
        for id in state.windowsToDim() {
            if case .shown(let frame) = placements[id] { targets[id] = frame }
        }
        // Re-ordering overlays is a window server round trip per overlay: only on focus or target changes.
        dimmer.update(targets, focus: state.focusedWindow)
    }

    private func makeStrip(for display: DisplayID) -> StripController {
        let model = StripModel(hub: hub)
        model.icon = { [weak self] pid in self?.icon(for: pid) }
        model.onSelect = { [weak self] id in self?.select(id) }
        model.onMoveFocusedWindow = { [weak self] id in self?.perform(.moveWindow(id)) }
        model.onMoveWorkspaceToNextDisplay = { [weak self] in
            guard let self else { return }
            _ = self.state.noteFocusedDisplay(display)
            self.perform(.moveWorkspaceToNextDisplay)
        }
        model.onNoticeAction = { action in
            switch action {
            case .openAccessibility: Permissions.openAccessibilitySettings()
            case .openScreenRecording: Permissions.openScreenRecordingSettings()
            case .openConfig: ConfigStore.reveal()
            }
        }
        model.onVisibleCardsChange = { [weak self] in self?.updateCaptureSet() }
        if state.strip.showsWallpaper {
            WallpaperCache.image(for: display) { [weak model] image in model?.wallpaper = image }
        }
        let controller = StripController(model: model)
        strips[display] = controller
        return controller
    }

    private func cardModel(for ws: Workspace, in available: CGRect) -> CardModel {
        let frames = state.placedFrames(in: ws.id)
        let slots = state.previewOrder(of: ws.id).compactMap { id -> SlotModel? in
            guard let window = state.windows[id], let f = frames[id] else { return nil }
            let rect = CGRect(x: (f.minX - available.minX) / available.width, y: (f.minY - available.minY) / available.height,
                              width: f.width / available.width, height: f.height / available.height)
            return SlotModel(id: id, rect: rect, pid: window.pid,
                             status: window.isMinimized ? .minimized : hub.status(for: id))
        }
        return CardModel(id: ws.id, index: ws.index, name: ws.name, layout: ws.layout, slots: slots)
    }

    /// Only windows of cards currently scrolled into view are captured.
    /// Captures follow `PreviewPlan`: other workspaces stream (or get a still when live previews
    /// are off), the workspace on screen is paused, and only cards scrolled into view are captured.
    private func updateCaptureSet() {
        // Windows of a workspace that just left the screen changed while it was active.
        let active = Set(state.activeWorkspace.values)
        for id in lastActiveWorkspaces.subtracting(active) {
            outdatedPreviews.formUnion(state.workspace(id)?.windowOrder ?? [])
        }
        lastActiveWorkspaces = active

        var sizes: [WindowID: CGSize] = [:]
        var visibleCards: Set<WorkspaceID> = []
        for display in state.displays {
            guard let model = strips[display.id]?.model, let available = state.availableFrame(for: display.id) else { continue }
            let scale = (NSScreen.screen(for: display.id)?.backingScaleFactor ?? 2) * model.previewSize.width / available.width
            for ws in state.workspaces(on: display.id) where model.visibleCards.contains(ws.id) {
                visibleCards.insert(ws.id)
                let frames = state.placedFrames(in: ws.id)
                for id in ws.windowOrder {
                    guard let window = state.windows[id], !window.isMinimized, let frame = frames[id] else { continue }
                    sizes[id] = CGSize(width: min(max(frame.width * scale, 48), 720),
                                       height: min(max(frame.height * scale, 48), 720))
                }
            }
        }
        let current = Set(sizes.keys.filter { hub.hasFrame($0) && !outdatedPreviews.contains($0) })
        let plan = PreviewPlan.make(for: state, visibleCards: visibleCards, current: current)
        frames.setDesired(live: sizes.filter { plan.live.contains($0.key) }, still: sizes.filter { plan.still.contains($0.key) })
    }

    /// Recomputed at most once a second: refreshes follow every focus change and settle.
    private func currentNotice() -> StripNotice? {
        guard demo == nil else { return nil }
        let now = Date()
        if let cached = noticeCache, now.timeIntervalSince(cached.at) < 1 { return cached.notice }
        let notice = computeNotice()
        noticeCache = (notice, now)
        return notice
    }

    private func computeNotice() -> StripNotice? {
        if !Permissions.hasAccessibility {
            return StripNotice(text: "需要辅助功能权限才能管理窗口，点按打开设置", symbol: "hand.raised.fill", action: .openAccessibility)
        }
        if !Permissions.hasScreenRecording {
            return StripNotice(text: "需要屏幕录制权限才能显示实时预览，点按打开设置", symbol: "record.circle", action: .openScreenRecording)
        }
        if Permissions.systemStageManagerEnabled {
            return StripNotice(text: "请关闭系统「台前调度」以免与工作区冲突", symbol: "exclamationmark.triangle.fill", action: nil)
        }
        return nil
    }

    func icon(for pid: pid_t) -> CGImage? {
        if let cached = iconCache[pid] { return cached }
        let image = demo?.icon(for: pid) ?? NSRunningApplication(processIdentifier: pid)?.icon
        // Rendered once at the largest size a preview shows (30 pt at 2x), instead of keeping the
        // full multi-resolution icon and converting it on every layer assignment.
        let small = image.flatMap { Self.render($0, pixels: 64) }
        iconCache[pid] = small
        return small
    }

    private static func render(_ image: NSImage, pixels: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    // MARK: Recovery

    private func scheduleRecoverySave() {
        guard demo == nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            self.recovery.saveLater(self.state)
        }
    }
}
