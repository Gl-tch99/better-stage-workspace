import AppKit
import WorkspaceCore

@MainActor
final class Coordinator: WindowTrackerDelegate {
    var state: WorkspaceState, screens: [DisplayInfo]
    private(set) var config: ResolvedConfig
    var warnings: [String] = []
    let demo: DemoContent?
    let tracker = WindowTracker(), supervisor: PlacementSupervisor, hotkeys = HotkeyCenter(), dimmer = Dimmer(), recovery: RecoveryStore
    private let workspacePresetStore = WorkspacePresetStore()
    lazy var stage = StageSurfaces()

    var cardTitles: [WindowID: String] = [:], titleGenerations: [WindowID: UInt64] = [:], titleGenerationCounter: UInt64 = 0
    var pendingTitleRefreshes: Set<WindowID> = [], titleRefreshWork: DispatchWorkItem?, titleRefreshCoalesceInterval: TimeInterval = 0.04
    var lastTitleRefresh: [WindowID: ContinuousClock.Instant] = [:], pendingFrames: [WindowID: DispatchWorkItem] = [:], userTouched: Set<WindowID> = []
    struct Press { let point: CGPoint, candidates: [WindowID: CGRect]; var window: WindowID? = nil }
    var press: Press?, mouseMonitor: Any?

