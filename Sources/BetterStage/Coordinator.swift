import AppKit
import WorkspaceCore

/// Glue between the pure workspace model and the system: window events in, window placement,
/// focus and the stage out. Tiled windows are placed by their workspace's BSP tree or
/// stack and kept there by the placement supervisor; the user's drags and edge resizes on them
/// are translated back into tree operations.
///
/// Only the main display is managed. Windows on other displays are followed but left alone:
/// one dragged onto the main display joins its workspace, one dragged off it is let go.
@MainActor
final class Coordinator: WindowTrackerDelegate {
    var state: WorkspaceState
    /// Every connected display; the state only gets the main one.
    var screens: [DisplayInfo]
    private(set) var config: ResolvedConfig
    var warnings: [String] = []
    let demo: DemoContent?

    let tracker = WindowTracker()
    let supervisor: PlacementSupervisor
    let hotkeys = HotkeyCenter()
    let dimmer = Dimmer()
    let recovery: RecoveryStore
    /// The menu bar marks, the shelf, the overview and everything else on screen.
    lazy var stage = StageSurfaces()
    /// Titles of windows, populated asynchronously off the main thread and updated via AX events.
    var cardTitles: [WindowID: String] = [:]
    var titleGenerations: [WindowID: UInt64] = [:]
    var titleGenerationCounter: UInt64 = 0
    var pendingTitleRefreshes: Set<WindowID> = []
    var titleRefreshWork: DispatchWorkItem?
    var titleRefreshCoalesceInterval: TimeInterval = 0.04
    var lastTitleRefresh: [WindowID: ContinuousClock.Instant] = [:]
    var pendingFrames: [WindowID: DispatchWorkItem] = [:]
    /// Free windows the user moved or resized: their frame changed while the pointer held them.
    var userTouched: Set<WindowID> = []
    /// Where the left button went down, while it is down.
    struct Press {
        /// In AX coordinates.
        let point: CGPoint
        /// Managed windows it may have gone down on, with their frames then as the window server
        /// has them: the one under it and those whose edges are within reach.
        let candidates: [WindowID: CGRect]
        /// The first of them whose frame changed: the only one the user can be moving or resizing
        /// until the release.
        var window: WindowID?
    }
    var press: Press?
    var mouseMonitor: Any?
    /// A tiled window the user is dragging, by its title bar or an edge.
    struct Interaction {
        let window: WindowID
        /// Where it was when the drag began, and where the button went down.
        let start: CGRect
        let grab: CGPoint
        /// Its workspace's tree then; edge drags are measured from it.
        let tree: BSPTree?
        var lastFrame: CGRect
        /// Nil until the frame shows what the user does.
        var gesture: DragGesture?

        /// Takes in a frame the window reached. Its first change decides the gesture; a resize then
        /// gains the grabbed edges that moved since, and a move stays a move whatever its size does.
        mutating func follow(_ frame: CGRect) -> DragGesture? {
            lastFrame = frame
            let seen = DragGesture.classify(start: start, grab: grab, current: frame)
            switch (gesture, seen) {
            case (nil, _): gesture = seen
            case (.resize(let edges)?, .resize(let more)?): gesture = .resize(edges.union(more))
            default: break
            }
            return gesture
        }
    }
    var interaction: Interaction?
    /// The tree when a split line's handle began to be dragged.
    var splitBaseline: BSPTree?
    var interactionTimer: Timer?
    /// Live reflow placements still running; a newer request waits for them instead of piling up.
    var reflowInFlight = false
    var reflowPending = false
    var recoverySnapshot = RecoveryStore.Snapshot()
    /// Global hotkeys are off while the settings record a shortcut.
    var shortcutsPaused = false
    var saveScheduled = false
    /// Confirmed by the frontmost app's AX notification, separately from a pending focus request.
    var observedFocus: WindowID?
    /// Tracked app owning a focused non-standard window (dialog, sheet, inspector).
    var observedDialogPID: pid_t?
    /// Live window bounds lookup for dimming overlays; injectable for tests.
    var resolveDimFrames: ([WindowID]) -> [WindowID: CGRect] = ScreenWindows.onscreenFrames(for:)
    var uiRefreshScheduled = false
    var focusRefreshScheduled = false
    var trackingStarted = false
    var permissionTimer: Timer?
    /// Small pre-rendered app icons; dropped once an app has no managed windows left.
    var iconCache: [pid_t: CGImage] = [:]
    var appNameCache: [pid_t: String] = [:]
    var cachedHotkeys: [WorkspaceID: String] = [:]
    var cachedNotices: [PanelState.Notice] = []
    var cachedSplits: (workspace: WorkspaceID, splits: [BSPSplit])?

    /// Called after every UI refresh, e.g. to update the status item.
    var onChange: (() -> Void)?

    init(demo: Bool, recovery: RecoveryStore = .standard, placer: WindowPlacer = WindowPlacer()) {
        self.recovery = recovery
        self.supervisor = PlacementSupervisor(placer: placer)
        if demo { SettingsStore.demo = DemoContent.settings() }
        let loaded = SettingsStore.load()
        config = loaded.config
        warnings = loaded.warnings
        L10n.language = loaded.config.language
        screens = Displays.current()
        state = WorkspaceState(config: loaded.config, displays: Self.managed(screens))
        if demo {
            let content = DemoContent()
            self.demo = content
            content.populate(&state)
        } else {
            self.demo = nil
        }
    }

