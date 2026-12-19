import AppKit
@preconcurrency import ApplicationServices
import WorkspaceCore

struct TrackedWindow {
    let id: WindowID, pid: pid_t, bundleID: String?, element: AXUIElement, frame: CGRect, isMinimized: Bool, isAppHidden: Bool, title: String?, isResizable: Bool
    var descriptor: WindowDescriptor { WindowDescriptor(id: id, pid: pid, bundleID: bundleID, frame: frame, title: title, isResizable: isResizable) }
}

enum WindowFocusSource {
    case focusedWindow, mainWindow
}

@MainActor
protocol WindowTrackerDelegate: AnyObject {
    func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool)
    func trackerWindowCreated(_ window: TrackedWindow)
    func trackerWindowDestroyed(_ id: WindowID)
    func trackerWindowFocused(_ id: WindowID, source: WindowFocusSource)
    func trackerWindowFrameChanged(_ id: WindowID)
    func trackerWindowMinimized(_ id: WindowID, minimized: Bool)
    func trackerWindowTitleChanged(_ id: WindowID)
    func trackerApplication(_ pid: pid_t, hidden: Bool)
    func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?)
}

@MainActor
final class WindowTracker {
    weak var delegate: WindowTrackerDelegate?
    private final class AppEntry {
        let app: NSRunningApplication, element: AXUIElement
        var observer: AXObserver?, observerAttempts = 0, windows: [AXElementKey: WindowID] = [:]
        init(app: NSRunningApplication) { self.app = app; element = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(element, 0.75) }
    }