    struct Interaction {
        let window: WindowID, start: CGRect, grab: CGPoint, tree: BSPTree?
        var lastFrame: CGRect, gesture: DragGesture? = nil
        mutating func follow(_ frame: CGRect) -> DragGesture? {
            lastFrame = frame
            let seen = DragGesture.classify(start: start, grab: grab, current: frame)
            switch (gesture, seen) {
            case (nil, _): gesture = seen
            case (.resize(let e)?, .resize(let more)?): gesture = .resize(e.union(more))
            default: break
            }
            return gesture
        }
    }
    var interaction: Interaction?, splitBaseline: BSPTree?, interactionTimer: Timer?
    var reflowInFlight = false, reflowPending = false, recoverySnapshot = RecoveryStore.Snapshot()
    var shortcutsPaused = false, saveScheduled = false, observedFocus: WindowID?, observedDialogPID: pid_t?
    var resolveDimFrames: ([WindowID]) -> [WindowID: CGRect] = ScreenWindows.onscreenFrames(for:)
    var uiRefreshScheduled = false, focusRefreshScheduled = false, trackingStarted = false, permissionTimer: Timer?
    var iconCache: [pid_t: CGImage] = [:], appNameCache: [pid_t: String] = [:], cachedHotkeys: [WorkspaceID: String] = [:], cachedZoomHotkey: String?
    var cachedNotices: [PanelState.Notice] = [], cachedSplits: (workspace: WorkspaceID, splits: [BSPSplit])?, onChange: (() -> Void)?
    var stageHiddenPIDs: Set<pid_t> = []
    var stageHideDeferredPIDs: Set<pid_t> = []
    var menuBarUnhideHoldPIDs: Set<pid_t> = []
    var parkFailedWindowIDs: Set<WindowID> = []
    // A hidden app can retain its zoomed frame until a normal placement succeeds.
    private(set) var zoomedSizedWindowIDs: Set<WindowID> = []
    var parkFailedPIDs: Set<pid_t> { Set(parkFailedWindowIDs.compactMap { state.windows[$0]?.pid }) }
    private var pendingParkedFocusRelinquishPID: pid_t?
    var stageHideTime: [pid_t: ContinuousClock.Instant] = [:]
    var stageUnhideTime: [pid_t: ContinuousClock.Instant] = [:]
    var stageHideBlockedUntil: [pid_t: ContinuousClock.Instant] = [:]
    var deferredUnhideChecks: [pid_t: DispatchWorkItem] = [:]
    var menuBarUnhideHoldChecks: [pid_t: DispatchWorkItem] = [:]
    private var menuBarUnhideHoldPoint: [pid_t: CGPoint?] = [:]
    var stageHideVerifyChecks: [pid_t: DispatchWorkItem] = [:]
    var pendingStageFocus: (window: WindowID, pid: pid_t, since: ContinuousClock.Instant)?
    var pendingStageFocusWork: DispatchWorkItem?
    private var defaultObservers: [NSObjectProtocol] = [], workspaceObservers: [NSObjectProtocol] = [], cycleTimer: Timer?
    var lastMenuBarClickTime: ContinuousClock.Instant?
    var lastMenuBarClickPoint: CGPoint?
    var preClickMenuBarPopupIDs: Set<CGWindowID> = []
    var menuBarClickGeneration: UInt64 = 0
    var resolvedNonMenuBarExtraClickID: UInt64?
    var menuBarClickWindow: Duration = .milliseconds(600)
    struct DeferredFocus {
        let window: WindowID
        let source: WindowFocusSource
        let at: Date
        let generation: UInt64
    }
    struct PendingDockClick {
        let token: UInt64
        let downPoint: CGPoint
        let downTime: ContinuousClock.Instant
        let frontmostAtDown: pid_t?
        var target: SystemClickTarget? = nil
        var resolved = false
        var ended = false
        var upPoint: CGPoint? = nil
        var upTime: ContinuousClock.Instant? = nil
        var deferredFocus: DeferredFocus? = nil
    }
    struct ExplicitActivation {
        enum Source { case dock, menuBar }
        let pid: pid_t
        let window: WindowID?
        let source: Source
        let at: ContinuousClock.Instant
    }
    struct PendingDockMinimizedClick {
        let title: String?
        let frontmostAtDown: pid_t?
        let downTime: ContinuousClock.Instant
        let clickedAt: ContinuousClock.Instant
        var confirmedFocus: DeferredFocus? = nil
        var expired: Bool { clickedAt.duration(to: .now) >= .seconds(1.5) }
    }
    struct RecentDeminiaturization {
        let id: WindowID
        let pid: pid_t
        let title: String?
        let alreadyActivated: Bool
        let at: ContinuousClock.Instant
    }
    struct MenuBarExtraClick {
        let clickID: UInt64
        let rawPID: pid_t
        let managedPID: pid_t
        let hadPreClickPopup: Bool
        let hadActivatingPreClickPopup: Bool
        let clickPoint: CGPoint
        let at: ContinuousClock.Instant
    }
    var dockClickToken: UInt64 = 0
    var systemClickGeneration: UInt64 = 0
    var focusEventGeneration: UInt64 = 0
    var pendingDockClick: PendingDockClick?
    var recentExplicitActivation: ExplicitActivation?
    var pendingDockMinimizedClick: PendingDockMinimizedClick?
    var recentDeminiaturizations: [RecentDeminiaturization] = []
    var lastMenuBarExtraClick: MenuBarExtraClick?
    var pendingMenuBarExtraWork: DispatchWorkItem?
    var dockClickMaxDuration: Duration = .milliseconds(500)
    var dockClickMaxDragDistance: CGFloat = 40
    var dockClickResolveTimeout: Duration = .milliseconds(500)
    var explicitActivationWindow: Duration = .milliseconds(800)
    var menuBarExtraActivationDelay: TimeInterval = 0.25
    var resolveSystemClick: (CGPoint, SystemClickResolver.Kind, @escaping @Sendable @MainActor (SystemClickTarget?) -> Void) -> Void = { point, kind, completion in
        SystemClickResolver.resolve(at: point, kind: kind, completion: completion)
    }
    lazy var hasAnyMenuBarPopup: (Set<pid_t>, CGPoint?) -> Bool = { [weak self] pids, point in
        guard let self else { return false }
        return ScreenWindows.hasAnyMenuBarPopup(for: pids, near: point, displays: self.screens)
    }
    lazy var capturePreClickMenuBarPopupCheck: (CGPoint) -> (Set<pid_t>) -> Bool = { [weak self] point in
        guard let self else { return { _ in false } }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let displays = self.screens
        return { pids in
            ScreenWindows.hasAnyMenuBarPopup(for: pids, near: point, windows: info, displays: displays)
        }
    }
    lazy var deminiaturizeWindow: (WindowID) -> Bool = { [weak self] id in
        self?.tracker.element(for: id)?.setBool(kAXMinimizedAttribute, false) == true
    }
    lazy var focusedManagedWindowForPID: (pid_t) -> WindowID? = { [weak self] pid in
        self?.tracker.focusedManagedWindow(for: pid)
    }
    var reconcileGeneration: UInt64 = 0
    private var reconciling = false
    private var pendingStageHidePIDs: Set<pid_t> = []
    var isShutDown = false
    var unhideGraceDelay: TimeInterval = 0.2
    var menuBarUnhideHoldRecheckInterval: TimeInterval = 0.5
    var stageHideVerifyDelay: TimeInterval = 0.25
    var stageFocusRetryDelay: TimeInterval = 0.12
    var probeMenuBarExtra: (pid_t, @escaping @Sendable @MainActor (Bool) -> Void) -> Void = SystemClickResolver.probeExtrasMenuBarItem(for:completion:)
    private var menuBarExtraCache: [pid_t: (hasExtra: Bool, checkedAt: ContinuousClock.Instant)] = [:]
    private var menuBarExtraProbeGen: [pid_t: UInt64] = [:]
    private var menuBarExtraProbeInFlight: Set<pid_t> = []
    private var menuBarSizeRefreshInFlight: Set<pid_t> = []
    private var menuBarExtraProbeSeq: UInt64 = 0
    var onScreenWindowsByPID: () -> [pid_t: [(id: WindowID, frame: CGRect)]] = ScreenWindows.onScreenWindowsByPID
    var onScreenWindows: () -> [ScreenWindow] = { ScreenWindows.onScreen() }
    var currentMousePoint: () -> CGPoint = { ScreenSpace.toAX(NSEvent.mouseLocation) }
    var isPrimaryMouseDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    var readWindowFrame: (WindowID, AXUIElement) -> CGRect? = { _, el in el.frame }
    var hideApp: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.hide() ?? false }
    var unhideApp: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.unhide() ?? false }
    var activateApp: (pid_t) -> Void = { _ = NSRunningApplication(processIdentifier: $0)?.activate() }
    var relinquishFocusFromParkedApp: (pid_t) -> Void = { _ in
        if !NSRunningApplication.current.activate() {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            DispatchQueue.global(qos: .userInteractive).async {
                let ownApp = AXUIElementCreateApplication(ownPID)
                AXUIElementSetMessagingTimeout(ownApp, 0.25)
                _ = ownApp.setBool(kAXFrontmostAttribute, true)
            }
        }
    }
    var isAppHidden: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.isHidden ?? false }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var isAccessoryApp: (pid_t) -> Bool = { pid in
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.activationPolicy != .regular
    }

    init(demo: Bool, recovery: RecoveryStore = .standard, placer: WindowPlacer = WindowPlacer()) {
        self.recovery = recovery; self.supervisor = PlacementSupervisor(placer: placer)
        if demo { SettingsStore.demo = DemoContent.settings() }
        let loaded = SettingsStore.load()
        config = loaded.config; warnings = loaded.warnings; L10n.language = loaded.config.language
        screens = Displays.current(); state = WorkspaceState(config: loaded.config, displays: Self.managed(screens))
        if demo { let c = DemoContent(); self.demo = c; c.populate(&state); self.probeMenuBarExtra = { _, done in done(false) } } else { self.demo = nil }
        tracker.allowsMainWindowFallback = { [weak self] pid, window in
            self?.allowsMainWindowFallback(for: pid, window: window) ?? true
        }
        supervisor.onParkGiveUp = { [weak self] id, pid in
            self?.windowFailedToPark(id, pid: pid)
        }
        supervisor.onShownAnswered = { [weak self] id, frame in
            guard let self, !self.isShutDown, self.zoomedSizedWindowIDs.contains(id),
                  let ws = self.state.windows[id]?.workspace,
                  self.state.zoomedWindow(in: ws) != id,
                  self.state.isVisible(id),
                  let expected = self.state.placedFrame(of: id),
                  frame.isAlmostEqual(to: expected) else { return }
            self.zoomedSizedWindowIDs.remove(id)
        }
    }

    // MARK: Lifecycle

    func start() {
        setUpStage(); stage.appearance.startObserving(); applyTheme(); rebuildHotkeyCache(); refreshNotices(); registerHotkeys()
        supervisor.displays = { [weak self] in self?.screenFrames ?? [] }
        supervisor.onRefusal = { [weak self] id, size in self?.windowRefusedCell(id, size: size) }
        supervisor.onPlaced = { [weak self] ids in ids.forEach { self?.scheduleSettle($0, after: 0.12) } }
        supervisor.onSettled = { [weak self] in self?.updateDimming(); self?.updateTileFocusHighlight(animated: false) }
        defaultObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        })
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dimmer.invalidate(); self?.refreshNotices(); self?.refreshUI(animated: false) }
        })
        if demo != nil { startDemoCLI() } else { startLiveMode() }
        refreshUI(animated: false)
    }

    private func startDemoCLI() {
        let args = CommandLine.arguments
        if args.contains("--cycle") { cycleTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.perform(.switchNext) } } }
        if let i = args.firstIndex(of: "--open"), args.indices.contains(i + 1) { let what = args[i + 1]; after(1) { [weak self] in self?.openDemoSurface(what) } }
        if args.contains("--tour") { after(1.2) { [weak self] in self?.runTour() } }
    }

    private func startLiveMode() {
        recoverySnapshot = recovery.load()
        NSLog("BetterStage: Accessibility trusted = %@", Permissions.hasAccessibility ? "YES" : "NO")

        if Permissions.hasAccessibility {
            NSLog("BetterStage: Starting tracking immediately")
            startTracking()
        } else {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard Permissions.hasAccessibility else { return }
                    NSLog("BetterStage: Accessibility granted, starting tracking")
                    self.permissionTimer?.invalidate()
                    self.refreshNotices()
                    self.startTracking()
                }
            }
        }

        if stage.onboarding.isNeeded { stage.onboarding.show() }

        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.monitoredMouseEvent(event) }
        }
    }

    func monitoredMouseEvent(_ event: NSEvent) {
        mouseButton(down: event.type == .leftMouseDown, modifiers: event.modifierFlags)
    }

    private func after(_ s: TimeInterval, _ body: @escaping @MainActor @Sendable () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: body) }

    private func openDemoSurface(_ what: String) {
        switch what {
        case "panel": stage.menuBar.showPanel()
        case "settings": openSettings()
        case "overview": openOverview()
        case "shelf": stage.shelf.show(.browse)
        case "toast":
            if let main = state.mainDisplay, let f = state.display(main)?.visibleFrame {
                stage.toast.show(tr("Switched to Code", "已切换到 Code"), symbol: "square.grid.2x2", centeredOn: f.midX, bottom: state.shelfFrame(for: main)?.maxY ?? (f.minY + 116), duration: 60)
            }
        case "deck", "fan":
            if let deck = state.workspaces.first(where: { $0.layout == .stack }) { select(deck.id) }
            if what == "fan" { after(1) { self.openFan() } }
        default: break
        }
    }

    func isRecentMenuBarClick() -> Bool {
        guard let clickedAt = lastMenuBarClickTime else { return false }
        guard resolvedNonMenuBarExtraClickID != menuBarClickGeneration else { return false }
        return clickedAt.duration(to: .now) < menuBarClickWindow
    }

    func startTracking() {
        guard !trackingStarted else { return }; trackingStarted = true
        let isRecentClick: @MainActor () -> Bool = { [weak self] in
            self?.isRecentMenuBarClick() ?? false
        }
        tracker.onScreenMenuBarPopups = { [weak self] pid in
            guard let self else { return [] }
            let pids = self.menuBarOwnerPIDs(for: pid)
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return pids.flatMap { ScreenWindows.onScreenMenuBarPopups(for: $0, windows: info, displays: self.screens) }
        }
        tracker.isRecentMenuBarClick = isRecentClick
        tracker.menuBarClickID = { [weak self] in
            guard let self, isRecentClick() else { return nil }
            return self.menuBarClickGeneration
        }
        tracker.recentMenuBarClickPoint = { [weak self] in
            guard let self, isRecentClick() else { return nil }
            return self.lastMenuBarClickPoint
        }
        tracker.preClickMenuBarPopupIDs = { [weak self] in
            guard let self, isRecentClick() else { return [] }
            return self.preClickMenuBarPopupIDs
        }
        tracker.isMenuBarPopupFrame = { [weak self] frame in
            guard let self else { return false }
            return ScreenWindows.isMenuBarPopupFrame(frame, displays: self.screens)
        }
        tracker.delegate = self; tracker.start(); refreshUI(animated: false)
    }

    private func clearStageChecks(for pid: pid_t) {
        deferredUnhideChecks.removeValue(forKey: pid)?.cancel()
        menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
        menuBarUnhideHoldPoint[pid] = nil
        stageHideVerifyChecks.removeValue(forKey: pid)?.cancel()
    }

    private func resetStageHiding(for pid: pid_t, unhideAt: ContinuousClock.Instant? = nil) {
        stageHiddenPIDs.remove(pid); stageHideDeferredPIDs.remove(pid); menuBarUnhideHoldPIDs.remove(pid); stageHideTime[pid] = nil
        stageUnhideTime[pid] = unhideAt; stageHideBlockedUntil[pid] = nil; clearStageChecks(for: pid)
    }

    private func invalidateMenuBarExtraProbe(for pid: pid_t) {
        menuBarExtraProbeSeq &+= 1
        menuBarExtraCache[pid] = nil
        menuBarExtraProbeGen[pid] = nil
        menuBarExtraProbeInFlight.remove(pid)
        menuBarSizeRefreshInFlight.remove(pid)
    }

    private func scheduleMenuBarExtraProbe(for pid: pid_t, now: ContinuousClock.Instant = .now) {
        guard !isShutDown else { return }
        if let cached = menuBarExtraCache[pid] {
            let ttl: Duration = cached.hasExtra ? .seconds(30) : .seconds(5)
            if cached.checkedAt.duration(to: now) < ttl { return }
        }
        guard !menuBarExtraProbeInFlight.contains(pid) else { return }
        menuBarExtraProbeSeq &+= 1
        let gen = menuBarExtraProbeSeq
        menuBarExtraProbeGen[pid] = gen
        menuBarExtraProbeInFlight.insert(pid)
        probeMenuBarExtra(pid) { [weak self] hasExtra in
            guard let self, !self.isShutDown, self.menuBarExtraProbeGen[pid] == gen else { return }
            self.menuBarExtraProbeInFlight.remove(pid)
            guard self.state.windows.values.contains(where: { $0.pid == pid }) else { return }
            let previous = self.menuBarExtraCache[pid]?.hasExtra
            self.menuBarExtraCache[pid] = (hasExtra, .now)
            if !self.reconciling {
                self.reconcileIfMenuBarExtraPolicyChanged(for: pid, hasExtra: hasExtra, previousHasExtra: previous, probeGen: gen)
            }
        }
    }

    private func knownHasMenuBarExtra(for pid: pid_t, now: ContinuousClock.Instant) -> Bool {
        if let cached = menuBarExtraCache[pid] {
            let ttl: Duration = cached.hasExtra ? .seconds(30) : .seconds(5)
            if cached.checkedAt.duration(to: now) < ttl { return cached.hasExtra }
        }
        scheduleMenuBarExtraProbe(for: pid, now: now)
        return menuBarExtraCache[pid]?.hasExtra ?? false
    }

    private func hasParkFailedOffStageWindow(for pid: pid_t, in trackedPlan: [WorkspaceState.PlacementEntry]) -> Bool {
        trackedPlan.contains { $0.pid == pid && !$0.isVisible && parkFailedWindowIDs.contains($0.id) }
    }

    private func parkingSize(for entry: WorkspaceState.PlacementEntry, cache: inout [WindowID: CGSize]) -> CGSize {
        if let cached = cache[entry.id] { return cached }
        let size: CGSize
        if let known = supervisor.knownSize(of: entry.id), known.width > 0, known.height > 0 {
            size = known
        } else if let stored = state.windows[entry.id]?.frame.size, stored.width > 0, stored.height > 0 {
            size = stored
        } else {
            size = entry.frame.size
        }
        cache[entry.id] = size
        return size
    }

    private func canSafelyPark(
        pid: pid_t,
        in trackedPlan: [WorkspaceState.PlacementEntry],
        displays: [CGRect],
        sizeCache: inout [WindowID: CGSize]
    ) -> Bool {
        for e in trackedPlan where e.pid == pid && !e.isVisible {
            let d = e.display.flatMap { state.display($0)?.frame } ?? displays.first ?? .zero
            let parkSize = parkingSize(for: e, cache: &sizeCache)
            if ParkingGeometry.safeParkedOrigin(windowSize: parkSize, display: d, allDisplays: displays) == nil {
                return false
            }
        }
        return true
    }

    private func currentUnmanagedOnScreenPIDs(for trackedPlan: [WorkspaceState.PlacementEntry]) -> Set<Int32> {
        guard screens.count > 1,
              !ParkingGeometry.stageHideablePIDs(plan: trackedPlan, windows: state.windows, excluding: interaction?.window).isEmpty else {
            return []
        }
        var unmanaged: Set<Int32> = []
        for (pid, wins) in onScreenWindowsByPID() {
            if wins.contains(where: { state.windows[$0.id] == nil && !isOnMainDisplay($0.frame) }) {
                unmanaged.insert(pid)
            }
        }
        return unmanaged
    }

    private func isMenuBarUnhideHoldActive(for pid: pid_t) -> Bool {
        frontmostPID() == pid
            || observedDialogPID == pid
            || tracker.activeMenuBarPopupPID() == pid
            || hasAnyMenuBarPopup(menuBarOwnerPIDs(for: pid), menuBarUnhideHoldPoint[pid] ?? lastMenuBarClickPoint)
    }

    private func scheduleMenuBarUnhideHoldRecheck(for pid: pid_t) {
        menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.menuBarUnhideHoldChecks[pid] = nil
                guard !self.isShutDown, self.menuBarUnhideHoldPIDs.contains(pid) else { return }
                if self.state.windows.values.contains(where: { $0.pid == pid && self.state.isVisible($0.id) }) {
                    self.menuBarUnhideHoldPIDs.remove(pid)
                    self.menuBarUnhideHoldPoint[pid] = nil
                    return
                }
                if self.isMenuBarUnhideHoldActive(for: pid) {
                    self.scheduleMenuBarUnhideHoldRecheck(for: pid)
                    return
                }
                self.menuBarUnhideHoldPIDs.remove(pid)
                self.menuBarUnhideHoldPoint[pid] = nil
                self.stageHideDeferredPIDs.remove(pid)
                self.reconcileWindows(focus: nil)
            }
        }
        menuBarUnhideHoldChecks[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + menuBarUnhideHoldRecheckInterval, execute: work)
    }

    private func reconcileIfMenuBarExtraPolicyChanged(for pid: pid_t, hasExtra: Bool, previousHasExtra: Bool?, probeGen: UInt64) {
        guard !isShutDown, !reconciling else { return }
        let now = ContinuousClock.now
        let trackedPlan = state.placementPlan(excluding: interaction?.window).filter { tracker.element(for: $0.id) != nil }
        guard !trackedPlan.contains(where: { $0.pid == pid && $0.isVisible }),
              trackedPlan.contains(where: { $0.pid == pid && !$0.isVisible }) else { return }
        if hasExtra {
            guard stageHiddenPIDs.contains(pid) || pendingStageHidePIDs.contains(pid),
                  !hasParkFailedOffStageWindow(for: pid, in: trackedPlan) else { return }
            let unmeasured: [(id: WindowID, pid: pid_t, element: AXUIElement)] = trackedPlan.compactMap { e in
                guard e.pid == pid, !e.isVisible, !supervisor.hasMeasuredSize(of: e.id),
                      let el = tracker.element(for: e.id) else { return nil }
                return (e.id, e.pid, el)
            }
            if !unmeasured.isEmpty, !menuBarSizeRefreshInFlight.contains(pid) {
                menuBarSizeRefreshInFlight.insert(pid)
                let beforeSizes = trackedPlan.filter { $0.pid == pid && !$0.isVisible }.reduce(into: [WindowID: CGSize]()) { dict, e in
                    var cache: [WindowID: CGSize] = [:]
                    dict[e.id] = parkingSize(for: e, cache: &cache)
                }
                supervisor.readFrames(unmeasured) { [weak self] frames in
                    guard let self, !self.isShutDown, self.menuBarExtraProbeGen[pid] == probeGen else { return }
                    self.menuBarSizeRefreshInFlight.remove(pid)
                    var changed = false
                    for (id, frame) in frames where frame.width > 0 && frame.height > 0 {
                        // A newer layout or measurement can supersede this queued AX read.
                        guard self.state.windows[id]?.pid == pid, !self.state.isVisible(id),
                              !self.supervisor.hasMeasuredSize(of: id), let prev = beforeSizes[id],
                              (self.supervisor.knownSize(of: id) ?? prev) == prev else { continue }
                        self.supervisor.noteMeasuredSize(id, size: frame.size)
                        if abs(prev.width - frame.width) > 1 || abs(prev.height - frame.height) > 1 {
                            changed = true
                        }
                    }
                    guard changed, !self.reconciling else { return }
                    let currentPlan = self.state.placementPlan(excluding: self.interaction?.window).filter { self.tracker.element(for: $0.id) != nil }
                    guard !currentPlan.contains(where: { $0.pid == pid && $0.isVisible }),
                          currentPlan.contains(where: { $0.pid == pid && !$0.isVisible }) else { return }
                    self.reconcileWindows(focus: nil)
                }
            }
            var parkSizes: [WindowID: CGSize] = [:]
            guard canSafelyPark(pid: pid, in: trackedPlan, displays: screenFrames, sizeCache: &parkSizes) else { return }
            reconcileWindows(focus: nil)
        } else {
            guard !stageHiddenPIDs.contains(pid), !pendingStageHidePIDs.contains(pid) else { return }
            let wasParked = trackedPlan.contains {
                guard $0.pid == pid else { return false }
                if case .parked = supervisor.target(of: $0.id) { return true }
                return false
            }
            guard previousHasExtra == true || wasParked else { return }
            let unmanaged = currentUnmanagedOnScreenPIDs(for: trackedPlan)
            var blocked = menuBarUnhideHoldPIDs.union(stageHideDeferredPIDs)
            for (bpid, until) in stageHideBlockedUntil where now < until { blocked.insert(bpid) }
            if let dialogPID = observedDialogPID { blocked.insert(dialogPID) }
            if let popupPID = tracker.activeMenuBarPopupPID() { blocked.insert(popupPID) }
            let hideable = ParkingGeometry.stageHideablePIDs(
                plan: trackedPlan, windows: state.windows, excluding: interaction?.window,
                unmanagedOnScreenPIDs: unmanaged, blockedPIDs: blocked
            )
            guard hideable.contains(pid) else { return }
            reconcileWindows(focus: nil)
        }
    }

    func windowFailedToPark(_ id: WindowID, pid: pid_t) {
        guard !isShutDown, let w = state.windows[id], w.pid == pid, !state.isVisible(id), !w.isSuspended else { return }
        parkFailedWindowIDs.insert(id)
        guard !stageHiddenPIDs.contains(pid) else { return }
        let now = ContinuousClock.now
        let trackedPlan = state.placementPlan(excluding: interaction?.window).filter { tracker.element(for: $0.id) != nil }
        guard !trackedPlan.contains(where: { $0.pid == pid && $0.isVisible }) else { return }
        let unmanaged = currentUnmanagedOnScreenPIDs(for: trackedPlan)
        var blocked = menuBarUnhideHoldPIDs.union(stageHideDeferredPIDs)
        for (bpid, until) in stageHideBlockedUntil where now < until { blocked.insert(bpid) }
        if let dialogPID = observedDialogPID { blocked.insert(dialogPID) }
        if let popupPID = tracker.activeMenuBarPopupPID() { blocked.insert(popupPID) }
        let hideable = ParkingGeometry.stageHideablePIDs(
            plan: trackedPlan, windows: state.windows, excluding: interaction?.window,
            unmanagedOnScreenPIDs: unmanaged, blockedPIDs: blocked
        )
        guard hideable.contains(pid) else { return }
        reconcileWindows(focus: nil)
    }

    func restoreAllWindows() {
        reconcileGeneration &+= 1
        pendingParkedFocusRelinquishPID = nil
        clearPendingStageFocus()
        deferredUnhideChecks.values.forEach { $0.cancel() }; deferredUnhideChecks.removeAll()
        menuBarUnhideHoldChecks.values.forEach { $0.cancel() }; menuBarUnhideHoldChecks.removeAll()
        menuBarUnhideHoldPoint.removeAll()
        stageHideVerifyChecks.values.forEach { $0.cancel() }; stageHideVerifyChecks.removeAll()
        let zoomedToRestore = zoomedSizedWindowIDs.union(state.workspaces.compactMap(\.zoomedWindow))
        zoomedSizedWindowIDs.removeAll()
        state.clearAllZooms()
        let maybeParked = supervisor.possiblyParked
        supervisor.drain()
        let hidden = stageHiddenPIDs
        pendingStageHidePIDs.removeAll()
        stageHiddenPIDs.removeAll(); stageHideDeferredPIDs.removeAll(); menuBarUnhideHoldPIDs.removeAll(); parkFailedWindowIDs.removeAll(); stageHideTime.removeAll(); stageUnhideTime.removeAll(); stageHideBlockedUntil.removeAll()
        menuBarExtraProbeSeq &+= 1
        menuBarExtraCache.removeAll(); menuBarExtraProbeGen.removeAll(); menuBarExtraProbeInFlight.removeAll(); menuBarSizeRefreshInFlight.removeAll()
        for pid in hidden { _ = unhideApp(pid) }
        let dfs = screenFrames
        let requests: [PlacementSupervisor.Request] = state.windows.compactMap { id, w in
            guard !w.isMinimized, !w.isFullscreen, let el = tracker.element(for: id) else { return nil }
            let targetFrame = state.placedFrame(of: id) ?? w.frame
            let needsRestore: Bool
            if let f = readWindowFrame(id, el) {
                needsRestore = ParkingGeometry.looksParked(f, displays: dfs)
                    || (maybeParked.contains(id) && !f.isAlmostEqual(to: targetFrame))
                    || (zoomedToRestore.contains(id) && !f.isAlmostEqual(to: targetFrame))
            } else {
                needsRestore = maybeParked.contains(id) || zoomedToRestore.contains(id)
            }
            guard needsRestore else { return nil }
            return .init(id: id, pid: w.pid, element: el, target: .shown(targetFrame), followup: .none)
        }
        if !requests.isEmpty { supervisor.applyNow(requests) }
        if demo == nil { recovery.save(state) }
    }

    func shutdown() {
        isShutDown = true
        defaultObservers.forEach(NotificationCenter.default.removeObserver); defaultObservers.removeAll()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver); workspaceObservers.removeAll()
        permissionTimer?.invalidate(); permissionTimer = nil
        interactionTimer?.invalidate(); interactionTimer = nil
        cycleTimer?.invalidate(); cycleTimer = nil
        pendingFrames.values.forEach { $0.cancel() }; pendingFrames.removeAll()
        invalidatePendingSystemClicks()
        titleRefreshWork?.cancel(); titleRefreshWork = nil; pendingTitleRefreshes.removeAll()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }; mouseMonitor = nil
        dimmer.removeAll(); tearDownStage(); restoreAllWindows(); demo?.stop(); tracker.stop(); hotkeys.unregisterAll()
    }

    func applySettings() {
        invalidatePendingSystemClicks()
        let loaded = SettingsStore.load(); warnings = loaded.warnings; let langChanged = config.language != loaded.config.language
        config = loaded.config; L10n.language = config.language
        let old = state; var fresh = WorkspaceState(config: loaded.config, displays: Self.managed(screens))
        for ws in old.workspaces {
            let hint = fresh.workspaces.first { $0.index == ws.index }?.id
            for id in ws.windowOrder {
                guard let w = old.windows[id] else { continue }
                fresh.adoptExistingWindow(WindowDescriptor(id: id, pid: w.pid, bundleID: w.bundleID, frame: w.frame), workspaceHint: hint, floating: w.isFloating, hasFloatFrame: hint != nil ? w.hasFloatFrame : nil)
                fresh.setMinimized(id, w.isMinimized); fresh.setFullscreen(id, w.isFullscreen)
                if w.isAppHidden { fresh.setAppHidden(pid: w.pid, true) }
            }
            if let hint { fresh.restoreLayout(of: hint, mode: ws.layout, tree: ws.tree, stack: ws.stack, zoomedWindow: ws.zoomedWindow) }
        }
        for (d, active) in old.activeWorkspace {
            if let idx = old.workspace(active)?.index, let id = fresh.workspaces.first(where: { $0.index == idx && $0.display == d })?.id { _ = fresh.switchTo(id, now: .distantPast) }
        }
        fresh.restoreFocusHistory(from: old)
        fresh.restoreFocus(window: old.focusedWindow, display: old.focusedDisplay)
        state = fresh
        zoomedSizedWindowIDs = zoomedSizedWindowIDs.filter { state.windows[$0] != nil }
        applyTheme(); rebuildHotkeyCache(); registerHotkeys(); refreshSettings()
        if langChanged { stage.settings.rebuild() }; commit(.init(layoutChanged: true))
    }

    func applyTheme() { stage.appearance.apply(theme: config.theme, container: config.container) }
    func setContainerConfig(_ container: ContainerSettings) { config.container = container }

    func toggleLaunchAtLogin() {
        guard LoginItem.isAvailable else { return }
        do {
            if LoginItem.isEnabled || LoginItem.needsApproval { try LoginItem.disable() } else { try LoginItem.enable(); if LoginItem.needsApproval { LoginItem.openSettings() } }
        } catch { warnings.append(tr("Failed to update launch at login: \(error.localizedDescription)", "无法设置登录时启动：\(error.localizedDescription)")) }
        onChange?()
    }

    func registerHotkeys() {
        guard !shortcutsPaused else { return }
        var bindings: [KeyCombo: () -> Void] = [:]
        for b in config.hotkeys { bindings[b.combo] = { [weak self] in self?.perform(b.command, shortcut: b.combo) } }
        if stage.fan.isOpen {
            let mods: Set<KeyModifier> = stage.fanHeldByKeys ? [.control, .option] : []
            for (k, step) in [("up", -1), ("down", 1), ("left", -1), ("right", 1)] { bindings[KeyCombo(key: k, modifiers: mods)] = { [weak self] in self?.stage.fan.step(step) } }
            bindings[KeyCombo(key: "escape", modifiers: mods)] = { [weak self] in self?.cancelFan() }
            if !stage.fanHeldByKeys { bindings[KeyCombo(key: "return", modifiers: [])] = { [weak self] in self?.commitFan() } }
        }
        warnings += hotkeys.register(bindings).filter { !warnings.contains($0) }
    }

    func pauseShortcuts(_ paused: Bool) {
        guard paused != shortcutsPaused else { return }; shortcutsPaused = paused; stage.overviewTimer?.cancel(); stage.fanTimer?.cancel()
        if paused { hotkeys.unregisterAll() } else { registerHotkeys() }
    }

    // MARK: Commands & Placement

    func perform(_ command: Command, shortcut: KeyCombo? = nil) {
        invalidatePendingSystemClicks()
        if !routeToOpenSurface(command, shortcut: shortcut) { commit(state.perform(command, now: Date())) }
    }
    func toggleZoom(target: WindowID? = nil, allowFallback: Bool = false) {
        invalidatePendingSystemClicks()
        commit(state.toggleZoom(target: target, allowFallback: allowFallback, now: Date()))
    }
    func select(_ workspace: WorkspaceID) {
        invalidatePendingSystemClicks()
        commit(state.switchTo(workspace, now: Date()))
    }

    func commit(_ transition: Transition, forceActivate: Bool = false, completion: (() -> Void)? = nil) {
        cachedSplits = nil
        if state.operationDisplay.flatMap({ state.activeWorkspace[$0] }).map({ state.isZoomed($0) }) == true {
            splitBaseline = nil
            stage.splitHandle.cancelAndHide()
        }
        reconcileWindows(focus: transition.focusWindow, forceActivate: forceActivate) { [weak self] in
            if let self, !self.isShutDown { self.updateDimming(); self.updateTileFocusHighlight(animated: false) }
            completion?()
        }
        refreshStage(animated: true); onChange?(); scheduleRecoverySave()
    }

    private func parkRequest(for entry: WorkspaceState.PlacementEntry, element: AXUIElement, displays: [CGRect], parkSize: CGSize) -> PlacementSupervisor.Request {
        let d = entry.display.flatMap { state.display($0)?.frame } ?? displays.first ?? .zero
        return .init(id: entry.id, pid: entry.pid, element: element,
                     target: .parked(ParkingGeometry.parkedOrigin(windowSize: parkSize, display: d, allDisplays: displays)),
                     followup: .check)
    }

    func reconcileWindows(focus: WindowID?, forceActivate: Bool = false, completion: (() -> Void)? = nil) {
        guard !isShutDown else { completion?(); return }
        reconciling = true
        defer { reconciling = false }
        reconcileGeneration &+= 1
        let gen = reconcileGeneration, now = ContinuousClock.now
        let previousObservedFocus = observedFocus
        if let obs = observedFocus, state.windows[obs]?.isFullscreen != true, !state.isVisible(obs) { observedFocus = nil }
        let plan = state.placementPlan(excluding: interaction?.window)
        let trackedPlan = plan.filter { tracker.element(for: $0.id) != nil }

        var visiblePIDs: Set<pid_t> = []
        for e in trackedPlan where e.isVisible {
            visiblePIDs.insert(e.pid); stageHideDeferredPIDs.remove(e.pid); menuBarUnhideHoldPIDs.remove(e.pid); stageHideBlockedUntil[e.pid] = nil; clearStageChecks(for: e.pid)
        }
        if let excluded = interaction?.window, let pid = state.windows[excluded]?.pid {
            visiblePIDs.insert(pid); stageHideDeferredPIDs.remove(pid); menuBarUnhideHoldPIDs.remove(pid); stageHideBlockedUntil[pid] = nil; clearStageChecks(for: pid)
        }
        if focus != nil {
            pendingParkedFocusRelinquishPID = nil
        } else if let pending = pendingParkedFocusRelinquishPID,
                  visiblePIDs.contains(pending)
                    || frontmostPID() != pending
                    || observedDialogPID == pending
                    || tracker.activeMenuBarPopupPID() == pending
                    || !trackedPlan.contains(where: { $0.pid == pending && !$0.isVisible }) {
            pendingParkedFocusRelinquishPID = nil
        }

        let unmanagedOnScreenPIDs = currentUnmanagedOnScreenPIDs(for: trackedPlan)

        let dfs = screenFrames
        var parkSizes: [WindowID: CGSize] = [:]
        var blockedPIDs: Set<Int32> = []
        for (pid, until) in stageHideBlockedUntil {
            if now < until { blockedPIDs.insert(pid) } else { stageHideBlockedUntil[pid] = nil }
        }
        for pid in Array(menuBarUnhideHoldPIDs) where deferredUnhideChecks[pid] == nil && !isMenuBarUnhideHoldActive(for: pid) {
            menuBarUnhideHoldPIDs.remove(pid)
            menuBarUnhideHoldPoint[pid] = nil
            menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
            stageHideDeferredPIDs.remove(pid)
        }
        blockedPIDs.formUnion(menuBarUnhideHoldPIDs)
        for pid in Set(trackedPlan.filter { !$0.isVisible }.map(\.pid))
            where !visiblePIDs.contains(pid) && !blockedPIDs.contains(pid)
                && !hasParkFailedOffStageWindow(for: pid, in: trackedPlan)
                && knownHasMenuBarExtra(for: pid, now: now)
                && canSafelyPark(pid: pid, in: trackedPlan, displays: dfs, sizeCache: &parkSizes) {
            blockedPIDs.insert(pid)
        }
        if focus == nil && observedFocus == nil {
            for pid in [frontmostPID(), observedDialogPID].compactMap({ $0 }) {
                guard pid != pendingParkedFocusRelinquishPID,
                      !visiblePIDs.contains(pid), !stageHiddenPIDs.contains(pid),
                      trackedPlan.contains(where: { $0.pid == pid && !$0.isVisible }),
                      !trackedPlan.contains(where: {
                          guard $0.pid == pid else { return false }
                          if case .shown = supervisor.target(of: $0.id) { return true }
                          return false
                      }) else { continue }
                blockedPIDs.insert(pid)
                stageHideDeferredPIDs.insert(pid)
            }
        }

        let targetHiddenPIDs = ParkingGeometry.stageHideablePIDs(
            plan: trackedPlan, windows: state.windows, excluding: interaction?.window,
            unmanagedOnScreenPIDs: unmanagedOnScreenPIDs, blockedPIDs: blockedPIDs
        )
        for pid in targetHiddenPIDs { stageHideDeferredPIDs.remove(pid) }

        var unhidPIDs: Set<pid_t> = []
        for pid in stageHiddenPIDs.subtracting(targetHiddenPIDs) {
            resetStageHiding(for: pid, unhideAt: now)
            unhidPIDs.insert(pid); _ = unhideApp(pid)
        }
        for pid in visiblePIDs where !unhidPIDs.contains(pid) && isAppHidden(pid) {
            stageUnhideTime[pid] = now
            unhidPIDs.insert(pid)
            _ = unhideApp(pid)
        }

        var unparkRequests: [PlacementSupervisor.Request] = []
        var otherRequests: [PlacementSupervisor.Request] = []; otherRequests.reserveCapacity(trackedPlan.count)
        var seenHidePIDs: Set<pid_t> = [], pidsToHide: [pid_t] = []
        for e in trackedPlan {
            guard let el = tracker.element(for: e.id) else { continue }
            if e.isVisible {
                if state.zoomedWindow(in: e.workspace) == e.id {
                    zoomedSizedWindowIDs.insert(e.id)
                }
                let req = PlacementSupervisor.Request(id: e.id, pid: e.pid, element: el, target: .shown(e.frame), followup: e.isTiled ? .check : .report)
                let wasParked: Bool = supervisor.possiblyParked.contains(e.id) || {
                    if case .parked = supervisor.target(of: e.id) { return true }
                    return false
                }()
                if wasParked { unparkRequests.append(req) } else { otherRequests.append(req) }
            } else if targetHiddenPIDs.contains(e.pid) {
                supervisor.invalidate(e.id)
                if !stageHiddenPIDs.contains(e.pid), seenHidePIDs.insert(e.pid).inserted {
                    pidsToHide.append(e.pid)
                }
            } else {
                let parkSize = parkingSize(for: e, cache: &parkSizes)
                otherRequests.append(parkRequest(for: e, element: el, displays: dfs, parkSize: parkSize))
            }
        }
        let requests = unparkRequests + otherRequests
        pendingStageHidePIDs = Set(pidsToHide)
        let relinquishPID: pid_t? = {
            guard focus == nil,
                  let front = frontmostPID(),
                  front != ProcessInfo.processInfo.processIdentifier,
                  !visiblePIDs.contains(front),
                  !targetHiddenPIDs.contains(front),
                  front != observedDialogPID,
                  front != tracker.activeMenuBarPopupPID(),
                  !stageHideDeferredPIDs.contains(front),
                  !menuBarUnhideHoldPIDs.contains(front),
                  !awaitingDockRestoreFocus(for: front) else { return nil }
            let parkedIDs = Set(trackedPlan.filter { $0.pid == front && !$0.isVisible }.map(\.id))
            guard !parkedIDs.isEmpty else { return nil }
            let liveFocused = focusedManagedWindowForPID(front)
            if let liveFocused, !parkedIDs.contains(liveFocused) { return nil }
            if let prev = previousObservedFocus,
               state.windows[prev]?.pid == front,
               !parkedIDs.contains(prev) { return nil }
            let hasFullscreen = state.windows.values.contains { $0.pid == front && $0.isFullscreen }
            if hasFullscreen || unmanagedOnScreenPIDs.contains(front) {
                let confirmedParked = (liveFocused.map { parkedIDs.contains($0) } ?? false)
                    || (liveFocused == nil && previousObservedFocus.map { parkedIDs.contains($0) } ?? false)
                guard confirmedParked else { return nil }
            }
            return front
        }()
        pendingParkedFocusRelinquishPID = relinquishPID
        let keepExistingPending = focus == nil && pendingStageFocus.map {
            $0.since.duration(to: now) < .seconds(1.5) && state.focusedWindow == $0.window && state.isVisible($0.window)
        } == true
        if !keepExistingPending { clearPendingStageFocus() }
        let focusPID = focus.flatMap { state.windows[$0]?.pid }
        if let focus, let focusPID, unhidPIDs.contains(focusPID) || !pidsToHide.isEmpty || forceActivate {
            pendingStageFocus = (window: focus, pid: focusPID, since: now)
            if unhidPIDs.contains(focusPID) || forceActivate { activateApp(focusPID) }
        }
        let target = focus.flatMap(focusTarget(for:))
        supervisor.apply(requests, focus: target) { [weak self] in
            guard let self else { completion?(); return }
            if !self.isShutDown && self.reconcileGeneration == gen {
                self.pendingStageHidePIDs.removeAll()
                if !pidsToHide.isEmpty { self.applyStageHides(pidsToHide) }
                if let relinquishPID, self.pendingParkedFocusRelinquishPID == relinquishPID {
                    self.pendingParkedFocusRelinquishPID = nil
                    let liveFocused = self.focusedManagedWindowForPID(relinquishPID)
                    let liveFocusedStillNonParked = liveFocused.map { id in
                        guard let w = self.state.windows[id] else { return true }
                        return w.pid != relinquishPID || w.isSuspended || self.state.isVisible(id)
                    } ?? false
                    if self.frontmostPID() == relinquishPID,
                       !liveFocusedStillNonParked,
                       !self.stageHiddenPIDs.contains(relinquishPID),
                       !self.state.windows.values.contains(where: { $0.pid == relinquishPID && self.state.isVisible($0.id) }),
                       self.observedDialogPID != relinquishPID,
                       self.tracker.activeMenuBarPopupPID() != relinquishPID {
                        self.relinquishFocusFromParkedApp(relinquishPID)
                    }
                }
                if self.pendingStageFocus != nil { self.schedulePendingStageFocusRetry() }
            }
            completion?()
        }
    }

    private func focusTarget(for id: WindowID) -> WindowPlacer.Focus? {
        guard let w = state.windows[id], let el = tracker.element(for: id), let app = tracker.appElement(for: w.pid) else { return nil }
        return .init(app: app, window: el)
    }

    private func clearPendingStageFocus() {
        pendingStageFocus = nil
        pendingStageFocusWork?.cancel()
        pendingStageFocusWork = nil
    }

    private func schedulePendingStageFocusRetry() {
        pendingStageFocusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingStageFocusWork = nil
            self.refocusPendingStageTarget(force: false)
            self.pendingStageFocus = nil
        }
        pendingStageFocusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + stageFocusRetryDelay, execute: work)
    }

    private func refocusPendingStageTarget(force: Bool) {
        guard let pending = pendingStageFocus else { return }
        guard pending.since.duration(to: .now) < .seconds(1.5),
              state.focusedWindow == pending.window,
              state.isVisible(pending.window) else {
            clearPendingStageFocus()
            return
        }
        let front = frontmostPID()
        if let front, front != pending.pid, isAccessoryApp(front) {
            clearPendingStageFocus()
            return
        }
        guard force || front != pending.pid else {
            clearPendingStageFocus()
            return
        }
        _ = unhideApp(pending.pid)
        activateApp(pending.pid)
        if let target = focusTarget(for: pending.window) {
            supervisor.apply([], focus: target)
        }
    }

    private func reconcileDeferredStageHides(activePID: pid_t?) {
        let front = frontmostPID()
        let ready = stageHideDeferredPIDs.filter { pid in
            guard pid != activePID, pid != front, pid != observedDialogPID else { return false }
            if menuBarUnhideHoldPIDs.contains(pid),
               deferredUnhideChecks[pid] != nil || isMenuBarUnhideHoldActive(for: pid) {
                return false
            }
            return true
        }
        guard !ready.isEmpty else { return }
        stageHideDeferredPIDs.subtract(ready)
        menuBarUnhideHoldPIDs.subtract(ready)
        for pid in ready {
            menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
            menuBarUnhideHoldPoint[pid] = nil
        }
        reconcileWindows(focus: nil)
    }

    private func applyStageHides(_ pids: [pid_t]) {
        guard !isShutDown else { return }
        let now = ContinuousClock.now
        var hidAny = false
        for pid in pids {
            guard !state.windows.values.contains(where: { $0.pid == pid && state.isVisible($0.id) }) else { continue }
            // On macOS 26+, NSRunningApplication.hide() may return false even when the hide succeeds
            // and fires didHideApplicationNotification. Keep pid in stageHiddenPIDs and verify
            // asynchronously instead of dropping it synchronously on a false return value.
            stageHiddenPIDs.insert(pid)
            stageHideTime[pid] = now
            stageUnhideTime[pid] = nil
            hidAny = true
            _ = hideApp(pid)
            stageHideVerifyChecks.removeValue(forKey: pid)?.cancel()
            let verify = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.stageHideVerifyChecks[pid] = nil
                guard self.stageHiddenPIDs.contains(pid), !self.isAppHidden(pid) else { return }
                self.stageHiddenPIDs.remove(pid)
                self.stageHideTime[pid] = nil
                self.stageHideBlockedUntil[pid] = .now + .seconds(5)
                self.reconcileWindows(focus: nil)
            }
            stageHideVerifyChecks[pid] = verify
            DispatchQueue.main.asyncAfter(deadline: .now() + stageHideVerifyDelay, execute: verify)
        }
        if hidAny { scheduleRecoverySave() }
    }

    func placementRequest(for id: WindowID) -> PlacementSupervisor.Request? {
        guard let w = state.windows[id], let el = tracker.element(for: id), let t = supervisor.target(of: id) else { return nil }
        return .init(id: id, pid: w.pid, element: el, target: t, followup: state.isTiled(id) || !state.isVisible(id) ? .check : .report)
    }

    func windowRefusedCell(_ id: WindowID, size: CGSize) {
        guard state.isTiled(id) else { return }
        if tracker.element(for: id)?.isFullScreen == true { state.setFullscreen(id, true); supervisor.invalidate(id) } else if !state.windowRefusedCell(id, actualSize: size) { return }
        commit(.init(layoutChanged: true))
    }

    // MARK: WindowTrackerDelegate

    func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool) {
        guard atLaunch else { windows.forEach(trackerWindowCreated); return }
        let dfs = screenFrames
        for w in windows {
            recordKnownTitle(w.title, for: w.id)
            let parked = ParkingGeometry.looksParked(w.frame, displays: dfs); guard parked || isOnMainDisplay(w.frame) else { continue }
            let saved = recoverySnapshot.entry(for: w.id).flatMap { $0.pid == w.pid ? $0 : nil }
            var logical = saved?.frame ?? w.frame
            if saved == nil, parked, let main = state.mainDisplay, let a = state.availableFrame(for: main) {
                logical = CGRect(x: a.midX - w.frame.width / 2, y: a.midY - w.frame.height / 2, width: w.frame.width, height: w.frame.height)
            }
            let hint = saved.flatMap { e in state.workspaces.first { $0.index == e.workspaceIndex }?.id }
            var desc = w.descriptor; desc.frame = logical
            state.adoptExistingWindow(desc, workspaceHint: hint, floating: saved?.floating); state.setMinimized(w.id, w.isMinimized)
            supervisor.noteMeasuredSize(w.id, size: w.frame.size)
            if w.isAppHidden {
                if recoverySnapshot.stageHiddenPIDs?.contains(w.pid) == true { stageHiddenPIDs.insert(w.pid) }
                else { state.setAppHidden(pid: w.pid, true) }
            }
        }
        for s in recoverySnapshot.layouts {
            if let ws = state.workspaces.first(where: { $0.index == s.workspaceIndex }) { state.restoreLayout(of: ws.id, mode: s.layout, tree: s.tree, stack: s.stack ?? WindowStack()) }
        }
        recoverySnapshot = RecoveryStore.Snapshot()
        for pid in Set(state.windows.values.map(\.pid)) { scheduleMenuBarExtraProbe(for: pid) }
        commit(.none)
    }

    func trackerWindowCreated(_ window: TrackedWindow) {
        guard state.windows[window.id] == nil, isOnMainDisplay(window.frame) else { return }
        recordKnownTitle(window.title, for: window.id); let t = state.assignNewWindow(window.descriptor, now: Date())
        supervisor.noteMeasuredSize(window.id, size: window.frame.size)
        if window.isAppHidden, !stageHiddenPIDs.contains(window.pid) { state.setAppHidden(pid: window.pid, true) }
        scheduleMenuBarExtraProbe(for: window.pid)
        commit(t)
    }

    func trackerWindowDestroyed(_ id: WindowID) {
        let focusOutsideManaged = observedFocus == nil
        removeAndDrop(id) {
            var t = state.removeWindow(id, now: Date())
            if focusOutsideManaged { t.focusWindow = nil }
            return t
        }
    }
    func releaseWindow(_ id: WindowID) { removeAndDrop(id) { state.releaseWindow(id); return .none } }
    private func removeAndDrop(_ id: WindowID, _ body: () -> Transition) {
        let pid = state.windows[id]?.pid; forget(id); commit(body()); dropIcon(ifUnusedBy: pid)
    }

    func forget(_ id: WindowID) {
        parkFailedWindowIDs.remove(id); zoomedSizedWindowIDs.remove(id)
        supervisor.forget(id); if observedFocus == id { observedFocus = nil }; userTouched.remove(id)
        if interaction?.window == id { interactionTimer?.invalidate(); interactionTimer = nil; interaction = nil }
        pendingFrames.removeValue(forKey: id)?.cancel(); pendingTitleRefreshes.remove(id)
        lastTitleRefresh[id] = nil; titleGenerations[id] = nil; cardTitles[id] = nil
    }

    func dropIcon(ifUnusedBy pid: pid_t?) {
        if let pid, !state.windows.values.contains(where: { $0.pid == pid }) {
            if pendingParkedFocusRelinquishPID == pid { pendingParkedFocusRelinquishPID = nil }
            iconCache[pid] = nil; appNameCache[pid] = nil; invalidateMenuBarExtraProbe(for: pid); supervisor.forget(pid: pid); resetStageHiding(for: pid)
        }
    }

    func adoptIfOnMainDisplay(_ id: WindowID) {
        if isPrimaryMouseDown() { scheduleSettle(id, after: 0.08); return }
        if adopt(id) { commit(.none); tracker.reportFrontmostFocus() }
    }

    func adopt(_ id: WindowID) -> Bool {
        guard state.windows[id] == nil, let f = tracker.element(for: id)?.frame, isOnMainDisplay(f),
              !ParkingGeometry.looksParked(f, displays: screenFrames), let w = tracker.describe(id), !w.isMinimized else { return false }
        recordKnownTitle(w.title, for: id); state.adoptExistingWindow(w.descriptor, workspaceHint: nil)
        supervisor.noteMeasuredSize(id, size: w.frame.size)
        if w.isAppHidden, !stageHiddenPIDs.contains(w.pid) { state.setAppHidden(pid: w.pid, true) }
        scheduleMenuBarExtraProbe(for: w.pid)
        return true
    }

    // A Dock restore can trigger layout before AX reports the focused window.
    // Starting a handoff here would classify that notification as a parking echo.
    private func awaitingDockRestoreFocus(for pid: pid_t) -> Bool {
        guard !recentDeminiaturizations.isEmpty else { return false }
        let downTime: ContinuousClock.Instant
        if let click = pendingDockClick, isValidDockClick(click),
           dockAppPID(for: click).map({ $0 == pid }) ?? true {
            downTime = click.downTime
        } else if let click = pendingDockMinimizedClick, !click.expired {
            downTime = click.downTime
        } else {
            return false
        }
        return recentDeminiaturizations.contains { $0.pid == pid && !$0.alreadyActivated && $0.at >= downTime }
    }

    private func dockAppPID(for click: PendingDockClick) -> pid_t? {
        guard case .dockApp(let rawPID, let bundleID) = click.target else { return nil }
        return resolveManagedPID(rawPID: rawPID, bundleID: bundleID) ?? rawPID
    }

    private func allowsMainWindowFallback(for pid: pid_t, window: WindowID?) -> Bool {
        if recentExplicitActivation?.source == .dock, isRecentExplicitActivation(for: pid) { return false }

        let downTime: ContinuousClock.Instant
        let focus: DeferredFocus?
        if let click = pendingDockClick,
           click.downTime.duration(to: .now) <= dockClickMaxDuration + dockClickResolveTimeout {
            if let target = dockAppPID(for: click) { return target != pid }
            downTime = click.downTime
            focus = click.deferredFocus
        } else if let click = pendingDockMinimizedClick, !click.expired {
            downTime = click.downTime
            focus = click.confirmedFocus
        } else {
            return true
        }

        if let focus, focus.source == .focusedWindow, focus.generation == focusEventGeneration,
           state.windows[focus.window]?.pid == pid {
            return false
        }
        // Before the Dock identifies an app, a main window cannot confirm a restore.
        // Keep ordinary main-window notifications flowing, even for apps with minimized siblings.
        guard let window else { return true }
        return state.windows[window]?.isMinimized != true && !recentDeminiaturizations.contains {
            $0.id == window && $0.at >= downTime
        }
    }

    func trackerWindowFocused(_ id: WindowID, source: WindowFocusSource = .focusedWindow) {
        handleWindowFocused(id, source: source, at: Date(), fromDeferredReplay: false)
    }

    private func handleWindowFocused(_ id: WindowID, source: WindowFocusSource, at now: Date, fromDeferredReplay: Bool) {
        let pid = state.windows[id]?.pid
        // AX may repeat the outgoing window's focus while its park is in flight.
        // Ignore the same echoes as the workspace model before cancelling the handoff.
        if let pending = pendingParkedFocusRelinquishPID, pid == pending,
           state.windows[id]?.isSuspended == false, case .parked = supervisor.target(of: id),
           state.isFocusEcho(id, now: now) { return }
        pendingParkedFocusRelinquishPID = nil
        if !fromDeferredReplay, var pending = pendingDockClick {
            if pending.downTime.duration(to: .now) > dockClickMaxDuration + dockClickResolveTimeout {
                pendingDockClick = nil
            } else if let w = state.windows[id], !state.isActive(w.workspace),
                      dockAppPID(for: pending).map({ $0 == w.pid }) ?? true {
                if source == .mainWindow, let previous = pending.deferredFocus,
                   previous.source == .focusedWindow, previous.generation == focusEventGeneration { return }
                pending.deferredFocus = DeferredFocus(window: id, source: source, at: now, generation: focusEventGeneration)
                pendingDockClick = pending
                return
            }
        }
        if let pid, let act = recentExplicitActivation, act.pid == pid,
           act.at.duration(to: .now) < explicitActivationWindow,
           let pinned = act.window, pinned != id,
           let w = state.windows[id], !state.isActive(w.workspace) {
            return
        }
        if fromDeferredReplay {
            let t = state.noteFocus(id, now: now)
            if !t.layoutChanged, state.windows[id].map({ !state.isActive($0.workspace) }) ?? true {
                return
            }
            focusEventGeneration &+= 1
            observedFocus = id; observedDialogPID = nil
            if pendingStageFocus?.window == id { clearPendingStageFocus() }
            if demo == nil, state.windows[id] != nil, !tracker.observesTitleNotifications(for: id) || cardTitles[id] == nil {
                scheduleTitleRefresh(for: [id], force: false, minInterval: .seconds(2))
            }
            if t.layoutChanged { commit(t) } else {
                reconcileDeferredStageHides(activePID: pid)
                scheduleFocusRefresh()
            }
            return
        }
        // Main-window updates can track another app without invalidating real Dock focus.
        if source == .focusedWindow || pendingDockClick?.deferredFocus?.source == .mainWindow {
            focusEventGeneration &+= 1
            pendingDockClick?.deferredFocus = nil
        }
        if source == .focusedWindow, var minClick = pendingDockMinimizedClick {
            if minClick.expired {
                pendingDockMinimizedClick = nil
            } else if let pid, state.windows[id]?.isMinimized == true {
                let front = frontmostPID()
                if matchesExpectedMinimizedTitle(minClick.title, windowID: id, recordedTitle: nil),
                   front == nil || front == pid || front == minClick.frontmostAtDown {
                    minClick.confirmedFocus = DeferredFocus(window: id, source: source, at: now, generation: focusEventGeneration)
                    pendingDockMinimizedClick = minClick
                } else {
                    pendingDockMinimizedClick?.confirmedFocus = nil
                }
            } else {
                pendingDockMinimizedClick?.confirmedFocus = nil
            }
        }
        if !fromDeferredReplay, let pid, let w = state.windows[id], !state.isActive(w.workspace),
           let click = lastMenuBarExtraClick, click.managedPID == pid,
           click.rawPID == pid,
           click.clickID == menuBarClickGeneration,
           click.hadActivatingPreClickPopup,
           click.at.duration(to: .now) < .milliseconds(900),
           !hasAnyMenuBarPopup(menuBarOwnerPIDs(for: pid), click.clickPoint),
           tracker.activeMenuBarPopupPID() != pid {
            lastMenuBarExtraClick = nil
            pendingMenuBarExtraWork?.cancel(); pendingMenuBarExtraWork = nil
            observedDialogPID = nil
            if let restore = state.focusedWindow, restore != id, state.isVisible(restore),
               let restorePID = state.windows[restore]?.pid {
                observedFocus = restore
                if restorePID != pid {
                    if frontmostPID() == pid {
                        activateApp(restorePID)
                        if let target = focusTarget(for: restore) {
                            supervisor.apply([], focus: target)
                        }
                    }
                } else if let target = focusTarget(for: restore) {
                    supervisor.apply([], focus: target)
                }
            }
            reconcileDeferredStageHides(activePID: nil)
            scheduleFocusRefresh()
            return
        }
        observedFocus = id; observedDialogPID = nil
        if pendingStageFocus?.window == id { clearPendingStageFocus() }
        if demo == nil, state.windows[id] != nil, !tracker.observesTitleNotifications(for: id) || cardTitles[id] == nil {
            scheduleTitleRefresh(for: [id], force: false, minInterval: .seconds(2))
        }
        if let pid, let click = lastMenuBarExtraClick, click.managedPID != pid {
            lastMenuBarExtraClick = nil
            pendingMenuBarExtraWork?.cancel(); pendingMenuBarExtraWork = nil
        }
        if let pid, let act = recentExplicitActivation, act.pid != pid {
            recentExplicitActivation = nil
        }
        let consumedMinimizedFocus = if source == .focusedWindow, let pid, state.windows[id]?.isSuspended == false {
            consumePendingDockMinimizedClickOnFocus(matching: id, pid: pid)
        } else {
            false
        }
        let explicit = pid.map {
            consumedMinimizedFocus || isRecentExplicitActivation(for: $0, window: id) || isRecentMenuBarActivationCandidate(for: $0)
        } ?? false
        let alreadyFocusedAndVisible = state.focusedWindow == id && state.isVisible(id) && (pid.map { !stageHiddenPIDs.contains($0) } ?? true)
        if explicit, let pid {
            if lastMenuBarExtraClick?.managedPID == pid {
                lastMenuBarExtraClick = nil
                pendingMenuBarExtraWork?.cancel(); pendingMenuBarExtraWork = nil
            }
            if alreadyFocusedAndVisible {
                if recentExplicitActivation?.pid == pid { recentExplicitActivation = nil }
                deferredUnhideChecks.removeValue(forKey: pid)?.cancel()
                menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
                menuBarUnhideHoldPoint[pid] = nil
                stageHideDeferredPIDs.remove(pid)
                menuBarUnhideHoldPIDs.remove(pid)
                stageHideBlockedUntil[pid] = nil
                reconcileDeferredStageHides(activePID: pid)
                scheduleFocusRefresh()
                return
            }
            deferredUnhideChecks.removeValue(forKey: pid)?.cancel()
            menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
            menuBarUnhideHoldPoint[pid] = nil
            stageHideDeferredPIDs.remove(pid)
            menuBarUnhideHoldPIDs.remove(pid)
            stageHideBlockedUntil[pid] = nil
            commit(state.switchToWindow(id, now: now), forceActivate: true)
            return
        }
        let t = state.noteFocus(id, now: now)
        if t.layoutChanged { commit(t) } else {
            reconcileDeferredStageHides(activePID: pid)
            scheduleFocusRefresh()
        }
    }

    private func replayDeferredFocus(_ deferred: DeferredFocus?) {
        guard let deferred,
              deferred.generation == focusEventGeneration,
              let w = state.windows[deferred.window],
              !w.isSuspended else { return }
        if let front = frontmostPID(), front != w.pid { return }
        handleWindowFocused(deferred.window, source: deferred.source, at: deferred.at, fromDeferredReplay: true)
    }

    func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?) {
        pendingParkedFocusRelinquishPID = nil
        focusEventGeneration &+= 1
        pendingDockClick?.deferredFocus = nil
        pendingDockMinimizedClick?.confirmedFocus = nil
        let changed = observedFocus != nil || observedDialogPID != dialogOwnerPID
        observedFocus = nil; observedDialogPID = dialogOwnerPID
        reconcileDeferredStageHides(activePID: dialogOwnerPID)
        if changed { scheduleFocusRefresh() }
    }

    func trackerWindowFrameChanged(_ id: WindowID) {
        guard !supervisor.isPlacing(id) else { return }
        if isGrabbed(id) {
            if state.isTiled(id), state.isVisible(id) { beginInteraction(with: id); return }
            userTouched.insert(id); beginFreeDrag(id)
        }
        if interaction?.window != id { scheduleSettle(id, after: 0.06) }
    }

    func trackerApplication(_ pid: pid_t, hidden: Bool) {
        if hidden {
            if stageHiddenPIDs.contains(pid) {
                stageHideVerifyChecks.removeValue(forKey: pid)?.cancel()
                if pendingStageFocus?.pid != pid { refocusPendingStageTarget(force: false) }
                return
            }
            if let unhidAt = stageUnhideTime[pid], unhidAt.duration(to: .now) < .seconds(1) {
                if state.windows.values.contains(where: { $0.pid == pid && state.isVisible($0.id) })
                    || (isAppHidden(pid) && !stageHiddenPIDs.contains(pid)) {
                    _ = unhideApp(pid)
                }
                return
            }
            if let app = tracker.application(for: pid), !app.isHidden { return }
        } else {
            if stageHiddenPIDs.contains(pid) {
                stageHiddenPIDs.remove(pid)
                stageHideVerifyChecks.removeValue(forKey: pid)?.cancel()
                if isRecentExplicitActivation(for: pid) {
                    let explicit = recentExplicitActivation?.window ?? liveActiveWorkspaceFocusedWindow(for: pid)
                    _ = activateAppInWorkspace(pid: pid, explicitWindow: explicit)
                    return
                }
                if frontmostPID() == pid {
                    if state.windows.values.contains(where: { $0.pid == pid && state.isActive($0.workspace) && !state.isVisible($0.id) }) {
                        state.clearFocusEcho(for: pid)
                    }
                    tracker.reportFrontmostFocus()
                }
                let isRecentMB = lastMenuBarClickTime.map { $0.duration(to: .now) < menuBarClickWindow } ?? false
                deferredUnhideChecks.removeValue(forKey: pid)?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.deferredUnhideChecks[pid] = nil
                    self.menuBarUnhideHoldPIDs.remove(pid)
                    guard !self.state.windows.values.contains(where: { $0.pid == pid && self.state.isVisible($0.id) }) else { return }
                    guard self.state.windows.values.contains(where: { $0.pid == pid && !$0.isSuspended }) else { return }
                    let front = self.frontmostPID()
                    if let hiddenAt = self.stageHideTime[pid], hiddenAt.duration(to: .now) < .seconds(1.5),
                       front != pid, self.observedDialogPID != pid {
                        self.stageHideBlockedUntil[pid] = .now + .seconds(10)
                        self.stageHideDeferredPIDs.remove(pid)
                    } else if front != pid && self.observedDialogPID != pid,
                              let clickedAt = self.lastMenuBarClickTime,
                              clickedAt.duration(to: .now) < .seconds(5),
                              self.hasAnyMenuBarPopup(self.menuBarOwnerPIDs(for: pid), self.lastMenuBarClickPoint) {
                        self.menuBarUnhideHoldPIDs.insert(pid)
                        self.menuBarUnhideHoldPoint[pid] = self.lastMenuBarClickPoint
                        self.stageHideDeferredPIDs.insert(pid)
                        self.scheduleMenuBarUnhideHoldRecheck(for: pid)
                    }
                    self.reconcileWindows(focus: nil)
                }
                deferredUnhideChecks[pid] = work
                if isRecentMB || observedDialogPID == pid {
                    menuBarUnhideHoldPIDs.insert(pid)
                    reconcileWindows(focus: nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + unhideGraceDelay, execute: work)
                return
            }
            stageUnhideTime[pid] = nil
            if pendingStageFocus?.pid == pid { refocusPendingStageTarget(force: true) }
            guard state.windows.values.contains(where: { $0.pid == pid && $0.isAppHidden }) else { return }
        }
        for (id, w) in state.windows where w.pid == pid { supervisor.invalidate(id) }
        state.setAppHidden(pid: pid, hidden)
        if !hidden,
           isRecentExplicitActivation(for: pid),
           let target = recentExplicitActivation?.window,
           let w = state.windows[target], w.pid == pid, !w.isSuspended {
            focusEventGeneration &+= 1
            let t = state.switchToWindow(target, now: Date())
            observedFocus = target
            observedDialogPID = nil
            commit(t, forceActivate: true)
            return
        }
        commit(.init(layoutChanged: true))
    }

    // MARK: Pointer & Dragging

    func mouseButton(down: Bool, modifiers: NSEvent.ModifierFlags = []) {
        // Leave Finder reveal, hiding and shortcut menus to the Dock.
        let nativeDockAction = !modifiers.intersection([.command, .option, .control]).isEmpty
        guard !down else {
            pendingParkedFocusRelinquishPID = nil
            let point = currentMousePoint()
            dockClickToken &+= 1
            pendingDockClick = nil
            pendingDockMinimizedClick = nil
            recentDeminiaturizations.removeAll()
            recentExplicitActivation = nil
            pendingMenuBarExtraWork?.cancel(); pendingMenuBarExtraWork = nil
            systemClickGeneration &+= 1
            if ScreenWindows.isPointInMenuBar(point, displays: screens) {
                lastMenuBarExtraClick = nil
                lastMenuBarClickTime = .now
                lastMenuBarClickPoint = point
                preClickMenuBarPopupIDs = ScreenWindows.onScreenMenuBarPopupIDs(displays: screens)
                menuBarClickGeneration &+= 1
                resolvedNonMenuBarExtraClickID = nil
                beginMenuBarExtraTracking(at: point, clickID: menuBarClickGeneration, systemClickID: systemClickGeneration)
            } else {
                if let prev = lastMenuBarExtraClick {
                    let owners = menuBarOwnerPIDs(for: prev.managedPID)
                    let popupOpen = hasAnyMenuBarPopup(owners, prev.clickPoint)
                        || tracker.activeMenuBarPopupPID() == prev.managedPID
                        || tracker.activeMenuBarPopupPID() == prev.rawPID
                    if !popupOpen { lastMenuBarExtraClick = nil }
                }
                if !nativeDockAction, ScreenWindows.isPointNearDock(point, displays: screens) {
                    beginDockClickTracking(at: point)
                }
            }
            clearPendingStageFocus()
            press = pressTarget(at: point); stage.overviewTimer?.cancel(); stage.fanTimer?.cancel(); return
        }
        if nativeDockAction {
            pendingDockClick = nil
        } else if var dock = pendingDockClick {
            dock.upPoint = currentMousePoint()
            dock.upTime = .now
            dock.ended = true
            pendingDockClick = dock
            if dock.resolved { finishPendingDockClick() }
        }
        press = nil; if interaction != nil { finishInteraction() }; if stage.freeDrag != nil { finishFreeDrag() }
        after(0.3) { [weak self] in guard let self, !self.isShutDown else { return }; self.tracker.collectClosedWindows() }
    }

    func invalidatePendingSystemClicks() {
        dockClickToken &+= 1
        systemClickGeneration &+= 1
        focusEventGeneration &+= 1
        pendingDockClick = nil
        pendingDockMinimizedClick = nil
        recentDeminiaturizations.removeAll()
        pendingMenuBarExtraWork?.cancel()
        pendingMenuBarExtraWork = nil
        lastMenuBarExtraClick = nil
        resolvedNonMenuBarExtraClickID = nil
        recentExplicitActivation = nil
    }

    private func beginDockClickTracking(at point: CGPoint) {
        dockClickToken &+= 1
        let token = dockClickToken
        pendingDockClick = PendingDockClick(token: token, downPoint: point, downTime: .now, frontmostAtDown: frontmostPID())
        resolveSystemClick(point, .dock) { [weak self] target in
            guard let self, !self.isShutDown, var pending = self.pendingDockClick, pending.token == token else { return }
            guard let target else {
                let deferred = pending.deferredFocus
                self.pendingDockClick = nil
                self.replayDeferredFocus(deferred)
                return
            }
            pending.target = target
            pending.resolved = true
            self.pendingDockClick = pending
            if pending.ended { self.finishPendingDockClick() }
        }
    }

    private func isValidDockClick(_ click: PendingDockClick) -> Bool {
        if !click.ended { return click.downTime.duration(to: .now) <= dockClickMaxDuration }
        guard let upPoint = click.upPoint, let upTime = click.upTime else { return false }
        return hypot(upPoint.x - click.downPoint.x, upPoint.y - click.downPoint.y) <= dockClickMaxDragDistance
            && click.downTime.duration(to: upTime) <= dockClickMaxDuration
            && upTime.duration(to: .now) <= dockClickResolveTimeout
    }

    private func finishPendingDockClick() {
        guard let click = pendingDockClick else { return }
        pendingDockClick = nil
        let deferredFocus = click.deferredFocus
        guard click.ended, isValidDockClick(click) else {
            replayDeferredFocus(deferredFocus)
            return
        }

        switch click.target {
        case .dockApp(let pid, let bundleID):
            guard let targetPID = resolveManagedPID(rawPID: pid, bundleID: bundleID) else {
                replayDeferredFocus(deferredFocus)
                return
            }
            let explicit = liveActiveWorkspaceFocusedWindow(for: targetPID)
            _ = activateAppInWorkspace(pid: targetPID, explicitWindow: explicit, source: .dock)
        case .dockMinimizedWindow(let expectedTitle):
            // Fallback is useful for replaying a missed Dock hit, but cannot confirm a thumbnail.
            let focused = deferredFocus?.source == .focusedWindow ? deferredFocus : nil
            pruneRecentDeminiaturizations()
            let candidates = recentDeminiaturizations.filter {
                $0.at >= click.downTime && state.windows[$0.id] != nil && state.windows[$0.id]?.isFullscreen == false
            }
            let front = frontmostPID()
            var liveAXByPID: [pid_t: WindowID?] = [:]
            let evaluated: [(entry: RecentDeminiaturization, evidence: DockMinimizedEvidence)] = candidates.compactMap { candidate in
                let liveAXFocused: WindowID?
                if let cached = liveAXByPID[candidate.pid] {
                    liveAXFocused = cached
                } else {
                    let queried = focusedManagedWindowForPID(candidate.pid)
                    liveAXByPID[candidate.pid] = queried
                    liveAXFocused = queried
                }
                let deferredMatch = focused?.window == candidate.id && focused?.generation == focusEventGeneration
                guard let evidence = evaluateDockMinimizedCandidate(
                    expectedTitle: expectedTitle,
                    frontmostAtDown: click.frontmostAtDown,
                    windowID: candidate.id,
                    pid: candidate.pid,
                    recordedTitle: candidate.title,
                    clickDownTime: click.downTime,
                    liveAXFocused: liveAXFocused,
                    frontmost: front,
                    alreadyActivated: candidate.alreadyActivated,
                    confirmedByFocus: deferredMatch
                ) else { return nil }
                return (candidate, evidence)
            }
            let winner: RecentDeminiaturization? = {
                guard let best = evaluated.map(\.evidence).max() else { return nil }
                let top = evaluated.filter { $0.evidence == best }
                switch best {
                case .alreadyActivated, .explicitFocus:
                    return top.last?.entry
                case .foregroundAX, .unambiguousRestore:
                    return top.count == 1 ? top[0].entry : nil
                }
            }()
            if let matched = winner {
                recentDeminiaturizations.removeAll()
                if matched.alreadyActivated || (state.focusedWindow == matched.id && state.isVisible(matched.id)) {
                    return
                }
                if state.windows[matched.id]?.isAppHidden == true {
                    recentExplicitActivation = ExplicitActivation(pid: matched.pid, window: matched.id, source: .dock, at: .now)
                } else if state.windows[matched.id]?.isSuspended == false {
                    _ = activateAppInWorkspace(pid: matched.pid, explicitWindow: matched.id, source: .dock)
                }
            } else {
                let carriedFocus = validatedCarriedMinimizedFocus(
                    focused,
                    expectedTitle: expectedTitle,
                    frontmostAtDown: click.frontmostAtDown,
                    downTime: click.downTime,
                    frontmost: front
                )
                pendingDockMinimizedClick = PendingDockMinimizedClick(
                    title: expectedTitle,
                    frontmostAtDown: click.frontmostAtDown,
                    downTime: click.downTime,
                    clickedAt: .now,
                    confirmedFocus: carriedFocus
                )
            }
        case .menuBarExtra, .standardMenuBarItem, nil:
            replayDeferredFocus(deferredFocus)
        }
    }

    private func beginMenuBarExtraTracking(at point: CGPoint, clickID: UInt64, systemClickID: UInt64) {
        let activePopupPID = tracker.activeMenuBarPopupPID()
        let frontmostAtDown = frontmostPID()
        let downTime = ContinuousClock.now
        let checkPreClickPopup = capturePreClickMenuBarPopupCheck(point)
        resolveSystemClick(point, .menuBar) { [weak self] target in
            guard let self, !self.isShutDown,
                  self.systemClickGeneration == systemClickID,
                  self.menuBarClickGeneration == clickID else { return }
            guard case .menuBarExtra(let rawPID, let bundleID)? = target,
                  let managedPID = self.resolveManagedPID(rawPID: rawPID, bundleID: bundleID) else {
                if case .standardMenuBarItem? = target {
                    self.resolvedNonMenuBarExtraClickID = clickID
                }
                return
            }
            if rawPID == managedPID {
                self.menuBarExtraProbeSeq &+= 1
                self.menuBarExtraProbeGen[managedPID] = self.menuBarExtraProbeSeq
                self.menuBarExtraProbeInFlight.remove(managedPID)
                self.menuBarExtraCache[managedPID] = (true, .now)
            }
            var owners: Set<pid_t> = [rawPID, managedPID]
            owners.formUnion(self.menuBarOwnerPIDs(for: managedPID))
            let hasTrackedPopup = activePopupPID == managedPID || activePopupPID == rawPID
            let hasOnScreenPopup = checkPreClickPopup(owners)
            let hadPreClickPopup = hasTrackedPopup || hasOnScreenPopup
            let hadActivatingPreClickPopup = hasTrackedPopup
                || (hasOnScreenPopup && (frontmostAtDown == managedPID || frontmostAtDown == rawPID))
            self.lastMenuBarExtraClick = MenuBarExtraClick(
                clickID: clickID, rawPID: rawPID, managedPID: managedPID,
                hadPreClickPopup: hadPreClickPopup,
                hadActivatingPreClickPopup: hadActivatingPreClickPopup,
                clickPoint: point, at: downTime
            )
            self.scheduleMenuBarExtraActivationCheck(clickID: clickID)
        }
    }

    private func scheduleMenuBarExtraActivationCheck(clickID: UInt64) {
        pendingMenuBarExtraWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingMenuBarExtraWork = nil
                self.evaluateMenuBarExtraActivation(clickID: clickID)
            }
        }
        pendingMenuBarExtraWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + menuBarExtraActivationDelay, execute: work)
    }

    func evaluateMenuBarExtraActivation(clickID: UInt64) {
        guard !isShutDown, let click = lastMenuBarExtraClick, click.clickID == clickID else { return }
        if click.hadPreClickPopup {
            let owners = menuBarOwnerPIDs(for: click.managedPID)
            if !hasAnyMenuBarPopup(owners, click.clickPoint),
               frontmostPID() != click.managedPID,
               frontmostPID() != click.rawPID {
                lastMenuBarExtraClick = nil
            }
            return
        }
        let owners = menuBarOwnerPIDs(for: click.managedPID)
        guard !hasAnyMenuBarPopup(owners, click.clickPoint),
              observedDialogPID != click.managedPID,
              observedDialogPID != click.rawPID,
              tracker.activeMenuBarPopupPID() != click.managedPID,
              tracker.activeMenuBarPopupPID() != click.rawPID else { return }
        guard frontmostPID() == click.managedPID else { return }
        if let observedFocus,
           state.windows[observedFocus]?.pid == click.managedPID,
           state.isVisible(observedFocus) {
            return
        }
        let explicit = liveActiveWorkspaceFocusedWindow(for: click.managedPID)
        _ = activateAppInWorkspace(pid: click.managedPID, explicitWindow: explicit, source: .menuBar)
    }

    func resolveManagedPID(rawPID: pid_t, bundleID: String?) -> pid_t? {
        if state.windows.values.contains(where: { $0.pid == rawPID }) { return rawPID }
        guard let bundleID else { return nil }
        if let activeHit = state.windows.values.first(where: { $0.bundleID == bundleID && state.isActive($0.workspace) }) {
            return activeHit.pid
        }
        return state.windows.values.first(where: { $0.bundleID == bundleID })?.pid
    }

    func menuBarOwnerPIDs(for managedPID: pid_t) -> Set<pid_t> {
        var pids: Set<pid_t> = [managedPID]
        if let click = lastMenuBarExtraClick, click.managedPID == managedPID {
            pids.insert(click.rawPID)
        }
        if demo == nil,
           let bundleID = state.windows.values.first(where: { $0.pid == managedPID })?.bundleID ?? tracker.application(for: managedPID)?.bundleIdentifier {
            for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.bundleIdentifier == bundleID {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    private func liveActiveWorkspaceFocusedWindow(for pid: pid_t) -> WindowID? {
        guard frontmostPID() == pid,
              let id = focusedManagedWindowForPID(pid),
              let w = state.windows[id],
              w.pid == pid,
              !w.isSuspended,
              state.isActive(w.workspace) else { return nil }
        return id
    }

    private func isRecentExplicitActivation(for pid: pid_t, window: WindowID? = nil) -> Bool {
        guard let act = recentExplicitActivation, act.pid == pid,
              act.at.duration(to: .now) < explicitActivationWindow else { return false }
        if let window, let pinned = act.window { return pinned == window }
        return true
    }

    private func pruneRecentDeminiaturizations() {
        let now = ContinuousClock.now
        recentDeminiaturizations.removeAll { $0.at.duration(to: now) >= .seconds(1.5) }
    }

    private func normalizedWindowTitle(for id: WindowID, recordedTitle: String? = nil) -> String? {
        guard let raw = (recordedTitle ?? title(of: id) ?? tracker.element(for: id)?.title)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    private func hasOtherFocusedSamePIDSurface(
        for pid: pid_t,
        excluding windowID: WindowID,
        liveAXFocused: WindowID?
    ) -> Bool {
        if let liveAXFocused {
            return liveAXFocused != windowID
        }
        if observedDialogPID == pid {
            return true
        }
        return observedFocus != nil
            && observedFocus != windowID
            && state.windows[observedFocus!]?.pid == pid
            && state.isVisible(observedFocus!)
    }

    private func hasAmbiguousMinimizedOrRestoredSibling(
        excluding windowID: WindowID,
        expectedTitle: String?,
        pid: pid_t? = nil,
        recentSince: ContinuousClock.Instant? = nil,
        candidatePID: pid_t? = nil,
        frontmost: pid_t? = nil
    ) -> Bool {
        let expected = expectedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        func matchesTitle(_ id: WindowID, _ recorded: String?) -> Bool {
            guard let expected, !expected.isEmpty else { return true }
            return normalizedWindowTitle(for: id, recordedTitle: recorded) == expected
        }
        if state.windows.values.contains(where: { other in
            guard other.id != windowID, other.isMinimized else { return false }
            if let pid, other.pid != pid { return false }
            return matchesTitle(other.id, nil)
        }) {
            return true
        }
        guard let recentSince else { return false }
        return recentDeminiaturizations.contains { other in
            guard other.id != windowID, !other.alreadyActivated, other.at >= recentSince else { return false }
            if let pid, other.pid != pid { return false }
            if let candidatePID, frontmost == candidatePID, other.pid != candidatePID {
                return false
            }
            return matchesTitle(other.id, other.title)
        }
    }

    private enum DockMinimizedEvidence: Int, Comparable {
        case unambiguousRestore = 1
        case foregroundAX = 2
        case explicitFocus = 3
        case alreadyActivated = 4

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private func matchesExpectedMinimizedTitle(
        _ expectedTitle: String?,
        windowID: WindowID,
        recordedTitle: String?
    ) -> Bool {
        let expected = expectedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expected, !expected.isEmpty else { return true }
        if let actual = normalizedWindowTitle(for: windowID, recordedTitle: recordedTitle) {
            return actual == expected
        }
        return !state.windows.keys.contains {
            $0 != windowID && normalizedWindowTitle(for: $0) == expected
        }
    }

    private func validatedCarriedMinimizedFocus(
        _ deferredFocus: DeferredFocus?,
        expectedTitle: String?,
        frontmostAtDown: pid_t?,
        downTime: ContinuousClock.Instant,
        frontmost: pid_t?
    ) -> DeferredFocus? {
        guard let df = deferredFocus,
              df.generation == focusEventGeneration,
              let w = state.windows[df.window],
              !w.isFullscreen else { return nil }
        let isMinimizedOrRestored = w.isMinimized || recentDeminiaturizations.contains {
            $0.id == df.window && !$0.alreadyActivated && $0.at >= downTime
        }
        guard isMinimizedOrRestored,
              matchesExpectedMinimizedTitle(expectedTitle, windowID: df.window, recordedTitle: nil),
              frontmost == nil || frontmost == w.pid || frontmost == frontmostAtDown else { return nil }
        return df
    }

    private func evaluateDockMinimizedCandidate(
        expectedTitle: String?,
        frontmostAtDown: pid_t?,
        windowID: WindowID,
        pid: pid_t,
        recordedTitle: String? = nil,
        clickDownTime: ContinuousClock.Instant? = nil,
        liveAXFocused: WindowID?,
        frontmost: pid_t?,
        alreadyActivated: Bool = false,
        confirmedByFocus: Bool = false
    ) -> DockMinimizedEvidence? {
        guard matchesExpectedMinimizedTitle(expectedTitle, windowID: windowID, recordedTitle: recordedTitle) else {
            return nil
        }
        if let liveAXFocused, liveAXFocused != windowID {
            return nil
        }
        let isKnownForegroundPID = frontmost == pid
        let isForegroundOrUnknown = frontmost == nil || frontmost == pid
        if alreadyActivated {
            return .alreadyActivated
        }
        if confirmedByFocus || observedFocus == windowID {
            if isForegroundOrUnknown { return .explicitFocus }
            guard frontmost == frontmostAtDown else { return nil }
            let ambiguous = hasAmbiguousMinimizedOrRestoredSibling(
                excluding: windowID,
                expectedTitle: expectedTitle,
                recentSince: clickDownTime,
                candidatePID: pid,
                frontmost: frontmost
            )
            return ambiguous ? nil : .explicitFocus
        }
        if liveAXFocused == windowID && isKnownForegroundPID {
            return .foregroundAX
        }
        if hasOtherFocusedSamePIDSurface(for: pid, excluding: windowID, liveAXFocused: nil) {
            return nil
        }
        if let frontmost, frontmost != pid, frontmost != frontmostAtDown {
            return nil
        }
        let ambiguous = hasAmbiguousMinimizedOrRestoredSibling(
            excluding: windowID,
            expectedTitle: expectedTitle,
            pid: (frontmost == pid && frontmost != frontmostAtDown) ? pid : nil,
            recentSince: clickDownTime,
            candidatePID: pid,
            frontmost: frontmost
        )
        return ambiguous ? nil : .unambiguousRestore
    }

    private func consumePendingDockMinimizedClick(
        matching id: WindowID,
        pid: pid_t,
        liveAXFocused: WindowID?,
        frontmost: pid_t?
    ) -> Bool {
        guard let click = pendingDockMinimizedClick else { return false }
        if click.expired {
            pendingDockMinimizedClick = nil
            return false
        }
        var confirmedFocusMatch = false
        if let cf = click.confirmedFocus, cf.generation == focusEventGeneration {
            if cf.window == id {
                confirmedFocusMatch = true
            } else if !(liveAXFocused == id && frontmost == pid) {
                return false
            }
        }
        guard evaluateDockMinimizedCandidate(
            expectedTitle: click.title,
            frontmostAtDown: click.frontmostAtDown,
            windowID: id,
            pid: pid,
            clickDownTime: click.downTime,
            liveAXFocused: liveAXFocused,
            frontmost: frontmost,
            confirmedByFocus: confirmedFocusMatch
        ) != nil else { return false }
        pendingDockMinimizedClick = nil
        recentDeminiaturizations.removeAll()
        return true
    }

    private func consumePendingDockMinimizedClickOnFocus(matching id: WindowID, pid: pid_t) -> Bool {
        guard let click = pendingDockMinimizedClick else { return false }
        if click.expired {
            pendingDockMinimizedClick = nil
            return false
        }
        pruneRecentDeminiaturizations()
        guard let restored = recentDeminiaturizations.last(where: {
            $0.id == id && !$0.alreadyActivated && $0.at >= click.downTime
        }) else { return false }
        let liveAXFocused = focusedManagedWindowForPID(pid)
        let front = frontmostPID()
        guard evaluateDockMinimizedCandidate(
            expectedTitle: click.title,
            frontmostAtDown: click.frontmostAtDown,
            windowID: id,
            pid: pid,
            recordedTitle: restored.title,
            clickDownTime: click.downTime,
            liveAXFocused: liveAXFocused,
            frontmost: front,
            confirmedByFocus: true
        ) != nil else { return false }
        pendingDockMinimizedClick = nil
        recentDeminiaturizations.removeAll()
        recentExplicitActivation = ExplicitActivation(pid: pid, window: id, source: .dock, at: .now)
        return true
    }

    private func isRecentMenuBarActivationCandidate(for pid: pid_t) -> Bool {
        guard let click = lastMenuBarExtraClick, click.managedPID == pid,
              click.clickID == menuBarClickGeneration,
              !click.hadPreClickPopup,
              click.at.duration(to: .now) < .seconds(5) else { return false }
        return !hasAnyMenuBarPopup(menuBarOwnerPIDs(for: pid), click.clickPoint)
    }

    @discardableResult
    func activateAppInWorkspace(
        pid: pid_t,
        explicitWindow: WindowID?,
        source: ExplicitActivation.Source? = nil
    ) -> WindowID? {
        guard !isShutDown else { return nil }
        deferredUnhideChecks.removeValue(forKey: pid)?.cancel()
        menuBarUnhideHoldChecks.removeValue(forKey: pid)?.cancel()
        menuBarUnhideHoldPoint[pid] = nil
        stageHideDeferredPIDs.remove(pid)
        menuBarUnhideHoldPIDs.remove(pid)
        stageHideBlockedUntil[pid] = nil

        let targetID: WindowID? = if let explicitWindow,
                                     let w = state.windows[explicitWindow],
                                     w.pid == pid, !w.isFullscreen {
            explicitWindow
        } else {
            state.preferredActivationWindow(for: pid, preferActiveWorkspace: true, includeMinimized: true, includeHidden: true)
        }
        guard let targetID, let w = state.windows[targetID] else { return nil }

        if w.isAppHidden {
            stageUnhideTime[pid] = .now
            _ = unhideApp(pid)
            for (id, win) in state.windows where win.pid == pid { supervisor.invalidate(id) }
            state.setAppHidden(pid: pid, false)
        }
        if w.isMinimized {
            guard deminiaturizeWindow(targetID) else { return nil }
            supervisor.invalidate(targetID)
            state.setMinimized(targetID, false)
        }

        if let source {
            recentExplicitActivation = ExplicitActivation(pid: pid, window: targetID, source: source, at: .now)
        }
        focusEventGeneration &+= 1
        let t = state.switchToWindow(targetID, now: Date())
        observedFocus = targetID
        observedDialogPID = nil
        commit(t, forceActivate: true)
        return targetID
    }

    func isGrabbed(_ id: WindowID, claim: Bool = true) -> Bool {
        guard isPrimaryMouseDown(), state.isVisible(id) else { return false }
        guard var cur = press else { return pressTarget(at: currentMousePoint()).candidates[id] != nil }
        if let held = cur.window { return held == id }; guard claim, cur.candidates[id] != nil else { return false }
        cur.window = id; press = cur; return true
    }

    func pressTarget(at point: CGPoint) -> Press {
        let ours = Set(NSApp.windows.compactMap { UInt32(exactly: $0.windowNumber) })
        let wins = onScreenWindows().filter { !ours.contains($0.id) }
        var candidates: [WindowID: CGRect] = [:]
        for w in DragGesture.pressed(at: point, in: wins) where state.windows[WindowID(w.id)] != nil { candidates[WindowID(w.id)] = w.frame }
        return Press(point: point, candidates: candidates)
    }

    func beginInteraction(with id: WindowID) {
        if interaction?.window == id { trackInteraction(); return }; if interaction != nil { finishInteraction() }
        let pressed = press.flatMap { $0.window == id ? $0 : nil }; guard let start = pressed?.candidates[id] ?? supervisor.frame(of: id) else { return }
        pendingFrames.removeValue(forKey: id)?.cancel(); supervisor.record(id, at: start)
        interaction = Interaction(window: id, start: start, grab: pressed?.point ?? currentMousePoint(),
                                  tree: state.windows[id].flatMap { state.workspace($0.workspace)?.tree }, lastFrame: start)
        updateTileFocusHighlight(animated: false)
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.trackInteraction() } }
        RunLoop.main.add(timer, forMode: .common); interactionTimer = timer; trackInteraction()
    }

    func trackInteraction() {
        guard let cur = interaction else { return }
        guard isPrimaryMouseDown() else { finishInteraction(); return }
        guard let frame = tracker.element(for: cur.window)?.frame, !frame.isAlmostEqual(to: cur.lastFrame) else { return }
        supervisor.record(cur.window, at: frame)
        switch interaction?.follow(frame) {
        case .move?: dragMoved(cur.window, at: currentMousePoint())
        case .resize(let edges)?:
            if state.resizeTiledWindow(cur.window, to: frame, edges: edges, from: cur.tree), let ws = state.windows[cur.window]?.workspace { reflowWorkspace(ws, excluding: cur.window) }
        case nil: break
        }
    }

    func reflowWorkspace(_ id: WorkspaceID, excluding excluded: WindowID? = nil) {
        guard !reflowInFlight else { if excluded != nil { reflowPending = true }; return }
        guard let order = state.workspace(id)?.windowOrder else { return }; let frames = state.placedFrames(in: id)
        let requests: [PlacementSupervisor.Request] = order.compactMap { win in
            guard win != excluded, let m = state.windows[win], !m.isSuspended, state.isVisible(win),
                  let f = frames[win], supervisor.target(of: win) != .shown(f), let el = tracker.element(for: win) else { return nil }
            return .init(id: win, pid: m.pid, element: el, target: .shown(f), followup: .none)
        }
        guard !requests.isEmpty else { return }; reflowInFlight = true
        supervisor.apply(requests, focus: nil) { [weak self] in
            guard let self else { return }; self.reflowInFlight = false; self.updateDimming(); self.updateTileFocusHighlight(animated: false)
            if self.reflowPending, let cur = self.interaction?.window, let ws = self.state.windows[cur]?.workspace { self.reflowPending = false; self.reflowWorkspace(ws, excluding: cur) }
        }
    }

    func finishInteraction() {
        interactionTimer?.invalidate(); interactionTimer = nil; guard var done = interaction else { return }; interaction = nil; reflowPending = false
        let involved = state.windows[done.window].flatMap { state.workspace($0.workspace)?.windowOrder } ?? []
        let frame = tracker.element(for: done.window)?.frame, gesture = frame.map { done.follow($0) } ?? done.gesture
        let resized = { if case .resize = gesture { true } else { false } }()
        if !resized, dragEnded(done.window) { return }
        if state.isTiled(done.window), let frame {
            switch gesture {
            case .resize(let edges)?: _ = state.resizeTiledWindow(done.window, to: frame, edges: edges, from: done.tree)
            case .move?: if isOnMainDisplay(frame) { _ = state.dropTiledWindow(done.window, at: currentMousePoint()) } else { releaseWindow(done.window) }
            case nil: break
            }
        }
        for id in involved + [done.window] where state.windows[id] != nil { supervisor.invalidate(id) }; commit(.init(layoutChanged: true))
    }

    func scheduleSettle(_ id: WindowID, after delay: TimeInterval) {
        guard !isShutDown, tracker.element(for: id) != nil else { return }; pendingFrames[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleFrame(of: id) }; pendingFrames[id] = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func settleFrame(of id: WindowID) {
        pendingFrames[id] = nil; guard !isShutDown, let window = state.windows[id] else { if !isShutDown { adoptIfOnMainDisplay(id) }; return }
        guard !supervisor.isPlacing(id), let element = tracker.element(for: id) else { return }
        if isPrimaryMouseDown() {
            if isGrabbed(id, claim: false) { if state.isTiled(id), state.isVisible(id) { beginInteraction(with: id); return }; userTouched.insert(id) }
            scheduleSettle(id, after: 0.08); return
        }
        guard let snap = element.frameAndFullScreen() else { return }
        if snap.isFullScreen != window.isFullscreen { supervisor.invalidate(id); state.setFullscreen(id, snap.isFullScreen); commit(.init(layoutChanged: true)); return }
        guard !window.isSuspended, let frame = snap.frame, let request = placementRequest(for: id) else { return }
        let byUser = userTouched.remove(id) != nil; guard state.isVisible(id) else { supervisor.windowMoved(request, to: frame); return }
        if state.isTiled(id) { settleTiled(id, frame: frame, byUser: byUser, request: request); return }
        guard case .shown(let placed) = request.target else { return }
        supervisor.noteMeasuredSize(id, size: frame.size)
        guard !frame.isAlmostEqual(to: placed) else { return }
        guard isOnMainDisplay(frame) else { releaseWindow(id); return }
        if let corrected = state.updateFrame(id, to: frame) {
            if corrected.isAlmostEqual(to: placed) { state.updateFrame(id, to: frame, constrain: false); supervisor.record(id, at: frame) }
            else { supervisor.apply([.init(id: id, pid: window.pid, element: element, target: .shown(corrected), followup: .report)], focus: nil) }
        } else { supervisor.record(id, at: frame) }
        refreshUI(animated: true); scheduleRecoverySave()
    }

    func settleTiled(_ id: WindowID, frame: CGRect, byUser: Bool, request: PlacementSupervisor.Request) {
        guard byUser, case .shown(let placed) = request.target else { supervisor.windowMoved(request, to: frame); return }
        guard isOnMainDisplay(frame) else { releaseWindow(id); return }
        if abs(frame.width - placed.width) > 1 || abs(frame.height - placed.height) > 1 { _ = state.resizeTiledWindow(id, to: frame) }
        else { _ = state.dropTiledWindow(id, at: ScreenSpace.toAX(NSEvent.mouseLocation)) }
        supervisor.invalidate(id); commit(.init(layoutChanged: true))
    }

    func trackerWindowMinimized(_ id: WindowID, minimized: Bool) {
        guard let winBefore = state.windows[id] else { if !minimized { scheduleSettle(id, after: 0.06) }; return }
        if !minimized && !winBefore.isMinimized { return }
        let focusOutsideManaged = observedFocus == nil
        supervisor.invalidate(id); if minimized, observedFocus == id { observedFocus = nil }
        let now = Date(); var t = state.setMinimized(id, minimized, now: now)
        if !minimized { pruneRecentDeminiaturizations() }
        let front = frontmostPID()
        let liveAXFocused = focusedManagedWindowForPID(winBefore.pid)
        let matchedMinimizedClick = !minimized && consumePendingDockMinimizedClick(
            matching: id,
            pid: winBefore.pid,
            liveAXFocused: liveAXFocused,
            frontmost: front
        )
        if matchedMinimizedClick, state.windows[id]?.isSuspended == true {
            if state.windows[id]?.isAppHidden == true && state.windows[id]?.isFullscreen == false {
                recentExplicitActivation = ExplicitActivation(pid: winBefore.pid, window: id, source: .dock, at: .now)
            }
            if focusOutsideManaged { t.focusWindow = nil }
            commit(t)
            return
        }
        let explicitFromDockOrClick = !minimized && (matchedMinimizedClick || isRecentExplicitActivation(for: winBefore.pid, window: id))
        let corroboratedByFocusOrAX: Bool = if explicitFromDockOrClick || observedFocus == id {
            true
        } else if hasOtherFocusedSamePIDSurface(for: winBefore.pid, excluding: id, liveAXFocused: liveAXFocused) {
            false
        } else if pendingDockMinimizedClick != nil {
            false
        } else if front != winBefore.pid {
            false
        } else if let pending = pendingDockClick {
            liveAXFocused == id || !hasAmbiguousMinimizedOrRestoredSibling(
                excluding: id,
                expectedTitle: nil,
                pid: front == pending.frontmostAtDown ? nil : winBefore.pid,
                recentSince: pending.downTime,
                candidatePID: winBefore.pid,
                frontmost: front
            )
        } else {
            true
        }
        let shouldFocusDeminiaturized = !minimized && state.windows[id]?.isSuspended == false && corroboratedByFocusOrAX
        if shouldFocusDeminiaturized {
            let ft = explicitFromDockOrClick ? state.switchToWindow(id, now: now) : state.noteFocus(id, now: now)
            t.layoutChanged = t.layoutChanged || ft.layoutChanged
            t.focusWindow = ft.focusWindow ?? t.focusWindow; t.focusDisplay = ft.focusDisplay ?? t.focusDisplay
            if explicitFromDockOrClick || ft.focusWindow == id {
                if pendingDockClick != nil {
                    recentDeminiaturizations.append(
                        RecentDeminiaturization(id: id, pid: winBefore.pid, title: title(of: id), alreadyActivated: true, at: .now)
                    )
                }
                if matchedMinimizedClick || (ft.focusWindow == id && pendingDockClick != nil) {
                    recentExplicitActivation = ExplicitActivation(pid: winBefore.pid, window: id, source: .dock, at: .now)
                }
                focusEventGeneration &+= 1
                observedFocus = id; observedDialogPID = nil
                commit(t, forceActivate: true)
                return
            }
        }
        if !minimized, (pendingDockClick != nil || pendingDockMinimizedClick != nil) {
            recentDeminiaturizations.append(
                RecentDeminiaturization(id: id, pid: winBefore.pid, title: title(of: id), alreadyActivated: false, at: .now)
            )
        }
        if focusOutsideManaged { t.focusWindow = nil }
        commit(t)
    }

    func trackerWindowTitleChanged(_ id: WindowID) { if demo == nil, state.windows[id] != nil { scheduleTitleRefresh(for: [id], force: true) } }
    private func recordKnownTitle(_ title: String?, for id: WindowID) {
        guard let title else { return }; titleGenerationCounter += 1; titleGenerations[id] = titleGenerationCounter; cardTitles[id] = title
    }

    // MARK: Displays & UI

    func displaysChanged() {
        screens = Displays.current(); state.updateDisplays(Self.managed(screens)); dimmer.invalidate(); cachedSplits = nil
        parkFailedWindowIDs.removeAll()
        refreshNotices(); supervisor.invalidateParked(); for id in tracker.windowIDs { _ = adopt(id) }; commit(.init(layoutChanged: true))
    }

    static func managed(_ displays: [DisplayInfo]) -> [DisplayInfo] { displays.filter(\.isMain) }
    var screenFrames: [CGRect] { screens.map(\.frame) }
    func isOnMainDisplay(_ frame: CGRect) -> Bool { state.mainDisplay.map { DisplayInfo.display(containing: frame, in: screens) == $0 } ?? false }

    func scheduleUIRefresh() {
        guard !isShutDown else { return }
        focusRefreshScheduled = false; guard !uiRefreshScheduled else { return }; uiRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in guard let self, !self.isShutDown else { return }; self.uiRefreshScheduled = false; self.refreshUI(animated: true) }
    }

    func scheduleFocusRefresh() {
        guard !isShutDown, !uiRefreshScheduled, !focusRefreshScheduled else { return }; focusRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in guard let self, !self.isShutDown, self.focusRefreshScheduled else { return }; self.focusRefreshScheduled = false; self.refreshFocusOnly() }
    }

    func refreshUI(animated: Bool) { refreshStage(animated: animated); updateDimming(animated: animated); onChange?() }

    func dimReferenceWindow() -> WindowID? {
        if let observedFocus { return observedFocus }
        if let pid = observedDialogPID {
            if let last = state.focusedWindow, state.windows[last]?.pid == pid, state.isVisible(last) { return last }
            return state.mainDisplay.flatMap { state.activeWorkspace[$0] }.flatMap(state.workspace)?.windowOrder.first { state.windows[$0]?.pid == pid && state.isVisible($0) }
        }
        return (stage.settings.isVisible && NSApp.isActive) ? state.focusedWindow.flatMap { state.isVisible($0) ? $0 : nil } : nil
    }

    func updateDimming(animated: Bool = true) {
        guard demo == nil else { return }; dimmer.amount = config.dim.amount
        guard config.dim.enabled, !stage.overview.isOpen, !stage.fan.isOpen else { dimmer.update([:], focus: nil, animated: animated); return }
        let focus = dimReferenceWindow(), candidates = state.windowsToDim(focusedWindow: focus).filter { !supervisor.isPlacing($0) }
        guard !candidates.isEmpty else { dimmer.update([:], focus: focus, animated: animated); return }
        let live = resolveDimFrames(Array(candidates)); var targets: [WindowID: CGRect] = [:]; targets.reserveCapacity(live.count)
        for id in candidates { if let f = live[id], !ParkingGeometry.looksParked(f, displays: screenFrames) { targets[id] = f } }
        dimmer.update(targets, focus: focus, animated: animated)
    }

    func appName(for pid: pid_t) -> String {
        if let cached = appNameCache[pid] { return cached }
        guard let r = demo?.appName(for: pid) ?? tracker.application(for: pid)?.localizedName ?? NSRunningApplication(processIdentifier: pid)?.localizedName else { return tr("Window", "窗口") }
        appNameCache[pid] = r; return r
    }

    func title(of id: WindowID) -> String? { demo?.title(for: id) ?? cardTitles[id] }

    func prepareTitlesForDisplay(_ ids: [WindowID]) {
        guard demo == nil else { return }; let now = ContinuousClock.now
        let stale = ids.filter { id in
            state.windows[id] != nil && (cardTitles[id] == nil || !tracker.observesTitleNotifications(for: id) || (lastTitleRefresh[id].map { $0.duration(to: now) >= .seconds(5) } ?? true))
        }
        scheduleTitleRefresh(for: stale, force: false, minInterval: .seconds(2), delay: 0)
    }

    func scheduleTitleRefresh(for ids: [WindowID], force: Bool = false, minInterval: Duration = .seconds(2), delay: TimeInterval? = nil) {
        guard demo == nil else { return }; let now = ContinuousClock.now
        let eligible = ids.filter { id in
            state.windows[id] != nil && tracker.element(for: id) != nil && (force || (lastTitleRefresh[id].map { $0.duration(to: now) >= minInterval } ?? true))
        }
        guard !eligible.isEmpty else { return }; pendingTitleRefreshes.formUnion(eligible)
        let wait = max(0, delay ?? titleRefreshCoalesceInterval)
        if wait == 0 { titleRefreshWork?.cancel(); titleRefreshWork = nil; flushPendingTitleRefreshes(); return }
        guard titleRefreshWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.titleRefreshWork = nil; self?.flushPendingTitleRefreshes() } }
        titleRefreshWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func flushPendingTitleRefreshes() {
        guard !pendingTitleRefreshes.isEmpty else { return }
        let batch = Array(pendingTitleRefreshes); pendingTitleRefreshes.removeAll(); refreshTitlesAsync(for: batch)
    }

    func refreshTitlesAsync(for ids: [WindowID]) {
        guard demo == nil else { return }; let now = ContinuousClock.now
        var seen: Set<WindowID> = [], items: [(id: WindowID, pid: pid_t, element: AXUIElement)] = [], expectedGen: [WindowID: UInt64] = [:]
        for id in ids where seen.insert(id).inserted {
            guard let pid = state.windows[id]?.pid, let el = tracker.element(for: id) else { continue }
            titleGenerationCounter += 1; let gen = titleGenerationCounter
            titleGenerations[id] = gen; expectedGen[id] = gen; lastTitleRefresh[id] = now; items.append((id, pid, el))
        }
        guard !items.isEmpty else { return }
        supervisor.readTitles(items) { [weak self] fetched in
            guard let self else { return }; var changedIDs: Set<WindowID> = []
            for (id, fresh) in fetched where self.state.windows[id] != nil && self.titleGenerations[id] == expectedGen[id] && self.cardTitles[id] != fresh {
                self.cardTitles[id] = fresh; changedIDs.insert(id)
            }
            guard !changedIDs.isEmpty else { return }
            if self.stage.fan.isOpen {
                for idx in self.stage.fan.fan.cards.indices where changedIDs.contains(self.stage.fan.fan.cards[idx].id) {
                    if let fresh = self.cardTitles[self.stage.fan.fan.cards[idx].id] { self.stage.fan.fan.cards[idx].title = fresh }
                }
            }
            self.stage.workspaceSurface.refreshOpenMenuTitles()
            if let main = self.state.mainDisplay, let active = self.state.activeWorkspace[main], self.state.deck(of: active).contains(where: { changedIDs.contains($0) }) { self.scheduleUIRefresh() }
        }
    }

    func icon(for pid: pid_t) -> CGImage? {
        if let cached = iconCache[pid] { return cached }
        let small = (demo?.icon(for: pid) ?? NSRunningApplication(processIdentifier: pid)?.icon).flatMap { Self.render($0, pixels: 192) }
        iconCache[pid] = small; return small
    }

    static func render(_ image: NSImage, pixels: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        ctx.interpolationQuality = .high; NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels)); NSGraphicsContext.restoreGraphicsState(); return ctx.makeImage()
    }

    func scheduleRecoverySave() {
        guard !isShutDown, demo == nil, !saveScheduled else { return }; saveScheduled = true
        after(0.5) { [weak self] in guard let self, !self.isShutDown else { return }; self.saveScheduled = false; self.recovery.saveLater(self.state, stageHiddenPIDs: self.stageHiddenPIDs) }
    }


    func saveWorkspacePreset(named name: String) {
        let presetName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !presetName.isEmpty else { return }

        // Give every currently managed window a stable ID for this preset.
        var presetIDs: [WindowID: UUID] = [:]

        for window in state.windows.values {
            presetIDs[window.id] = UUID()
        }

        // Convert the live BSP tree from WindowIDs to preset UUIDs.
        func convertTree(_ node: BSPNode) -> PresetTreeNode? {
            switch node {
                case .leaf(let windowID):
                guard let id = presetIDs[windowID] else { return nil }
                return .leaf(id)

                case .split(let axis, let ratio, let first, let second):
                let convertedFirst = convertTree(first)
                let convertedSecond = convertTree(second)

                guard let firstNode = convertedFirst else {
                    return convertedSecond
                }

                guard let secondNode = convertedSecond else {
                    return firstNode
                }

                return .split(
                    axis: axis,
                    ratio: ratio,
                    first: firstNode,
                    second: secondNode
                )
            }
        }

        // Save connected display information.
        let presetDisplays = state.displays.map { display in
            PresetDisplay(
                name: display.name,
                width: Double(display.visibleFrame.width),
                height: Double(display.visibleFrame.height)
            )
        }

        // Disambiguate windows belonging to the same app with the same title.
        var occurrences: [String: Int] = [:]
        var presetWindows: [PresetWindow] = []

        for window in state.windows.values.sorted(by: { $0.id < $1.id }) {
            guard let presetID = presetIDs[window.id] else { continue }

            let workspace = state.workspace(window.workspace)
            let display = workspace?.display.flatMap { displayID in
                state.displays.first { $0.id == displayID }
            } ?? state.displays.first {
                $0.frame.intersects(window.frame)
            }

            guard let display else { continue }

            let area = display.visibleFrame
            guard area.width > 0, area.height > 0 else { continue }

            let trackedWindow = tracker.describe(window.id)
            let savedFrame = trackedWindow?.frame ?? window.frame

            let windowTitle = trackedWindow?.title ?? title(of: window.id)
            let bundleID = trackedWindow?.bundleID ?? window.bundleID

            let identityKey = "\(bundleID ?? "")|\(windowTitle ?? "")"
            let occurrence = occurrences[identityKey, default: 0]
            occurrences[identityKey] = occurrence + 1

            presetWindows.append(
                PresetWindow(
                    id: presetID,
                    bundleID: bundleID,
                    title: windowTitle,
                    occurrence: occurrence,
                    workspaceIndex: workspace?.index ?? 1,
                    displayName: display.name,
                    x: Double((savedFrame.minX - area.minX) / area.width),
                    y: Double((savedFrame.minY - area.minY) / area.height),
                    width: Double(savedFrame.width / area.width),
                    height: Double(savedFrame.height / area.height),
                    isFloating: window.isFloating
                )
            )
        }

    // Save each workspace's layout and window ordering.
        let presetWorkspaces = state.workspaces.map { workspace in
            PresetWorkspace(
                workspaceIndex: workspace.index,
                displayName: workspace.display.flatMap { displayID in
                    state.displays.first { $0.id == displayID }?.name
                },
                layout: workspace.layout,
                tree: workspace.tree.root.flatMap { convertTree($0) },
                stack: workspace.stack.windows.compactMap { presetIDs[$0] },
                zoomedWindowID: workspace.zoomedWindow.flatMap {
                    presetIDs[$0]
                }
            )
        }

        let snapshot = WorkspacePresetSnapshot(
            windows: presetWindows,
            workspaces: presetWorkspaces,
            displays: presetDisplays
        )

        var presets = workspacePresetStore.load()
        presets.append(
            WorkspacePreset(name: presetName, snapshot: snapshot)
        )
        workspacePresetStore.save(presets)
    }

    func promptToSaveWorkspacePreset() {
        let alert = NSAlert()
        alert.messageText = "Save Workspace Preset"
        alert.informativeText = "Enter a name for your current workspace layout."
        alert.alertStyle = .informational

        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        nameField.placeholderString = "Preset name"
        alert.accessoryView = nameField

        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty else {
            let error = NSAlert()
            error.messageText = "Preset name cannot be empty."
            error.alertStyle = .warning
            error.runModal()
            return
        }

        saveWorkspacePreset(named: name)

        let confirmation = NSAlert()
        confirmation.messageText = "Workspace Preset Saved"
        confirmation.informativeText = "Your layout was saved as '\(name)'."
        confirmation.alertStyle = .informational
        confirmation.runModal()
    }

    func promptToRestoreWorkspacePreset() {
        let presets = workspacePresetStore.load()

        guard !presets.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No Workspace Presets"
            alert.informativeText = "Save a workspace preset before trying to restore one."
            alert.alertStyle = .informational
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Restore Workspace Preset"
        alert.informativeText = "Choose a workspace preset to restore."
        alert.alertStyle = .informational

        let popup = NSPopUpButton(
            frame: NSRect(x: 0, y: 0, width: 280, height: 26),
            pullsDown: false
        )

        popup.addItems(withTitles: presets.map(\.name))
        alert.accessoryView = popup

        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        let index = popup.indexOfSelectedItem
        guard presets.indices.contains(index) else {
            return
        }

        restoreWorkspacePreset(presets[index])
    }

    func promptToDeleteWorkspacePreset() {
        let presets = workspacePresetStore.load()

        guard !presets.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No Workspace Presets"
            alert.informativeText = "There are no saved presets to delete."
            alert.alertStyle = .informational
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Delete Workspace Preset"
        alert.informativeText = "Select the preset you want to delete."
        alert.alertStyle = .warning

        let popup = NSPopUpButton(
            frame: NSRect(x: 0, y: 0, width: 280, height: 26),
            pullsDown: false
        )

        popup.addItems(withTitles: presets.map(\.name))
        alert.accessoryView = popup

        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        let index = popup.indexOfSelectedItem
        guard presets.indices.contains(index) else {
            return
        }

        let selectedPreset = presets[index]

        let confirmation = NSAlert()
        confirmation.messageText = "Are you sure?"
        confirmation.informativeText =
            "Delete '\(selectedPreset.name)'? This action cannot be undone."
        confirmation.alertStyle = .warning
        confirmation.addButton(withTitle: "Delete")
        confirmation.addButton(withTitle: "Cancel")

        guard confirmation.runModal() == .alertFirstButtonReturn else {
            return
        }

        deleteWorkspacePreset(id: selectedPreset.id)
    }

    private func restoreWorkspacePreset(_ preset: WorkspacePreset) {
        let snapshot = preset.snapshot

        // Match current workspaces by their configured index.
        let workspaceMap = Dictionary(
            uniqueKeysWithValues: state.workspaces.map {
                ($0.index, $0.id)
            }
        )

        // Group currently running windows by app bundle ID and title.
        var liveWindows: [String: [TrackedWindow]] = [:]

        func identityKey(_ bundleID: String?, _ title: String?) -> String {
            "\(bundleID ?? "")|\(title ?? "")"
        }

        for id in tracker.windowIDs.sorted() {
            guard let tracked = tracker.describe(id) else {
                continue
            }

            let key = identityKey(tracked.bundleID, tracked.title)
            liveWindows[key, default: []].append(tracked)
        }

        // Map saved preset UUIDs to currently running WindowIDs.
        var windowMap: [UUID: WindowID] = [:]

        for saved in snapshot.windows {
            guard saved.bundleID != nil || saved.title != nil else {
                continue
            }

            let key = identityKey(saved.bundleID, saved.title)

            guard let candidates = liveWindows[key],
                  candidates.indices.contains(saved.occurrence) else {
                continue
            }

            let matched = candidates[saved.occurrence]
            windowMap[saved.id] = matched.id
        }

        // Restore individual window placement.
        for saved in snapshot.windows {
            guard let windowID = windowMap[saved.id],
                  let workspaceID = workspaceMap[saved.workspaceIndex],
                  let workspace = state.workspace(workspaceID),
                  let displayID = workspace.display,
                  let display = state.display(displayID) else {
                continue
            }

            let area = display.visibleFrame

            let frame = CGRect(
                x: area.minX + CGFloat(saved.x) * area.width,
                y: area.minY + CGFloat(saved.y) * area.height,
                width: CGFloat(saved.width) * area.width,
                height: CGFloat(saved.height) * area.height
            )

            _ = state.restoreWindowPlacement(
                windowID,
                to: workspaceID,
                floating: saved.isFloating,
                frame: frame,
                now: Date()
            )
        }

        // Restore workspace layouts, BSP trees and Deck ordering.
        for saved in snapshot.workspaces {
            guard let workspaceID = workspaceMap[saved.workspaceIndex],
                  state.workspace(workspaceID)?.display != nil else {
                continue
            }

            let tree = workspacePresetStore.restorePresetTree(
                saved.tree,
                windowMap: windowMap
            )

            let stack = workspacePresetStore.restorePresetStack(
                saved.stack,
                windowMap: windowMap
            )

            let zoomedWindow = saved.zoomedWindowID.flatMap {
                windowMap[$0]
            }

            state.restoreLayout(
                of: workspaceID,
                mode: saved.layout,
                tree: tree,
                stack: stack,
                zoomedWindow: zoomedWindow
            )
        }

        // Apply everything in one reconciliation.
        commit(.init(layoutChanged: true))
    }

    func restoreWorkspacePreset(id: UUID) {
        guard let preset = workspacePresets().first(where: { $0.id == id }) else {
            return
        }

        restoreWorkspacePreset(preset)
    }

    func promptToDeleteWorkspacePreset(id: UUID) {
        guard let preset = workspacePresets().first(where: { $0.id == id }) else {
            return
        }

        let confirmation = NSAlert()
        confirmation.messageText = "Delete Workspace Preset?"
        confirmation.informativeText =
            "Delete '\(preset.name)'? This action cannot be undone."
        confirmation.alertStyle = .warning
        confirmation.addButton(withTitle: "Delete")
        confirmation.addButton(withTitle: "Cancel")

        guard confirmation.runModal() == .alertFirstButtonReturn else {
            return
        }

        deleteWorkspacePreset(id: id)
    }

    func deleteWorkspacePreset(id: UUID) {
        var presets = workspacePresetStore.load()
        presets.removeAll { $0.id == id }
        workspacePresetStore.save(presets)
    }

    func renameWorkspacePreset(id: UUID, name: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        var presets = workspacePresetStore.load()
        guard let index = presets.firstIndex(where: { $0.id == id }) else {
            return
        }

        presets[index].name = trimmedName
        presets[index].updatedAt = Date()
        workspacePresetStore.save(presets)
    }

    func promptToRenameWorkspacePreset(id: UUID) {
        guard let preset = workspacePresets().first(where: { $0.id == id }) else {
            return
        }

        let alert = NSAlert()
        alert.messageText = "Rename Workspace Preset"
        alert.informativeText = "Enter a new name for '\(preset.name)'."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let nameField = NSTextField(string: preset.name)
        nameField.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = nameField

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        renameWorkspacePreset(id: id, name: nameField.stringValue)
    }

    func workspacePresets() -> [WorkspacePreset] {
        workspacePresetStore.load()
    }
}
