import AppKit
import ApplicationServices
import WorkspaceCore

struct TrackedWindow {
    let id: WindowID
    let pid: pid_t
    let bundleID: String?
    let element: AXUIElement
    let frame: CGRect
    let isMinimized: Bool
    /// The owning app is hidden (⌘H).
    let isAppHidden: Bool
    let title: String?
    let isResizable: Bool

    var descriptor: WindowDescriptor {
        WindowDescriptor(id: id, pid: pid, bundleID: bundleID, frame: frame, title: title, isResizable: isResizable)
    }
}

@MainActor
protocol WindowTrackerDelegate: AnyObject {
    func trackerDidDiscover(_ windows: [TrackedWindow], atLaunch: Bool)
    func trackerWindowCreated(_ window: TrackedWindow)
    func trackerWindowDestroyed(_ id: WindowID)
    func trackerWindowFocused(_ id: WindowID)
    /// Cheap notification only; the delegate reads the frame once the window has settled.
    func trackerWindowFrameChanged(_ id: WindowID)
    func trackerWindowMinimized(_ id: WindowID, minimized: Bool)
    /// Cheap notification only; the delegate reads the title asynchronously off the main thread.
    func trackerWindowTitleChanged(_ id: WindowID)
    /// The app was hidden (⌘H) or shown again.
    func trackerApplication(_ pid: pid_t, hidden: Bool)
    /// The frontmost app has no manageable focused window (desktop, dialogs only, ...).
    /// When `dialogOwnerPID` is non-nil, focus is on a non-standard window (dialog, sheet,
    /// inspector) belonging to that tracked app.
    func trackerFocusLeftManagedWindows(dialogOwnerPID: pid_t?)
}

/// Follows applications and their standard windows through NSWorkspace and AXObserver.
@MainActor
final class WindowTracker {
    weak var delegate: WindowTrackerDelegate?

