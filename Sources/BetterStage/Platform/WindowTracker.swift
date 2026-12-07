import AppKit
import ApplicationServices
import WorkspaceCore

struct TrackedWindow {
    let id: WindowID, pid: pid_t, bundleID: String?, element: AXUIElement, frame: CGRect, isMinimized: Bool, isAppHidden: Bool, title: String?, isResizable: Bool
    var descriptor: WindowDescriptor { WindowDescriptor(id: id, pid: pid, bundleID: bundleID, frame: frame, title: title, isResizable: isResizable) }
}

@MainActor
protocol WindowTrackerDelegate: AnyObject {
    func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool)
    func trackerWindowCreated(_ window: TrackedWindow)
    func trackerWindowDestroyed(_ id: WindowID)
    func trackerWindowFocused(_ id: WindowID)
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

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, _ body: @escaping @MainActor (NSRunningApplication) -> Void) {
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
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }; tokens.removeAll()
        sweepTimer?.invalidate(); sweepTimer = nil; apps.values.forEach(removeObserver); apps.removeAll(); elements.removeAll(); titleNotificationObserved.removeAll()
    }

    func element(for id: WindowID) -> AXUIElement? { elements[id] }
    func observesTitleNotifications(for id: WindowID) -> Bool { titleNotificationObserved.contains(id) }
    func registerElementForTesting(_ element: AXUIElement, id: WindowID, observesTitle: Bool = true) {
        elements[id] = element; if observesTitle { titleNotificationObserved.insert(id) } else { titleNotificationObserved.remove(id) }
    }
    var windowIDs: [WindowID] { Array(elements.keys) }
    func appElement(for pid: pid_t) -> AXUIElement? { apps[pid]?.element }
    func application(for pid: pid_t) -> NSRunningApplication? { apps[pid]?.app }

    func describe(_ id: WindowID) -> TrackedWindow? {
        guard let el = elements[id], let pid = el.pid, let entry = apps[pid], let snap = el.snapshot(), let frame = snap.frame else { return nil }
        return TrackedWindow(id: id, pid: pid, bundleID: entry.app.bundleIdentifier, element: el, frame: frame,
                             isMinimized: snap.isMinimized, isAppHidden: entry.app.isHidden, title: snap.title, isResizable: el.isResizable)
    }

    func reportFrontmostFocus() {
        if let front = NSWorkspace.shared.frontmostApplication { reportFocus(of: front.processIdentifier) }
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

    private func register(_ element: AXUIElement, in entry: AppEntry, snapshot: AXUIElement.WindowSnapshot? = nil) -> TrackedWindow? {
        let key = AXElementKey(element: element); guard entry.windows[key] == nil else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.75)
        guard let snap = snapshot ?? element.snapshot(), snap.isManageableWindow,
              let raw = WindowIdentity.windowID(of: element, pid: entry.app.processIdentifier), let frame = snap.frame else { return nil }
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
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXWindowMovedNotification,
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
                delegate?.trackerWindowCreated(w); if isFocused(w.id, in: entry) { delegate?.trackerWindowFocused(w.id) }
            } else if entry.windows[key] == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, let entry = self.apps[pid], let w = self.register(element, in: entry) else { return }
                    self.delegate?.trackerWindowCreated(w); if self.isFocused(w.id, in: entry) { self.delegate?.trackerWindowFocused(w.id) }
                }
            }
        case kAXUIElementDestroyedNotification:
            if let id = entry.windows.removeValue(forKey: key) { elements[id] = nil; titleNotificationObserved.remove(id); delegate?.trackerWindowDestroyed(id) }
        case kAXFocusedWindowChangedNotification: if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { reportFocus(of: pid) }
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

    private func reportFocus(of pid: pid_t) {
        if apps[pid] == nil, let app = NSRunningApplication(processIdentifier: pid), shouldTrack(app) {
            let found = attachNow(app); if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        }
        guard let entry = apps[pid], let focused = entry.element.element(kAXFocusedWindowAttribute) else {
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil); return
        }
        if let id = entry.windows[AXElementKey(element: focused)] { delegate?.trackerWindowFocused(id); return }
        AXUIElementSetMessagingTimeout(focused, 0.75); let snap = focused.snapshot()
        if let w = register(focused, in: entry, snapshot: snap) { delegate?.trackerWindowCreated(w); delegate?.trackerWindowFocused(w.id) }
        else if let snap, snap.role == kAXWindowRole, !snap.isFullScreen { delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: pid) }
        else { delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil) }
    }

    private func isFocused(_ id: WindowID, in entry: AppEntry) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == entry.app.processIdentifier,
              let focused = entry.element.element(kAXFocusedWindowAttribute) else { return false }
        return entry.windows[AXElementKey(element: focused)] == id || WindowIdentity.windowID(of: focused, pid: entry.app.processIdentifier) == id.rawValue
    }
}

private func trackerCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue(), name = notification as String
    MainActor.assumeIsolated { tracker.handle(name, element: element) }
}