    private var apps: [pid_t: AppEntry] = [:], elements: [WindowID: AXUIElement] = [:]
    private var titleNotificationObserved: Set<WindowID> = [], tokens: [NSObjectProtocol] = []
    private var sweepTimer: Timer?, lastActivity = ContinuousClock.now, lastClosedSweep = ContinuousClock.now - .seconds(10)
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    var windowLayer: (CGWindowID) -> Int? = WindowIdentity.windowLayer(of:)
    var isWindowOnScreen: (CGWindowID) -> Bool = WindowIdentity.isWindowOnScreen(_:)
    var isMenuBarPopupFrame: (CGRect) -> Bool = { ScreenWindows.isMenuBarPopupFrame($0, displays: Displays.current()) }
    var onScreenMenuBarPopups: (pid_t) -> [ScreenWindows.MenuBarPopupCandidate] = { ScreenWindows.onScreenMenuBarPopups(for: $0, displays: Displays.current()) }
    var isRecentMenuBarClick: () -> Bool = { false }
    var menuBarClickID: () -> UInt64? = { nil }
    var recentMenuBarClickPoint: () -> CGPoint? = { nil }
    var preClickMenuBarPopupIDs: () -> Set<CGWindowID> = { [] }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    // A main window can be different from the window that has keyboard focus.
    var readFocusedWindowElement: (pid_t, AXUIElement) -> AXUIElement? = { _, app in
        app.element(kAXFocusedWindowAttribute)
    }
    var readMainWindowElement: (AXUIElement) -> AXUIElement? = { $0.element(kAXMainWindowAttribute) }
    var readWindowSnapshot: (AXUIElement) -> AXUIElement.WindowSnapshot? = { $0.snapshot() }
    var readWindowID: (AXUIElement, pid_t) -> CGWindowID? = { WindowIdentity.windowID(of: $0, pid: $1) }
    var allowsMainWindowFallback: (pid_t, WindowID?) -> Bool = { _, _ in true }
    private static let nonPopupWindowSubroles: Set<String> = [
        kAXStandardWindowSubrole, kAXDialogSubrole, "AXSystemDialog", "AXSheet", kAXFloatingWindowSubrole,
    ]
    private static func isHorizontallyAligned(_ frame: CGRect, with clickPoint: CGPoint) -> Bool {
        clickPoint.x >= frame.minX - 24 && clickPoint.x <= frame.maxX + 24
    }
    var menuBarActivationGraceDelay: TimeInterval = 0.25
    var popupCloseRecheckInterval: TimeInterval = 0.05
    var popupCloseRecheckMaxAttempts: Int = 12
    var focusRetryDelay: TimeInterval = 0.05
    private struct ActiveMenuBarPopup {
        let pid: pid_t
        var windowIDs: Set<CGWindowID>
        let clickID: UInt64?
        var requiresOnScreenCheck: Bool = false
    }
    private struct DeferredMenuBarClick {
        let pid: pid_t
        let clickID: UInt64?
        let clickPoint: CGPoint?
        let preClickIDs: Set<CGWindowID>
    }
    private struct ConsumedMenuBarClick {
        let id: UInt64?
    }
    private var deferredMenuBarFocusWork: DispatchWorkItem?, activeMenuBarPopup: ActiveMenuBarPopup?
    private var pendingDeferredMenuBarClick: DeferredMenuBarClick?, consumedMenuBarClick: ConsumedMenuBarClick?
    private var pendingFocusRetryWork: DispatchWorkItem?
    private var popupCloseRecheckWork: DispatchWorkItem?
    private var focusGeneration: UInt64 = 0

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, _ body: @escaping @Sendable @MainActor (NSRunningApplication) -> Void) {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { MainActor.assumeIsolated { body(app) } }
            })
        }
        watch(NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.attach($0, attempt: 0) }
        watch(NSWorkspace.didTerminateApplicationNotification) { [weak self] in self?.detach($0.processIdentifier) }
        watch(NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.activated($0) }
        for (name, hidden) in [(NSWorkspace.didHideApplicationNotification, true), (NSWorkspace.didUnhideApplicationNotification, false)] {
            watch(name) { [weak self] app in if let self, self.apps[app.processIdentifier] != nil { self.delegate?.trackerApplication(app.processIdentifier, hidden: hidden) } }
        }
        delegate?.trackerDidDiscover(NSWorkspace.shared.runningApplications.filter(shouldTrack).flatMap { attachNow($0) }, atLaunch: true)
        reportFrontmostFocus(); scheduleNextSweep()
    }

    func stop() {
        focusGeneration &+= 1
        deferredMenuBarFocusWork?.cancel(); deferredMenuBarFocusWork = nil
        pendingFocusRetryWork?.cancel(); pendingFocusRetryWork = nil
        popupCloseRecheckWork?.cancel(); popupCloseRecheckWork = nil
        activeMenuBarPopup = nil; pendingDeferredMenuBarClick = nil; consumedMenuBarClick = nil
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }; tokens.removeAll()
        sweepTimer?.invalidate(); sweepTimer = nil; apps.values.forEach(removeObserver); apps.removeAll(); elements.removeAll(); titleNotificationObserved.removeAll()
    }

    func element(for id: WindowID) -> AXUIElement? { elements[id] }
    func observesTitleNotifications(for id: WindowID) -> Bool { titleNotificationObserved.contains(id) }
    func registerElementForTesting(_ element: AXUIElement, id: WindowID, observesTitle: Bool = true) {
        elements[id] = element; if observesTitle { titleNotificationObserved.insert(id) } else { titleNotificationObserved.remove(id) }
    }
    func registerAppWindowForTesting(_ windowElement: AXUIElement, id: WindowID, app: NSRunningApplication) {
        let pid = app.processIdentifier
        let entry = apps[pid] ?? { let e = AppEntry(app: app); apps[pid] = e; return e }()
        entry.windows[AXElementKey(element: windowElement)] = id
        elements[id] = windowElement
    }
    var windowIDs: [WindowID] { Array(elements.keys) }
    func appElement(for pid: pid_t) -> AXUIElement? { apps[pid]?.element }
    func application(for pid: pid_t) -> NSRunningApplication? { apps[pid]?.app }
    func activeMenuBarPopupPID() -> pid_t? {
        guard let session = activeMenuBarPopup else { return nil }
        // A visibility query can run between the fade ending and the focus recheck.
        // Leave the session for the focus path to finish.
        if session.requiresOnScreenCheck, !session.windowIDs.isEmpty,
           !session.windowIDs.contains(where: { isWindowOnScreen($0) }) { return nil }
        return session.pid
    }
    var pendingMenuBarDeferPID: pid_t? { deferredMenuBarFocusWork != nil ? pendingDeferredMenuBarClick?.pid : nil }
    func focusedManagedWindow(for pid: pid_t) -> WindowID? {
        guard let entry = apps[pid], let focused = readFocusedWindowElement(pid, entry.element) else { return nil }
        if let id = entry.windows[AXElementKey(element: focused)] { return id }
        if let raw = readWindowID(focused, pid) {
            let wid = WindowID(raw)
            if elements[wid] != nil { return wid }
        }
        return nil
    }

    func describe(_ id: WindowID) -> TrackedWindow? {
        guard let el = elements[id], let pid = el.pid, let entry = apps[pid], let snap = el.snapshot(), let frame = snap.frame else { return nil }
        return TrackedWindow(id: id, pid: pid, bundleID: entry.app.bundleIdentifier, element: el, frame: frame,
                             isMinimized: snap.isMinimized, isAppHidden: entry.app.isHidden, title: snap.title, isResizable: el.isResizable)
    }

    func reportFrontmostFocus() {
        if let pid = frontmostPID() { reportFocus(of: pid) }
        else { delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil) }
    }

    func collectClosedWindows() {
        lastClosedSweep = .now; guard !elements.isEmpty else { return }; defer { scheduleNextSweep() }
        var ids = elements.keys.map { UnsafeRawPointer(bitPattern: UInt($0.rawValue)) }
        guard let list = CFArrayCreate(nil, &ids, ids.count, nil), let info = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] else { return }
        let alive = Set(info.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        for (id, el) in elements where !alive.contains(id.rawValue) && el.isGone {
            elements[id] = nil; titleNotificationObserved.remove(id)
            for entry in apps.values { if let k = entry.windows.first(where: { $0.value == id })?.key { entry.windows[k] = nil } }
            lastActivity = .now; delegate?.trackerWindowDestroyed(id)
        }
    }

    private func scheduleNextSweep() {
        sweepTimer?.invalidate(); sweepTimer = nil; guard !elements.isEmpty else { return }
        let active = lastActivity.duration(to: .now) < .seconds(15)
        let sweep = Timer(timeInterval: active ? 8 : 30, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.collectClosedWindows() } }
        sweep.tolerance = active ? 2 : 10; RunLoop.main.add(sweep, forMode: .common); sweepTimer = sweep
    }

    private func shouldTrack(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.processIdentifier != ownPID && !app.isTerminated
    }

    private func attach(_ app: NSRunningApplication, attempt: Int) {
        guard shouldTrack(app) else { return }
        let found = attachNow(app); if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        if found.isEmpty, attempt < 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + [0.25, 0.6, 1.2, 2.5][attempt]) { [weak self] in self?.attach(app, attempt: attempt + 1) }
        }
    }

    @discardableResult private func attachNow(_ app: NSRunningApplication) -> [TrackedWindow] {
        let pid = app.processIdentifier, entry = apps[pid] ?? { let e = AppEntry(app: app); apps[pid] = e; return e }()
        if entry.observer == nil { installObserver(entry) }
        return entry.element.elements(kAXWindowsAttribute).compactMap { register($0, in: entry) }
    }

    private func detach(_ pid: pid_t) {
        guard let entry = apps.removeValue(forKey: pid) else { return }
        removeObserver(entry)
        for id in entry.windows.values { elements[id] = nil; titleNotificationObserved.remove(id); delegate?.trackerWindowDestroyed(id) }
    }

    func shouldManageWindow(id: CGWindowID) -> Bool { windowLayer(id).map { $0 == 0 } ?? true }

    private func register(_ element: AXUIElement, in entry: AppEntry, snapshot: AXUIElement.WindowSnapshot? = nil) -> TrackedWindow? {
        let key = AXElementKey(element: element); guard entry.windows[key] == nil else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.75)
        guard let snap = snapshot ?? element.snapshot(), snap.isManageableWindow,
              let raw = WindowIdentity.windowID(of: element, pid: entry.app.processIdentifier),
              shouldManageWindow(id: raw),
              let frame = snap.frame else { return nil }
        let id = WindowID(raw); guard elements[id] == nil else { return nil }
        entry.windows[key] = id; elements[id] = element; lastActivity = .now
        if sweepTimer == nil { scheduleNextSweep() }
        if let obs = entry.observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            AXObserverAddNotification(obs, element, kAXUIElementDestroyedNotification as CFString, refcon)
            observeTitleNotification(observer: obs, element: element, id: id, refcon: refcon)
        }
        return TrackedWindow(id: id, pid: entry.app.processIdentifier, bundleID: entry.app.bundleIdentifier, element: element, frame: frame,
                             isMinimized: snap.isMinimized, isAppHidden: entry.app.isHidden, title: snap.title, isResizable: element.isResizable)
    }

    private static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowMovedNotification,
        kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    private func installObserver(_ entry: AppEntry) {
        var created: AXObserver?
        guard AXObserverCreate(entry.app.processIdentifier, trackerCallback, &created) == .success, let obs = created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.appNotifications {
            if AXObserverAddNotification(obs, entry.element, name as CFString, refcon) == .cannotComplete { retryObserver(of: entry); return }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes); entry.observer = obs
        for (key, id) in entry.windows {
            AXObserverAddNotification(obs, key.element, kAXUIElementDestroyedNotification as CFString, refcon)
            observeTitleNotification(observer: obs, element: key.element, id: id, refcon: refcon)
        }
    }

    private func observeTitleNotification(observer: AXObserver, element: AXUIElement, id: WindowID, refcon: UnsafeMutableRawPointer?) {
        let err = AXObserverAddNotification(observer, element, kAXTitleChangedNotification as CFString, refcon)
        if err == .success || err == .notificationAlreadyRegistered { titleNotificationObserved.insert(id) } else { titleNotificationObserved.remove(id) }
    }

    private func retryObserver(of entry: AppEntry) {
        let delays: [TimeInterval] = [0.5, 1, 2, 4, 8]; guard entry.observerAttempts < delays.count else { return }
        let delay = delays[entry.observerAttempts]; entry.observerAttempts += 1; let pid = entry.app.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let entry = self.apps[pid], entry.observer == nil else { return }
                let found = self.attachNow(entry.app); if !found.isEmpty { self.delegate?.trackerDidDiscover(found, atLaunch: false) }
            }
        }
    }

    private func removeObserver(_ entry: AppEntry) {
        if let obs = entry.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes); entry.observer = nil }
    }

    fileprivate func handle(_ notification: String, element: AXUIElement) {
        guard let pid = element.pid, let entry = apps[pid] else { return }
        let key = AXElementKey(element: element); lastActivity = .now
        switch notification {
        case kAXWindowCreatedNotification:
            if let w = register(element, in: entry) {
                reportCreatedWindow(w, in: entry)
            } else if entry.windows[key] == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, let entry = self.apps[pid], let w = self.register(element, in: entry) else { return }
                    self.reportCreatedWindow(w, in: entry)
                }
            }
        case kAXUIElementDestroyedNotification:
            if let id = entry.windows.removeValue(forKey: key) { elements[id] = nil; titleNotificationObserved.remove(id); delegate?.trackerWindowDestroyed(id) }
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            if frontmostPID() == pid { reportFocus(of: pid) }
        case kAXWindowMovedNotification, kAXWindowResizedNotification: if let id = entry.windows[key] { delegate?.trackerWindowFrameChanged(id) }
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            if let id = entry.windows[key] { delegate?.trackerWindowMinimized(id, minimized: notification == kAXWindowMiniaturizedNotification) }
        case kAXTitleChangedNotification: if let id = entry.windows[key] { delegate?.trackerWindowTitleChanged(id) }
        default: break
        }
    }

    private func activated(_ app: NSRunningApplication) {
        lastActivity = .now
        if shouldTrack(app) { let found = attachNow(app); if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) } }
        if lastClosedSweep.duration(to: .now) >= .seconds(3) { collectClosedWindows() }
        reportFocus(of: app.processIdentifier)
    }

    private func isFreshMenuBarClick() -> Bool {
        guard isRecentMenuBarClick() else {
            consumedMenuBarClick = nil
            return false
        }
        if let consumed = consumedMenuBarClick {
            if let currentID = menuBarClickID(), let consumedID = consumed.id, currentID != consumedID {
                consumedMenuBarClick = nil
                return true
            }
            return false
        }
        return true
    }

    private func beginMenuBarPopupSession(for pid: pid_t, from candidates: [ScreenWindows.MenuBarPopupCandidate], allowMenuBarDefer: Bool) -> Bool {
        let deferred = !allowMenuBarDefer ? pendingDeferredMenuBarClick : nil
        let clickID = deferred?.pid == pid ? deferred?.clickID : menuBarClickID()
        let clickPoint = deferred?.pid == pid ? deferred?.clickPoint : recentMenuBarClickPoint()
        let preClickIDs = deferred?.pid == pid ? (deferred?.preClickIDs ?? []) : preClickMenuBarPopupIDs()
        let selected = ScreenWindows.selectActiveMenuBarPopups(
            from: candidates,
            clickPoint: clickPoint,
            excluding: preClickIDs
        )
        guard !selected.isEmpty else { return false }
        activeMenuBarPopup = ActiveMenuBarPopup(pid: pid, windowIDs: Set(selected.compactMap(\.id)), clickID: clickID)
        return true
    }

    private func isActiveMenuBarPopupStillVisible(for pid: pid_t, in candidates: [ScreenWindows.MenuBarPopupCandidate]) -> Bool {
        guard var session = activeMenuBarPopup, session.pid == pid else { return false }
        if session.windowIDs.isEmpty {
            if candidates.isEmpty {
                activeMenuBarPopup = nil
                return false
            }
            return true
        }
        let remaining: Set<CGWindowID>
        if session.requiresOnScreenCheck {
            remaining = session.windowIDs.filter { isWindowOnScreen($0) }
        } else {
            remaining = session.windowIDs.intersection(Set(candidates.compactMap(\.id)))
        }
        guard !remaining.isEmpty else {
            activeMenuBarPopup = nil
            return false
        }
        session.windowIDs = remaining
        activeMenuBarPopup = session
        return true
    }

    private func transitionMenuBarPopupSessionIfNeeded(for pid: pid_t, in candidates: [ScreenWindows.MenuBarPopupCandidate]) {
        guard let session = activeMenuBarPopup,
              session.pid == pid,
              isFreshMenuBarClick(),
              let currentClickID = menuBarClickID(),
              currentClickID != session.clickID
        else { return }
        let excluded = preClickMenuBarPopupIDs().union(session.windowIDs)
        let selected = ScreenWindows.selectActiveMenuBarPopups(
            from: candidates,
            clickPoint: recentMenuBarClickPoint(),
            excluding: excluded
        )
        guard !selected.isEmpty else { return }
        activeMenuBarPopup = ActiveMenuBarPopup(
            pid: pid,
            windowIDs: Set(selected.compactMap(\.id)),
            clickID: currentClickID
        )
    }

    private func schedulePopupCloseRecheck(for pid: pid_t, source: WindowFocusSource, generation: UInt64, attempt: Int) {
        popupCloseRecheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.popupCloseRecheckWork = nil
                guard self.focusGeneration == generation,
                      self.frontmostPID() == pid,
                      let session = self.activeMenuBarPopup,
                      session.pid == pid,
                      session.requiresOnScreenCheck else { return }
                let stillOnScreen = !session.windowIDs.isEmpty && session.windowIDs.contains(where: { self.isWindowOnScreen($0) })
                if !stillOnScreen {
                    self.activeMenuBarPopup = nil
                    if self.isRecentMenuBarClick() {
                        self.consumedMenuBarClick = ConsumedMenuBarClick(id: self.menuBarClickID() ?? session.clickID)
                    }
                    self.reportFocus(of: pid, allowMenuBarDefer: false)
                    return
                }
                if attempt + 1 < self.popupCloseRecheckMaxAttempts {
                    self.schedulePopupCloseRecheck(for: pid, source: source, generation: generation, attempt: attempt + 1)
                } else if source == .focusedWindow, !self.isFreshMenuBarClick() {
                    self.activeMenuBarPopup = nil
                    self.reportFocus(of: pid, allowMenuBarDefer: false)
                }
            }
        }
        popupCloseRecheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + popupCloseRecheckInterval, execute: work)
    }

    func dispatchManagedWindowFocus(_ id: WindowID, pid: pid_t, source: WindowFocusSource = .focusedWindow,
                                    allowMenuBarDefer: Bool, onDeferredCheck: @escaping @MainActor () -> Void) {
        focusGeneration &+= 1
        let gen = focusGeneration
        popupCloseRecheckWork?.cancel(); popupCloseRecheckWork = nil
        if allowMenuBarDefer {
            deferredMenuBarFocusWork?.cancel(); deferredMenuBarFocusWork = nil
            pendingDeferredMenuBarClick = nil
        }
        if activeMenuBarPopup?.pid != pid { activeMenuBarPopup = nil }
        if let session = activeMenuBarPopup,
           session.pid == pid,
           session.requiresOnScreenCheck,
           source == .focusedWindow,
           !isFreshMenuBarClick() {
            activeMenuBarPopup = nil
        }
        let needsMenuBarCheck = activeMenuBarPopup != nil || isFreshMenuBarClick() || !allowMenuBarDefer
        let candidates = needsMenuBarCheck ? onScreenMenuBarPopups(pid) : []
        let endedSession = activeMenuBarPopup?.pid == pid ? activeMenuBarPopup : nil
        if isActiveMenuBarPopupStillVisible(for: pid, in: candidates) {
            transitionMenuBarPopupSessionIfNeeded(for: pid, in: candidates)
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: pid)
            // AXMainWindow can temporarily replace AXFocusedWindow during the fade.
            // It can confirm a disappearance, but cannot override a still-visible popup.
            if let session = activeMenuBarPopup, session.pid == pid, session.requiresOnScreenCheck {
                schedulePopupCloseRecheck(for: pid, source: source, generation: gen, attempt: 0)
            }
            return
        }
        if let endedSession, isRecentMenuBarClick() {
            consumedMenuBarClick = ConsumedMenuBarClick(id: endedSession.clickID)
        }
        let fromMenuBarClick = (!allowMenuBarDefer && endedSession == nil) || isFreshMenuBarClick()
        if fromMenuBarClick {
            if beginMenuBarPopupSession(for: pid, from: candidates, allowMenuBarDefer: allowMenuBarDefer) {
                delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: pid)
                return
            }
            if allowMenuBarDefer {
                pendingDeferredMenuBarClick = DeferredMenuBarClick(
                    pid: pid,
                    clickID: menuBarClickID(),
                    clickPoint: recentMenuBarClickPoint(),
                    preClickIDs: preClickMenuBarPopupIDs()
                )
                delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: pid)
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.deferredMenuBarFocusWork = nil
                        if self.frontmostPID() == pid { onDeferredCheck() }
                        self.pendingDeferredMenuBarClick = nil
                    }
                }
                deferredMenuBarFocusWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + menuBarActivationGraceDelay, execute: work)
                return
            }
        }
        delegate?.trackerWindowFocused(id, source: source)
    }

    func reportFocus(of pid: pid_t, allowMenuBarDefer: Bool = true, retryAttempt: Int = 0) {
        focusGeneration &+= 1
        deferredMenuBarFocusWork?.cancel(); deferredMenuBarFocusWork = nil
        pendingFocusRetryWork?.cancel(); pendingFocusRetryWork = nil
        popupCloseRecheckWork?.cancel(); popupCloseRecheckWork = nil
        if allowMenuBarDefer { pendingDeferredMenuBarClick = nil }
        if activeMenuBarPopup?.pid != pid { activeMenuBarPopup = nil }
        if apps[pid] == nil, let app = NSRunningApplication(processIdentifier: pid), shouldTrack(app) {
            let found = attachNow(app); if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        }
        let entry = apps[pid]
        let focusedWindow = entry.flatMap { readFocusedWindowElement(pid, $0.element) }
        let mainWindow = focusedWindow == nil ? entry.flatMap { readMainWindowElement($0.element) } : nil
        let fallback = mainWindow.flatMap { main -> AXUIElement? in
            let id = entry?.windows[AXElementKey(element: main)]
            return allowsMainWindowFallback(pid, id) ? main : nil
        }
        guard let entry, let focused = focusedWindow ?? fallback else {
            // A transient main window during Dock restoration neither confirms a new
            // target nor invalidates the last focus notification. Retry the AX read.
            if mainWindow == nil {
                activeMenuBarPopup = nil
                if retryAttempt == 0 { delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil) }
            }
            if let entry, !entry.windows.isEmpty, frontmostPID() == pid, retryAttempt < 2 {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.pendingFocusRetryWork = nil
                        if self.frontmostPID() == pid {
                            self.reportFocus(of: pid, allowMenuBarDefer: allowMenuBarDefer, retryAttempt: retryAttempt + 1)
                        }
                    }
                }
                pendingFocusRetryWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + focusRetryDelay, execute: work)
            }
            return
        }
        let source: WindowFocusSource = focusedWindow == nil ? .mainWindow : .focusedWindow
        if let id = entry.windows[AXElementKey(element: focused)] {
            dispatchManagedWindowFocus(id, pid: pid, source: source, allowMenuBarDefer: allowMenuBarDefer) { [weak self] in
                self?.reportFocus(of: pid, allowMenuBarDefer: false)
            }
            return
        }
        AXUIElementSetMessagingTimeout(focused, 0.75); let snap = readWindowSnapshot(focused)
        if let w = register(focused, in: entry, snapshot: snap) {
            delegate?.trackerWindowCreated(w)
            delegate?.trackerWindowFocused(w.id, source: source)
        } else if let snap, snap.role == kAXWindowRole || snap.role == "AXPopover", !snap.isFullScreen {
            if !allowMenuBarDefer || isFreshMenuBarClick() {
                let candidates = onScreenMenuBarPopups(pid)
                let deferred = !allowMenuBarDefer ? pendingDeferredMenuBarClick : nil
                let clickID = deferred?.pid == pid ? deferred?.clickID : menuBarClickID()
                let clickPoint = deferred?.pid == pid ? deferred?.clickPoint : recentMenuBarClickPoint()
                let preClickIDs = deferred?.pid == pid ? (deferred?.preClickIDs ?? []) : preClickMenuBarPopupIDs()
                let focusedWID = readWindowID(focused, pid)
                if let focusedID = focusedWID, candidates.contains(where: { $0.id == focusedID }) {
                    activeMenuBarPopup = ActiveMenuBarPopup(pid: pid, windowIDs: [focusedID], clickID: clickID)
                } else if let focusedID = focusedWID, !preClickIDs.contains(focusedID) {
                    let qualifies: Bool
                    if snap.role == "AXPopover" {
                        if let f = snap.frame {
                            qualifies = isMenuBarPopupFrame(f) && (clickPoint.map { Self.isHorizontallyAligned(f, with: $0) } ?? true)
                        } else {
                            qualifies = true
                        }
                    } else {
                        let subroleAllowed = snap.subrole.map { !Self.nonPopupWindowSubroles.contains($0) } ?? true
                        if subroleAllowed, let f = snap.frame, isMenuBarPopupFrame(f), let clickPoint {
                            qualifies = Self.isHorizontallyAligned(f, with: clickPoint)
                        } else {
                            qualifies = false
                        }
                    }
                    if qualifies {
                        activeMenuBarPopup = ActiveMenuBarPopup(pid: pid, windowIDs: [focusedID], clickID: clickID, requiresOnScreenCheck: true)
                    } else {
                        _ = beginMenuBarPopupSession(for: pid, from: candidates, allowMenuBarDefer: allowMenuBarDefer)
                    }
                } else {
                    _ = beginMenuBarPopupSession(for: pid, from: candidates, allowMenuBarDefer: allowMenuBarDefer)
                }
            }
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: pid)
        } else {
            activeMenuBarPopup = nil
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        }
    }

    private func reportCreatedWindow(_ window: TrackedWindow, in entry: AppEntry) {
        delegate?.trackerWindowCreated(window)
        let pid = entry.app.processIdentifier
        guard frontmostPID() == pid else { return }
        let focused = readFocusedWindowElement(pid, entry.element)
        guard let element = focused ?? (allowsMainWindowFallback(pid, window.id) ? readMainWindowElement(entry.element) : nil),
              entry.windows[AXElementKey(element: element)] == window.id || WindowIdentity.windowID(of: element, pid: pid) == window.id.rawValue else { return }
        delegate?.trackerWindowFocused(window.id, source: focused == nil ? .mainWindow : .focusedWindow)
    }
}

private func trackerCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue(), name = notification as String
    nonisolated(unsafe) let el = element
    MainActor.assumeIsolated { tracker.handle(name, element: el) }
}