    private final class AppEntry {
        let app: NSRunningApplication
        let element: AXUIElement
        var observer: AXObserver?
        /// Failed attempts to observe the app, which usually is still starting up.
        var observerAttempts = 0
        var windows: [AXElementKey: WindowID] = [:]
        init(app: NSRunningApplication) {
            self.app = app
            element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.75)
        }
    }

    private var apps: [pid_t: AppEntry] = [:]
    private var elements: [WindowID: AXUIElement] = [:]
    /// Windows whose `kAXTitleChangedNotification` observer registration succeeded.
    private var titleNotificationObserved: Set<WindowID> = []
    private var tokens: [NSObjectProtocol] = []
    private var sweepTimer: Timer?
    private var lastActivity = ContinuousClock.now
    private var lastClosedSweep = ContinuousClock.now - .seconds(10)
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        tokens.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.attach(app, attempt: 0) }
        })
        tokens.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.detach(app.processIdentifier) }
        })
        tokens.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.activated(app) }
        })
        for (name, hidden) in [(NSWorkspace.didHideApplicationNotification, true), (NSWorkspace.didUnhideApplicationNotification, false)] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated {
                    guard let self, self.apps[app.processIdentifier] != nil else { return }
                    self.delegate?.trackerApplication(app.processIdentifier, hidden: hidden)
                }
            })
        }
        var discovered: [TrackedWindow] = []
        for app in NSWorkspace.shared.runningApplications where shouldTrack(app) {
            discovered += attachNow(app)
        }
        delegate?.trackerDidDiscover(discovered, atLaunch: true)
        reportFrontmostFocus()
        scheduleNextSweep()
    }

    func stop() {
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        tokens.removeAll()
        sweepTimer?.invalidate()
        sweepTimer = nil
        for entry in apps.values { removeObserver(entry) }
        apps.removeAll()
        elements.removeAll()
        titleNotificationObserved.removeAll()
    }

    func element(for id: WindowID) -> AXUIElement? { elements[id] }

    func observesTitleNotifications(for id: WindowID) -> Bool {
        titleNotificationObserved.contains(id)
    }

    func registerElementForTesting(_ element: AXUIElement, id: WindowID, observesTitle: Bool = true) {
        elements[id] = element
        if observesTitle {
            titleNotificationObserved.insert(id)
        } else {
            titleNotificationObserved.remove(id)
        }
    }

    /// Every window followed, including those on displays that are not managed.
    var windowIDs: [WindowID] { Array(elements.keys) }

    /// A fresh description of a followed window, e.g. once it moves onto the managed display.
    func describe(_ id: WindowID) -> TrackedWindow? {
        guard let element = elements[id], let pid = element.pid, let entry = apps[pid],
              let snap = element.snapshot(), let frame = snap.frame else { return nil }
        return TrackedWindow(id: id, pid: entry.app.processIdentifier, bundleID: entry.app.bundleIdentifier,
                             element: element, frame: frame, isMinimized: snap.isMinimized,
                             isAppHidden: entry.app.isHidden, title: snap.title, isResizable: element.isResizable)
    }

    /// Reports the frontmost app's focused window again, e.g. after a window became managed.
    func reportFrontmostFocus() {
        if let front = NSWorkspace.shared.frontmostApplication { reportFocus(of: front.processIdentifier) }
        else { delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil) }
    }

    func appElement(for pid: pid_t) -> AXUIElement? { apps[pid]?.element }

    func application(for pid: pid_t) -> NSRunningApplication? { apps[pid]?.app }

    /// Drops windows the window server no longer has. Destroyed notifications do go missing
    /// (AeroSpace sees the same, e.g. for windows closed in the background), and a dead window
    /// would keep its BSP cell.
    func collectClosedWindows() {
        lastClosedSweep = .now
        guard !elements.isEmpty else { return }
        defer { scheduleNextSweep() }
        // Asks the window server about our windows only, on or off screen; closed ones are missing.
        var ids = elements.keys.map { UnsafeRawPointer(bitPattern: UInt($0.rawValue)) }
        guard let list = CFArrayCreate(nil, &ids, ids.count, nil),
              let info = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] else { return }
        let alive = Set(info.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        for (id, element) in elements where !alive.contains(id.rawValue) && element.isGone {
            elements[id] = nil
            titleNotificationObserved.remove(id)
            for entry in apps.values {
                if let key = entry.windows.first(where: { $0.value == id })?.key { entry.windows[key] = nil }
            }
            noteActivity()
            delegate?.trackerWindowDestroyed(id)
        }
    }

    private func noteActivity() {
        lastActivity = .now
    }

    /// Schedules the next background closed-window sweep: 8s while active, 30s when idle, 0 when empty.
    private func scheduleNextSweep() {
        sweepTimer?.invalidate()
        sweepTimer = nil
        guard !elements.isEmpty else { return }
        let activeRecently = lastActivity.duration(to: .now) < .seconds(15)
        let interval: TimeInterval = activeRecently ? 8 : 30
        let sweep = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.collectClosedWindows() }
        }
        sweep.tolerance = activeRecently ? 2 : 10
        RunLoop.main.add(sweep, forMode: .common)
        sweepTimer = sweep
    }

    // MARK: Applications

    private func shouldTrack(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.processIdentifier != ownPID && !app.isTerminated
    }

    /// Freshly launched apps often expose no AX windows yet; retry a few times.
    private func attach(_ app: NSRunningApplication, attempt: Int) {
        guard shouldTrack(app) else { return }
        let found = attachNow(app)
        if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        if found.isEmpty, attempt < 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + [0.25, 0.6, 1.2, 2.5][attempt]) { [weak self] in
                self?.attach(app, attempt: attempt + 1)
            }
        }
    }

    @discardableResult
    private func attachNow(_ app: NSRunningApplication) -> [TrackedWindow] {
        let pid = app.processIdentifier
        let entry: AppEntry
        if let existing = apps[pid] {
            entry = existing
        } else {
            entry = AppEntry(app: app)
            apps[pid] = entry
        }
        if entry.observer == nil { installObserver(entry) }
        return entry.element.elements(kAXWindowsAttribute).compactMap { register($0, in: entry) }
    }

    private func detach(_ pid: pid_t) {
        guard let entry = apps.removeValue(forKey: pid) else { return }
        removeObserver(entry)
        for id in entry.windows.values {
            elements[id] = nil
            titleNotificationObserved.remove(id)
            delegate?.trackerWindowDestroyed(id)
        }
    }

    private func register(_ element: AXUIElement, in entry: AppEntry,
                          snapshot: AXUIElement.WindowSnapshot? = nil) -> TrackedWindow? {
        let key = AXElementKey(element: element)
        guard entry.windows[key] == nil else { return nil }
        // The timeout is per element reference: without its own, a hung app could block main-thread
        // reads of this window for the 6 s system default instead of the app element's 0.75 s.
        AXUIElementSetMessagingTimeout(element, 0.75)
        guard let snap = snapshot ?? element.snapshot(), snap.isManageableWindow,
              let raw = WindowIdentity.windowID(of: element, pid: entry.app.processIdentifier),
              let frame = snap.frame else { return nil }
        let id = WindowID(raw)
        guard elements[id] == nil else { return nil }
        entry.windows[key] = id
        elements[id] = element
        noteActivity()
        if sweepTimer == nil { scheduleNextSweep() }
        if let observer = entry.observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            AXObserverAddNotification(observer, element, kAXUIElementDestroyedNotification as CFString, refcon)
            observeTitleNotification(observer: observer, element: element, id: id, refcon: refcon)
        }
        return TrackedWindow(id: id, pid: entry.app.processIdentifier, bundleID: entry.app.bundleIdentifier,
                             element: element, frame: frame, isMinimized: snap.isMinimized,
                             isAppHidden: entry.app.isHidden, title: snap.title, isResizable: element.isResizable)
    }

    // MARK: AXObserver

    private static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXWindowMovedNotification,
        kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    /// Without notifications an app's windows are never followed, so an app that cannot be
    /// observed yet (usually one still starting up) is asked again a little later.
    private func installObserver(_ entry: AppEntry) {
        var created: AXObserver?
        guard AXObserverCreate(entry.app.processIdentifier, trackerCallback, &created) == .success,
              let observer = created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.appNotifications {
            if AXObserverAddNotification(observer, entry.element, name as CFString, refcon) == .cannotComplete {
                retryObserver(of: entry)
                return
            }
        }
        // Common modes: notifications keep coming while a menu or a drag tracks events.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        entry.observer = observer
        // Windows registered before still need their destroyed and title-changed notifications.
        for (key, id) in entry.windows {
            AXObserverAddNotification(observer, key.element, kAXUIElementDestroyedNotification as CFString, refcon)
            observeTitleNotification(observer: observer, element: key.element, id: id, refcon: refcon)
        }
    }

    private func observeTitleNotification(observer: AXObserver, element: AXUIElement, id: WindowID,
                                          refcon: UnsafeMutableRawPointer?) {
        let error = AXObserverAddNotification(observer, element, kAXTitleChangedNotification as CFString, refcon)
        if error == .success || error == .notificationAlreadyRegistered {
            titleNotificationObserved.insert(id)
        } else {
            titleNotificationObserved.remove(id)
        }
    }

    private func retryObserver(of entry: AppEntry) {
        let delays: [TimeInterval] = [0.5, 1, 2, 4, 8]
        guard entry.observerAttempts < delays.count else { return }
        let delay = delays[entry.observerAttempts]
        entry.observerAttempts += 1
        let pid = entry.app.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let entry = self.apps[pid], entry.observer == nil else { return }
                // Also picks up windows opened while nobody listened.
                let found = self.attachNow(entry.app)
                if !found.isEmpty { self.delegate?.trackerDidDiscover(found, atLaunch: false) }
            }
        }
    }

    private func removeObserver(_ entry: AppEntry) {
        guard let observer = entry.observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        entry.observer = nil
    }

    fileprivate func handle(_ notification: String, element: AXUIElement) {
        guard let pid = element.pid, let entry = apps[pid] else { return }
        let key = AXElementKey(element: element)
        noteActivity()
        switch notification {
        case kAXWindowCreatedNotification:
            if let window = register(element, in: entry) {
                delegate?.trackerWindowCreated(window)
                if isFocused(window.id, in: entry) {
                    delegate?.trackerWindowFocused(window.id)
                }
            } else if entry.windows[key] == nil {
                // Some apps set the subrole a moment after creation.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, let entry = self.apps[pid], let window = self.register(element, in: entry) else { return }
                    self.delegate?.trackerWindowCreated(window)
                    if self.isFocused(window.id, in: entry) {
                        self.delegate?.trackerWindowFocused(window.id)
                    }
                }
            }
        case kAXUIElementDestroyedNotification:
            guard let id = entry.windows.removeValue(forKey: key) else { return }
            elements[id] = nil
            titleNotificationObserved.remove(id)
            delegate?.trackerWindowDestroyed(id)
        case kAXFocusedWindowChangedNotification:
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { reportFocus(of: pid) }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let id = entry.windows[key] else { return }
            delegate?.trackerWindowFrameChanged(id)
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            guard let id = entry.windows[key] else { return }
            delegate?.trackerWindowMinimized(id, minimized: notification == kAXWindowMiniaturizedNotification)
        case kAXTitleChangedNotification:
            guard let id = entry.windows[key] else { return }
            delegate?.trackerWindowTitleChanged(id)
        default:
            break
        }
    }

    /// Activation is also when windows whose creation notification never came are picked up.
    private func activated(_ app: NSRunningApplication) {
        noteActivity()
        if shouldTrack(app) {
            let found = attachNow(app)
            if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        }
        if lastClosedSweep.duration(to: .now) >= .seconds(3) {
            collectClosedWindows()
        }
        reportFocus(of: app.processIdentifier)
    }

    private func reportFocus(of pid: pid_t) {
        if apps[pid] == nil, let app = NSRunningApplication(processIdentifier: pid), shouldTrack(app) {
            let found = attachNow(app)
            if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        }
        guard let entry = apps[pid], let focused = entry.element.element(kAXFocusedWindowAttribute) else {
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
            return
        }
        if let id = entry.windows[AXElementKey(element: focused)] {
            delegate?.trackerWindowFocused(id)
            return
        }
        AXUIElementSetMessagingTimeout(focused, 0.75)
        let snap = focused.snapshot()
        if let window = register(focused, in: entry, snapshot: snap) {
            delegate?.trackerWindowCreated(window)
            delegate?.trackerWindowFocused(window.id)
        } else if let snap, snap.role == kAXWindowRole, !snap.isFullScreen {
            // A dialog, sheet, or inspector belonging to this tracked app keeps it bright.
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: pid)
        } else {
            delegate?.trackerFocusLeftManagedWindows(dialogOwnerPID: nil)
        }
    }

    private func isFocused(_ id: WindowID, in entry: AppEntry) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == entry.app.processIdentifier,
              let focused = entry.element.element(kAXFocusedWindowAttribute) else { return false }
        if entry.windows[AXElementKey(element: focused)] == id { return true }
        return WindowIdentity.windowID(of: focused, pid: entry.app.processIdentifier) == id.rawValue
    }
}

private func trackerCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                             _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    MainActor.assumeIsolated { tracker.handle(name, element: element) }
}