    // MARK: Lifecycle

    func start() {
        setUpStage()
        stage.appearance.startObserving()
        applyTheme()
        rebuildHotkeyCache()
        refreshNotices()
        registerHotkeys()
        supervisor.displays = { [weak self] in self?.screenFrames ?? [] }
        supervisor.onRefusal = { [weak self] id, size in self?.windowRefusedCell(id, size: size) }
        // Free windows: see what the app made of the frame, as after the user moved them.
        supervisor.onPlaced = { [weak self] ids in ids.forEach { self?.scheduleSettle($0, after: 0.12) } }
        supervisor.onSettled = { [weak self] in self?.updateDimming() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dimmer.invalidate()
                self?.refreshNotices()
                self?.refreshUI(animated: false)
            }
        }

        if demo != nil, CommandLine.arguments.contains("--cycle") {
            // Visual and performance check: keep switching workspaces.
            Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.perform(.switchNext) }
            }
        }
        if demo != nil, let i = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.indices.contains(i + 1) {
            // Screenshots of single surfaces: --open panel | settings | overview | deck | fan | shelf.
            let what = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                switch what {
                case "panel": self.stage.menuBar.showPanel()
                case "settings": self.openSettings()
                case "overview": self.openOverview()
                case "shelf": self.stage.shelf.show(.browse)
                case "toast":
                    if let main = self.state.mainDisplay, let frame = self.state.display(main)?.visibleFrame {
                        let band = self.state.shelfFrame(for: main)
                        self.stage.toast.show(tr("Switched to Code", "已切换到 Code"), symbol: "square.grid.2x2",
                                              centeredOn: frame.midX, bottom: band?.maxY ?? (frame.minY + 116), duration: 60)
                    }
                case "deck":
                    if let deck = self.state.workspaces.first(where: { $0.layout == .stack }) { self.select(deck.id) }
                case "fan":
                    if let deck = self.state.workspaces.first(where: { $0.layout == .stack }) { self.select(deck.id) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.openFan() }
                default: break
                }
            }
        }
        if demo != nil, CommandLine.arguments.contains("--tour") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.runTour() }
        }
        if demo == nil {
            recoverySnapshot = recovery.load()
            if Permissions.hasAccessibility {
                startTracking()
            } else {
                permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, Permissions.hasAccessibility else { return }
                        self.permissionTimer?.invalidate()
                        self.refreshNotices()
                        self.startTracking()
                    }
                }
            }
            if stage.onboarding.isNeeded { stage.onboarding.show() }
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                let down = event.type == .leftMouseDown
                MainActor.assumeIsolated { self?.mouseButton(down: down) }
            }
        }
        refreshUI(animated: false)
    }

    func startTracking() {
        guard !trackingStarted else { return }
        trackingStarted = true
        tracker.delegate = self
        tracker.start()
        refreshUI(animated: false)
    }

    /// Brings every parked window back on screen. Used on quit and from the menu.
    func restoreAllWindows() {
        let displayFrames = screenFrames
        var requests: [PlacementSupervisor.Request] = []
        for (id, window) in state.windows where !window.isMinimized && !window.isFullscreen {
            guard let element = tracker.element(for: id) else { continue }
            switch supervisor.target(of: id) {
            case .shown: continue
            case .parked: break
            case nil:
                // Not placed since its app was hidden: back only if it was parked before.
                guard let frame = element.frame, ParkingGeometry.looksParked(frame, displays: displayFrames) else { continue }
            }
            let frame = state.placedFrame(of: id) ?? window.frame
            requests.append(.init(id: id, pid: window.pid, element: element, target: .shown(frame), followup: .none))
        }
        supervisor.applyNow(requests)
        // Kept so the next launch restores membership and BSP layouts of windows that stay open.
        if demo == nil { recovery.save(state) }
    }

    func shutdown() {
        titleRefreshWork?.cancel()
        titleRefreshWork = nil
        pendingTitleRefreshes.removeAll()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        dimmer.removeAll()
        tearDownStage()
        restoreAllWindows()
        demo?.stop()
        tracker.stop()
        hotkeys.unregisterAll()
    }

    /// Applies the stored settings.
    func applySettings() {
        let loaded = SettingsStore.load()
        warnings = loaded.warnings
        let languageChanged = config.language != loaded.config.language
        config = loaded.config
        L10n.language = config.language
        // Rebuild membership by workspace index so windows stay where they are; existing layouts,
        // trees and stacks are kept, new gaps and defaults apply to them from now on.
        let old = state
        var fresh = WorkspaceState(config: loaded.config, displays: Self.managed(screens))
        for ws in old.workspaces {
            let hint = fresh.workspaces.first { $0.index == ws.index }?.id
            for id in ws.windowOrder {
                guard let window = old.windows[id] else { continue }
                fresh.adoptExistingWindow(
                    WindowDescriptor(id: id, pid: window.pid, bundleID: window.bundleID, frame: window.frame),
                    workspaceHint: hint, floating: window.isFloating, hasFloatFrame: hint != nil ? window.hasFloatFrame : nil)
                fresh.setMinimized(id, window.isMinimized)
                fresh.setFullscreen(id, window.isFullscreen)
                if window.isAppHidden { fresh.setAppHidden(pid: window.pid, true) }
            }
            if let hint {
                fresh.restoreLayout(of: hint, mode: ws.layout, tree: ws.tree, stack: ws.stack)
            }
        }
        for (display, active) in old.activeWorkspace {
            guard let index = old.workspace(active)?.index,
                  let id = fresh.workspaces.first(where: { $0.index == index && $0.display == display })?.id else { continue }
            _ = fresh.switchTo(id, now: .distantPast)
        }
        fresh.restoreFocus(window: old.focusedWindow, display: old.focusedDisplay)
        state = fresh
        applyTheme()
        rebuildHotkeyCache()
        registerHotkeys()
        refreshSettings()
        // SwiftUI views follow the language on their own (see `L10n`); the settings window's
        // title does not.
        if languageChanged { stage.settings.rebuild() }
        commit(.init(layoutChanged: true))
    }

    /// The stage surfaces and settings follow the configured appearance and interface style.
    func applyTheme() {
        stage.appearance.apply(theme: config.theme, style: config.style)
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
            warnings.append(tr("Failed to update launch at login: \(error.localizedDescription)", "无法设置登录时启动：\(error.localizedDescription)"))
        }
        onChange?()
    }

    func registerHotkeys() {
        guard !shortcutsPaused else { return }
        var bindings: [KeyCombo: () -> Void] = [:]
        for binding in config.hotkeys {
            bindings[binding.combo] = { [weak self] in self?.perform(binding.command, shortcut: binding.combo) }
        }
        if stage.fan.isOpen {
            // The open fan owns these chords even if the user assigned them to other commands.
            let modifiers: Set<KeyModifier> = stage.fanHeldByKeys ? [.control, .option] : []
            for (key, step) in [("up", -1), ("down", 1), ("left", -1), ("right", 1)] {
                bindings[KeyCombo(key: key, modifiers: modifiers)] = { [weak self] in self?.stage.fan.step(step) }
            }
            bindings[KeyCombo(key: "escape", modifiers: modifiers)] = { [weak self] in self?.cancelFan() }
            if !stage.fanHeldByKeys {
                bindings[KeyCombo(key: "return", modifiers: [])] = { [weak self] in self?.commitFan() }
            }
        }
        let failures = hotkeys.register(bindings)
        warnings += failures.filter { !warnings.contains($0) }
    }

    /// While the settings record a shortcut, its keys must reach them instead of running a command.
    func pauseShortcuts(_ paused: Bool) {
        guard paused != shortcutsPaused else { return }
        shortcutsPaused = paused
        stage.overviewTimer?.cancel()
        stage.fanTimer?.cancel()
        if paused {
            hotkeys.unregisterAll()
        } else {
            registerHotkeys()
        }
    }

    // MARK: Commands

    func perform(_ command: Command, shortcut: KeyCombo? = nil) {
        guard !routeToOpenSurface(command, shortcut: shortcut) else { return }
        commit(state.perform(command, now: Date()))
    }

    func select(_ workspace: WorkspaceID) {
        commit(state.switchTo(workspace, now: Date()))
    }

    /// `completion` runs once the windows are placed.
    func commit(_ transition: Transition, completion: (() -> Void)? = nil) {
        cachedSplits = nil
        reconcileWindows(focus: transition.focusWindow) { [weak self] in
            self?.updateDimming()
            completion?()
        }
        refreshUI(animated: true)
        scheduleRecoverySave()
    }

    // MARK: Window placement

    /// Asks the supervisor for every window's place: its cell or free frame when its workspace is
    /// on screen, a parking spot otherwise. Windows already there are left alone.
    func reconcileWindows(focus: WindowID?, completion: (() -> Void)? = nil) {
        let displayFrames = screenFrames
        var requests: [PlacementSupervisor.Request] = []
        let plan = state.placementPlan(excluding: interaction?.window)
        requests.reserveCapacity(plan.count)
        for entry in plan {
            guard let element = tracker.element(for: entry.id) else { continue }
            if entry.isVisible {
                requests.append(.init(id: entry.id, pid: entry.pid, element: element, target: .shown(entry.frame),
                                      followup: entry.isTiled ? .check : .report))
            } else {
                let display = entry.display.flatMap { state.display($0)?.frame } ?? displayFrames.first ?? .zero
                let origin = ParkingGeometry.parkedOrigin(windowSize: entry.frame.size, display: display, allDisplays: displayFrames)
                requests.append(.init(id: entry.id, pid: entry.pid, element: element, target: .parked(origin), followup: .check))
            }
        }
        var focusTarget: WindowPlacer.Focus?
        if let focus, let window = state.windows[focus], let element = tracker.element(for: focus),
           let app = tracker.appElement(for: window.pid) {
            focusTarget = .init(app: app, window: element)
        }
        supervisor.apply(requests, focus: focusTarget, completion: completion)
    }

    /// The window's current target as a request, for putting it back.
    func placementRequest(for id: WindowID) -> PlacementSupervisor.Request? {
        guard let window = state.windows[id], let element = tracker.element(for: id),
              let target = supervisor.target(of: id) else { return nil }
        let followup: PlacementSupervisor.Followup = state.isTiled(id) || !state.isVisible(id) ? .check : .report
        return .init(id: id, pid: window.pid, element: element, target: target, followup: followup)
    }

    /// The app keeps the window larger than its cell: it stays in the layout, whose cells make
    /// room for it where they can. A window that went to native full screen meanwhile only gives
    /// its cell back.
    func windowRefusedCell(_ id: WindowID, size: CGSize) {
        guard state.isTiled(id) else { return }
        if tracker.element(for: id)?.isFullScreen == true {
            state.setFullscreen(id, true)
            supervisor.invalidate(id)
        } else {
            guard state.windowRefusedCell(id, actualSize: size) else { return }
        }
        commit(.init(layoutChanged: true))
    }

    // MARK: WindowTrackerDelegate

    func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool) {
        guard atLaunch else {
            windows.forEach(trackerWindowCreated)
            return
        }
        let displayFrames = screenFrames
        for window in windows {
            recordKnownTitle(window.title, for: window.id)
            let parked = ParkingGeometry.looksParked(window.frame, displays: displayFrames)
            // Parked windows were ours; anything else showing on another display stays unmanaged.
            guard parked || isOnMainDisplay(window.frame) else { continue }
            let saved = recoverySnapshot.entry(for: window.id).flatMap { $0.pid == window.pid ? $0 : nil }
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
            if window.isAppHidden { state.setAppHidden(pid: window.pid, true) }
        }
        for saved in recoverySnapshot.layouts {
            guard let ws = state.workspaces.first(where: { $0.index == saved.workspaceIndex }) else { continue }
            state.restoreLayout(of: ws.id, mode: saved.layout, tree: saved.tree, stack: saved.stack ?? WindowStack())
        }
        recoverySnapshot = RecoveryStore.Snapshot()
        commit(.none)
    }

    func trackerWindowCreated(_ window: TrackedWindow) {
        guard state.windows[window.id] == nil, isOnMainDisplay(window.frame) else { return }
        recordKnownTitle(window.title, for: window.id)
        let transition = state.assignNewWindow(window.descriptor, now: Date())
        if window.isAppHidden { state.setAppHidden(pid: window.pid, true) }
        commit(transition)
    }

    func trackerWindowDestroyed(_ id: WindowID) {
        let pid = state.windows[id]?.pid
        forget(id)
        commit(state.removeWindow(id, now: Date()))
        dropIcon(ifUnusedBy: pid)
    }

    /// The window was moved off the main display: it stays where the user put it, unmanaged.
    func releaseWindow(_ id: WindowID) {
        let pid = state.windows[id]?.pid
        forget(id)
        state.releaseWindow(id)
        commit(.none)
        dropIcon(ifUnusedBy: pid)
    }

    /// Drops what is kept about a window that is no longer managed.
    func forget(_ id: WindowID) {
        supervisor.forget(id)
        if observedFocus == id { observedFocus = nil }
        userTouched.remove(id)
        if interaction?.window == id {
            interactionTimer?.invalidate()
            interactionTimer = nil
            interaction = nil
        }
        pendingFrames.removeValue(forKey: id)?.cancel()
        pendingTitleRefreshes.remove(id)
        lastTitleRefresh[id] = nil
        titleGenerations[id] = nil
        cardTitles[id] = nil
    }

    func dropIcon(ifUnusedBy pid: pid_t?) {
        if let pid, !state.windows.values.contains(where: { $0.pid == pid }) {
            iconCache[pid] = nil
            appNameCache[pid] = nil
            supervisor.forget(pid: pid)
        }
    }

    /// A window that is not managed came onto the main display (dragged over, restored there, or
    /// moved by macOS from a display that went away): it joins the workspace shown there once the
    /// pointer lets go of it.
    func adoptIfOnMainDisplay(_ id: WindowID) {
        if NSEvent.pressedMouseButtons & 1 != 0 {
            scheduleSettle(id, after: 0.08)
            return
        }
        guard adopt(id) else { return }
        commit(.none)
        // It usually has keyboard focus already, which was ignored while it was elsewhere.
        tracker.reportFrontmostFocus()
    }

    /// Returns false when the window is not shown on the main display.
    func adopt(_ id: WindowID) -> Bool {
        // The frame alone first: most windows that move are elsewhere and stay unmanaged.
        guard state.windows[id] == nil, let frame = tracker.element(for: id)?.frame, isOnMainDisplay(frame),
              !ParkingGeometry.looksParked(frame, displays: screenFrames),
              let window = tracker.describe(id), !window.isMinimized else { return false }
        recordKnownTitle(window.title, for: id)
        state.adoptExistingWindow(window.descriptor, workspaceHint: nil)
        if window.isAppHidden { state.setAppHidden(pid: window.pid, true) }
        return true
    }

    func trackerWindowFocused(_ id: WindowID) {
        observedFocus = id
        observedDialogPID = nil
        if demo == nil, state.windows[id] != nil,
           !tracker.observesTitleNotifications(for: id) || cardTitles[id] == nil {
            scheduleTitleRefresh(for: [id], force: false, minInterval: .seconds(2))
        }
        let transition = state.noteFocus(id, now: Date())
        if transition.layoutChanged {
            commit(transition)
        } else {
            // Focus order is the preview stacking order.
            scheduleFocusRefresh()
        }
    }

    func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?) {
        guard observedFocus != nil || observedDialogPID != dialogOwnerPID else { return }
        observedFocus = nil
        observedDialogPID = dialogOwnerPID
        scheduleFocusRefresh()
    }

    func trackerWindowFrameChanged(_ id: WindowID) {
        // Our own placements echo back while they run.
        guard !supervisor.isPlacing(id) else { return }
        if isGrabbed(id) {
            if state.isTiled(id), state.isVisible(id) {
                beginInteraction(with: id)
                return
            }
            userTouched.insert(id)
            beginFreeDrag(id)
        }
        if interaction?.window == id { return }
        scheduleSettle(id, after: 0.06)
    }

    func trackerApplication(_ pid: pid_t, hidden: Bool) {
        for (id, window) in state.windows where window.pid == pid { supervisor.invalidate(id) }
        state.setAppHidden(pid: pid, hidden)
        commit(.init(layoutChanged: true))
    }

    // MARK: Pointer

    func mouseButton(down: Bool) {
        guard !down else {
            press = pressTarget(at: ScreenSpace.toAX(NSEvent.mouseLocation))
            // ⌥-click and ⌥-drag in apps are not a hold for the overview.
            stage.overviewTimer?.cancel()
            stage.fanTimer?.cancel()
            return
        }
        press = nil
        if interaction != nil { finishInteraction() }
        if stage.freeDrag != nil { finishFreeDrag() }
        // Closing a window in the background does not always report it gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated { self?.tracker.collectClosedWindows() }
        }
    }

    /// Whether the user rather than the app is moving or resizing the window: the left button is
    /// down and went down on it. Without a recorded press (it went down on our own panel, say)
    /// the pointer has to be on it now. `claim` is for a frame that just changed: the first
    /// window that may have the press and moves gets it.
    func isGrabbed(_ id: WindowID, claim: Bool = true) -> Bool {
        guard NSEvent.pressedMouseButtons & 1 != 0, state.isVisible(id) else { return false }
        guard var current = press else {
            return pressTarget(at: ScreenSpace.toAX(NSEvent.mouseLocation)).candidates[id] != nil
        }
        if let held = current.window { return held == id }
        guard claim, current.candidates[id] != nil else { return false }
        // Once one moves, a neighbour within reach of the same spot is never taken for it.
        current.window = id
        press = current
        return true
    }

    /// A press at the point on the windows that may have it (see `DragGesture.pressed`); none of
    /// them is held yet. Windows behind one that is not managed cannot be.
    func pressTarget(at point: CGPoint) -> Press {
        // Windows never shown have no number yet (-1).
        let ours = Set(NSApp.windows.compactMap { UInt32(exactly: $0.windowNumber) })
        let windows = ScreenWindows.onScreen().filter { !ours.contains($0.id) }
        var candidates: [WindowID: CGRect] = [:]
        for window in DragGesture.pressed(at: point, in: windows) where state.windows[WindowID(window.id)] != nil {
            candidates[WindowID(window.id)] = window.frame
        }
        return Press(point: point, candidates: candidates)
    }

    // MARK: Dragging tiled windows

    /// Follows a tiled window while the mouse button is down. AX notifications alone arrive too
    /// irregularly for a live reflow, so the frame is polled until the button is released.
    func beginInteraction(with id: WindowID) {
        if interaction?.window == id {
            trackInteraction()
            return
        }
        if interaction != nil { finishInteraction() }
        let pressed = press.flatMap { $0.window == id ? $0 : nil }
        guard let start = pressed?.candidates[id] ?? supervisor.frame(of: id) else { return }
        pendingFrames.removeValue(forKey: id)?.cancel()
        // The pointer owns the window now; nothing places or checks it until the release.
        supervisor.record(id, at: start)
        let tree = state.windows[id].flatMap { state.workspace($0.workspace)?.tree }
        interaction = Interaction(window: id, start: start, grab: pressed?.point ?? ScreenSpace.toAX(NSEvent.mouseLocation),
                                  tree: tree, lastFrame: start)
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackInteraction() }
        }
        RunLoop.main.add(timer, forMode: .common)
        interactionTimer = timer
        trackInteraction()
    }

    /// While an edge is dragged the split lines follow it and the neighbours resize live. A drag by
    /// the title bar only moves the window; what happens is decided on release.
    func trackInteraction() {
        guard let current = interaction else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finishInteraction()
            return
        }
        guard let frame = tracker.element(for: current.window)?.frame, !frame.isAlmostEqual(to: current.lastFrame) else { return }
        supervisor.record(current.window, at: frame)
        switch interaction?.follow(frame) {
        case .move?:
            // Show where it would land.
            dragMoved(current.window, at: ScreenSpace.toAX(NSEvent.mouseLocation))
        case .resize(let edges)?:
            if state.resizeTiledWindow(current.window, to: frame, edges: edges, from: current.tree) {
                reflowLive(around: current.window)
            }
        case nil:
            break
        }
    }

    /// Places the other windows of the dragged window's workspace, leaving the dragged one alone.
    func reflowLive(around dragged: WindowID) {
        guard !reflowInFlight else {
            reflowPending = true
            return
        }
        guard let ws = state.windows[dragged]?.workspace, let order = state.workspace(ws)?.windowOrder else { return }
        let frames = state.placedFrames(in: ws)
        var requests: [PlacementSupervisor.Request] = []
        for id in order where id != dragged {
            guard let window = state.windows[id], !window.isSuspended, state.isVisible(id),
                  let frame = frames[id], supervisor.target(of: id) != .shown(frame),
                  let element = tracker.element(for: id) else { continue }
            requests.append(.init(id: id, pid: window.pid, element: element, target: .shown(frame), followup: .none))
        }
        guard !requests.isEmpty else { return }
        reflowInFlight = true
        supervisor.apply(requests, focus: nil) { [weak self] in
            guard let self else { return }
            self.reflowInFlight = false
            self.updateDimming()
            if self.reflowPending, let current = self.interaction?.window {
                self.reflowPending = false
                self.reflowLive(around: current)
            }
        }
    }

    /// Mouse released: an edge drag settles the split lines; a move swaps with the window under the
    /// pointer, takes a side of its cell, joins another display or snaps back. A size macOS or the
    /// app gave the window on the way, e.g. tiling it against the screen edge, changes nothing.
    /// Every window involved is placed again so each lands exactly in its cell and apps that refuse
    /// their cell are noticed.
    func finishInteraction() {
        interactionTimer?.invalidate()
        interactionTimer = nil
        guard var done = interaction else { return }
        interaction = nil
        reflowPending = false
        let involved = state.windows[done.window].flatMap { state.workspace($0.workspace)?.windowOrder } ?? []
        let frame = tracker.element(for: done.window)?.frame
        let gesture = frame.map { done.follow($0) } ?? done.gesture
        let resized = if case .resize = gesture { true } else { false }
        if !resized, dragEnded(done.window) { return }
        if state.isTiled(done.window), let frame {
            switch gesture {
            case .resize(let edges)?:
                _ = state.resizeTiledWindow(done.window, to: frame, edges: edges, from: done.tree)
            case .move?:
                if isOnMainDisplay(frame) {
                    _ = state.dropTiledWindow(done.window, at: ScreenSpace.toAX(NSEvent.mouseLocation))
                } else {
                    releaseWindow(done.window)
                }
            case nil:
                break
            }
        }
        for id in involved + [done.window] where state.windows[id] != nil { supervisor.invalidate(id) }
        commit(.init(layoutChanged: true))
    }

    func scheduleSettle(_ id: WindowID, after delay: TimeInterval) {
        guard tracker.element(for: id) != nil else { return }
        pendingFrames[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleFrame(of: id) }
        pendingFrames[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Looks at a window once it stopped moving. Native full screen takes it out of the layout;
    /// tiled and parked windows that moved on their own go back; free windows the user moved are
    /// fitted into the window area and pushed out of the strip. Windows that crossed to or from
    /// the main display are adopted or let go.
    func settleFrame(of id: WindowID) {
        pendingFrames[id] = nil
        guard let window = state.windows[id] else {
            adoptIfOnMainDisplay(id)
            return
        }
        guard !supervisor.isPlacing(id), let element = tracker.element(for: id) else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            // Never fight the pointer. A tiled window it holds is followed live.
            if isGrabbed(id, claim: false) {
                if state.isTiled(id), state.isVisible(id) {
                    beginInteraction(with: id)
                    return
                }
                userTouched.insert(id)
            }
            scheduleSettle(id, after: 0.08)
            return
        }
        guard let stateSnap = element.frameAndFullScreen() else { return }
        let fullscreen = stateSnap.isFullScreen
        if fullscreen != window.isFullscreen {
            supervisor.invalidate(id)
            state.setFullscreen(id, fullscreen)
            commit(.init(layoutChanged: true))
            return
        }
        guard !window.isSuspended, let frame = stateSnap.frame, let request = placementRequest(for: id) else { return }
        let byUser = userTouched.remove(id) != nil
        guard state.isVisible(id) else {
            // Parked, but macOS or the app brought it back.
            supervisor.windowMoved(request, to: frame)
            return
        }
        if state.isTiled(id) {
            settleTiled(id, frame: frame, byUser: byUser, request: request)
            return
        }
        guard case .shown(let placed) = request.target, !frame.isAlmostEqual(to: placed) else { return }

        guard isOnMainDisplay(frame) else {
            releaseWindow(id)
            return
        }
        if let corrected = state.updateFrame(id, to: frame) {
            if corrected.isAlmostEqual(to: placed) {
                // We already asked for this and the app refused (minimum size, character grid...).
                state.updateFrame(id, to: frame, constrain: false)
                supervisor.record(id, at: frame)
            } else {
                supervisor.apply([.init(id: id, pid: window.pid, element: element, target: .shown(corrected), followup: .report)],
                                 focus: nil)
            }
        } else {
            supervisor.record(id, at: frame)
        }
        refreshUI(animated: true)
        scheduleRecoverySave()
    }

    /// The user dropped the window somewhere (a swap, another display, or back) or dragged an edge
    /// without the pointer being noticed; anything else moved it on its own and it goes back.
    func settleTiled(_ id: WindowID, frame: CGRect, byUser: Bool, request: PlacementSupervisor.Request) {
        guard byUser, case .shown(let placed) = request.target else {
            supervisor.windowMoved(request, to: frame)
            return
        }
        guard isOnMainDisplay(frame) else {
            releaseWindow(id)
            return
        }
        if abs(frame.width - placed.width) > 1 || abs(frame.height - placed.height) > 1 {
            _ = state.resizeTiledWindow(id, to: frame)
        } else {
            _ = state.dropTiledWindow(id, at: ScreenSpace.toAX(NSEvent.mouseLocation))
        }
        // Wherever the window ended up, its (possibly new) cell is applied again.
        supervisor.invalidate(id)
        commit(.init(layoutChanged: true))
    }

    func trackerWindowMinimized(_ id: WindowID, minimized: Bool) {
        guard state.windows[id] != nil else {
            if !minimized { scheduleSettle(id, after: 0.06) }
            return
        }
        supervisor.invalidate(id)
        if minimized, observedFocus == id { observedFocus = nil }
        let transition = state.setMinimized(id, minimized, now: Date())
        commit(transition)
    }

    func trackerWindowTitleChanged(_ id: WindowID) {
        guard demo == nil, state.windows[id] != nil else { return }
        scheduleTitleRefresh(for: [id], force: true)
    }

    private func recordKnownTitle(_ title: String?, for id: WindowID) {
        guard let title else { return }
        titleGenerationCounter += 1
        titleGenerations[id] = titleGenerationCounter
        cardTitles[id] = title
    }

    // MARK: Displays

    func displaysChanged() {
        screens = Displays.current()
        state.updateDisplays(Self.managed(screens))
        dimmer.invalidate()
        cachedSplits = nil
        refreshNotices()
        // Parking spots depend on the display arrangement; re-park everything hidden.
        supervisor.invalidateParked()
        // Windows on a display that just became the main one; those macOS moves over from a
        // display that went away report their move and are adopted then.
        for id in tracker.windowIDs { _ = adopt(id) }
        commit(.init(layoutChanged: true))
    }

    /// Only the main display is managed.
    static func managed(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        displays.filter(\.isMain)
    }

    var screenFrames: [CGRect] { screens.map(\.frame) }

    /// Whether most of the frame is on the main display, the only one managed.
    func isOnMainDisplay(_ frame: CGRect) -> Bool {
        guard let main = state.mainDisplay else { return false }
        return DisplayInfo.display(containing: frame, in: screens) == main
    }

    // MARK: UI

    func scheduleUIRefresh() {
        focusRefreshScheduled = false
        guard !uiRefreshScheduled else { return }
        uiRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.uiRefreshScheduled = false
            self.refreshUI(animated: true)
        }
    }

    func scheduleFocusRefresh() {
        guard !uiRefreshScheduled, !focusRefreshScheduled else { return }
        focusRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusRefreshScheduled else { return }
            self.focusRefreshScheduled = false
            self.refreshFocusOnly()
        }
    }

    func refreshUI(animated: Bool) {
        refreshStage(animated: animated)
        updateDimming(animated: animated)
        onChange?()
    }

    /// The managed visible window whose app should remain undimmed right now, or `nil` when
    /// focus is outside Better Stage's managed windows (Desktop, Spotlight, secondary display, etc.).
    func dimReferenceWindow() -> WindowID? {
        if let focus = observedFocus {
            return focus
        }
        if let pid = observedDialogPID {
            if let last = state.focusedWindow, state.windows[last]?.pid == pid, state.isVisible(last) {
                return last
            }
            if let main = state.mainDisplay, let active = state.activeWorkspace[main],
               let ws = state.workspace(active),
               let fallback = ws.windowOrder.first(where: { state.windows[$0]?.pid == pid && state.isVisible($0) }) {
                return fallback
            }
            return nil
        }
        if stage.settings.isVisible && NSApp.isActive,
           let last = state.focusedWindow, state.isVisible(last) {
            return last
        }
        return nil
    }

    /// Overlays follow live WindowServer bounds of the windows to dim.
    func updateDimming(animated: Bool = true) {
        guard demo == nil else { return }
        dimmer.amount = config.dim.amount
        guard config.dim.enabled, !stage.overview.isOpen, !stage.fan.isOpen else {
            dimmer.update([:], focus: nil, animated: animated)
            return
        }
        let focus = dimReferenceWindow()
        let candidates = state.windowsToDim(focusedWindow: focus).filter { !supervisor.isPlacing($0) }
        guard !candidates.isEmpty else {
            dimmer.update([:], focus: focus, animated: animated)
            return
        }
        let liveFrames = resolveDimFrames(Array(candidates))
        var targets: [WindowID: CGRect] = [:]
        targets.reserveCapacity(liveFrames.count)
        for id in candidates {
            guard let frame = liveFrames[id],
                  !ParkingGeometry.looksParked(frame, displays: screenFrames) else { continue }
            targets[id] = frame
        }
        // Re-ordering overlays is a window server round trip per overlay: only on focus or target changes.
        dimmer.update(targets, focus: focus, animated: animated)
    }

    func appName(for pid: pid_t) -> String {
        if let cached = appNameCache[pid] { return cached }
        let resolved = demo?.appName(for: pid) ?? tracker.application(for: pid)?.localizedName
            ?? NSRunningApplication(processIdentifier: pid)?.localizedName
        if let resolved {
            appNameCache[pid] = resolved
            return resolved
        }
        return tr("Window", "窗口")
    }

    func title(of id: WindowID) -> String? {
        demo?.title(for: id) ?? cardTitles[id]
    }

    func prepareTitlesForDisplay(_ ids: [WindowID]) {
        guard demo == nil else { return }
        let now = ContinuousClock.now
        let stale = ids.filter { id in
            guard state.windows[id] != nil else { return false }
            if cardTitles[id] == nil || !tracker.observesTitleNotifications(for: id) {
                return true
            }
            return lastTitleRefresh[id].map { $0.duration(to: now) >= .seconds(5) } ?? true
        }
        scheduleTitleRefresh(for: stale, force: false, minInterval: .seconds(2), delay: 0)
    }

    func scheduleTitleRefresh(for ids: [WindowID], force: Bool = false, minInterval: Duration = .seconds(2),
                              delay: TimeInterval? = nil) {
        guard demo == nil else { return }
        let now = ContinuousClock.now
        let eligible = ids.filter { id in
            guard state.windows[id] != nil, tracker.element(for: id) != nil else { return false }
            guard !force, let last = lastTitleRefresh[id] else { return true }
            return last.duration(to: now) >= minInterval
        }
        guard !eligible.isEmpty else { return }
        pendingTitleRefreshes.formUnion(eligible)
        let wait = max(0, delay ?? titleRefreshCoalesceInterval)
        if wait == 0 {
            titleRefreshWork?.cancel()
            titleRefreshWork = nil
            flushPendingTitleRefreshes()
            return
        }
        guard titleRefreshWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.titleRefreshWork = nil
                self.flushPendingTitleRefreshes()
            }
        }
        titleRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func flushPendingTitleRefreshes() {
        guard !pendingTitleRefreshes.isEmpty else { return }
        let batch = Array(pendingTitleRefreshes)
        pendingTitleRefreshes.removeAll()
        refreshTitlesAsync(for: batch)
    }

    func refreshTitlesAsync(for ids: [WindowID]) {
        guard demo == nil else { return }
        let now = ContinuousClock.now
        var seen: Set<WindowID> = []
        var items: [(id: WindowID, pid: pid_t, element: AXUIElement)] = []
        var expectedGenerations: [WindowID: UInt64] = [:]
        for id in ids where seen.insert(id).inserted {
            guard let pid = state.windows[id]?.pid, let element = tracker.element(for: id) else { continue }
            titleGenerationCounter += 1
            let gen = titleGenerationCounter
            titleGenerations[id] = gen
            expectedGenerations[id] = gen
            lastTitleRefresh[id] = now
            items.append((id, pid, element))
        }
        guard !items.isEmpty else { return }
        supervisor.readTitles(items) { [weak self] fetched in
            guard let self else { return }
            var changedIDs: Set<WindowID> = []
            for (id, freshTitle) in fetched {
                guard self.state.windows[id] != nil,
                      self.titleGenerations[id] == expectedGenerations[id],
                      self.cardTitles[id] != freshTitle else { continue }
                self.cardTitles[id] = freshTitle
                changedIDs.insert(id)
            }
            guard !changedIDs.isEmpty else { return }
            if self.stage.fan.isOpen {
                for idx in self.stage.fan.fan.cards.indices {
                    let cardID = self.stage.fan.fan.cards[idx].id
                    if changedIDs.contains(cardID), let fresh = self.cardTitles[cardID] {
                        self.stage.fan.fan.cards[idx].title = fresh
                    }
                }
            }
            self.stage.workspaceSurface.refreshOpenMenuTitles()
            if let main = self.state.mainDisplay, let active = self.state.activeWorkspace[main],
               self.state.deck(of: active).contains(where: { changedIDs.contains($0) }) {
                self.scheduleUIRefresh()
            }
        }
    }


    /// Reflows every window of a workspace live, while a split line is dragged.
    func reflowWorkspace(_ id: WorkspaceID) {
        guard !reflowInFlight, let order = state.workspace(id)?.windowOrder else { return }
        let frames = state.placedFrames(in: id)
        var requests: [PlacementSupervisor.Request] = []
        for window in order {
            guard let managed = state.windows[window], !managed.isSuspended, state.isVisible(window),
                  let frame = frames[window], supervisor.target(of: window) != .shown(frame),
                  let element = tracker.element(for: window) else { continue }
            requests.append(.init(id: window, pid: managed.pid, element: element, target: .shown(frame), followup: .none))
        }
        guard !requests.isEmpty else { return }
        reflowInFlight = true
        supervisor.apply(requests, focus: nil) { [weak self] in
            self?.reflowInFlight = false
            self?.updateDimming()
        }
    }

    func icon(for pid: pid_t) -> CGImage? {
        if let cached = iconCache[pid] { return cached }
        let image = demo?.icon(for: pid) ?? NSRunningApplication(processIdentifier: pid)?.icon
        // Rendered once at the largest size a workspace card shows (96 pt at 2x),
        // instead of keeping the full multi-resolution icon and converting it on every use.
        let small = image.flatMap { Self.render($0, pixels: 192) }
        iconCache[pid] = small
        return small
    }

    static func render(_ image: NSImage, pixels: Int) -> CGImage? {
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

    func scheduleRecoverySave() {
        guard demo == nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            self.recovery.saveLater(self.state)
        }
    }
}
