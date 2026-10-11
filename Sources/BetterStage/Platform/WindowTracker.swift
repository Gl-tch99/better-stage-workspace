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
    /// The frontmost app has no manageable focused window (desktop, dialogs only, ...).
    func trackerFocusLeftManagedWindows()
}

/// Follows applications and their standard windows through NSWorkspace and AXObserver.
@MainActor
final class WindowTracker {
    weak var delegate: WindowTrackerDelegate?

    private final class AppEntry {
        let app: NSRunningApplication
        let element: AXUIElement
        var observer: AXObserver?
        var windows: [AXElementKey: WindowID] = [:]
        init(app: NSRunningApplication) {
            self.app = app
            element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.75)
        }
    }

    private var apps: [pid_t: AppEntry] = [:]
    private var elements: [WindowID: AXUIElement] = [:]
    private var tokens: [NSObjectProtocol] = []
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
            MainActor.assumeIsolated { self?.reportFocus(of: app.processIdentifier) }
        })

        var discovered: [TrackedWindow] = []
        for app in NSWorkspace.shared.runningApplications where shouldTrack(app) {
            discovered += attachNow(app)
        }
        delegate?.trackerDidDiscover(discovered, atLaunch: true)
        if let front = NSWorkspace.shared.frontmostApplication { reportFocus(of: front.processIdentifier) }
    }

    func stop() {
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        tokens.removeAll()
        for entry in apps.values { removeObserver(entry) }
        apps.removeAll()
        elements.removeAll()
    }

    func element(for id: WindowID) -> AXUIElement? { elements[id] }

    func appElement(for pid: pid_t) -> AXUIElement? { apps[pid]?.element }

    func application(for pid: pid_t) -> NSRunningApplication? { apps[pid]?.app }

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
            installObserver(entry)
        }
        return entry.element.elements(kAXWindowsAttribute).compactMap { register($0, in: entry) }
    }

    private func detach(_ pid: pid_t) {
        guard let entry = apps.removeValue(forKey: pid) else { return }
        removeObserver(entry)
        for id in entry.windows.values {
            elements[id] = nil
            delegate?.trackerWindowDestroyed(id)
        }
    }

    private func register(_ element: AXUIElement, in entry: AppEntry) -> TrackedWindow? {
        let key = AXElementKey(element: element)
        guard entry.windows[key] == nil else { return nil }
        // The timeout is per element reference: without its own, a hung app could block main-thread
        // reads of this window for the 6 s system default instead of the app element's 0.75 s.
        AXUIElementSetMessagingTimeout(element, 0.75)
        guard element.isManageableWindow,
              let raw = WindowIdentity.windowID(of: element, pid: entry.app.processIdentifier),
              let frame = element.frame else { return nil }
        let id = WindowID(raw)
        guard elements[id] == nil else { return nil }
        entry.windows[key] = id
        elements[id] = element
        if let observer = entry.observer {
            AXObserverAddNotification(observer, element, kAXUIElementDestroyedNotification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
        }
        return TrackedWindow(id: id, pid: entry.app.processIdentifier, bundleID: entry.app.bundleIdentifier,
                             element: element, frame: frame, isMinimized: element.isMinimized,
                             title: element.title, isResizable: element.isResizable)
    }

    // MARK: AXObserver

    private static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXWindowMovedNotification,
        kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    private func installObserver(_ entry: AppEntry) {
        var observer: AXObserver?
        guard AXObserverCreate(entry.app.processIdentifier, trackerCallback, &observer) == .success, let observer else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.appNotifications {
            AXObserverAddNotification(observer, entry.element, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        entry.observer = observer
    }

    private func removeObserver(_ entry: AppEntry) {
        guard let observer = entry.observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        entry.observer = nil
    }

    fileprivate func handle(_ notification: String, element: AXUIElement) {
        guard let pid = element.pid, let entry = apps[pid] else { return }
        let key = AXElementKey(element: element)
        switch notification {
        case kAXWindowCreatedNotification:
            if let window = register(element, in: entry) {
                delegate?.trackerWindowCreated(window)
            } else if entry.windows[key] == nil {
                // Some apps set the subrole a moment after creation.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, let entry = self.apps[pid], let window = self.register(element, in: entry) else { return }
                    self.delegate?.trackerWindowCreated(window)
                }
            }
        case kAXUIElementDestroyedNotification:
            guard let id = entry.windows.removeValue(forKey: key) else { return }
            elements[id] = nil
            delegate?.trackerWindowDestroyed(id)
        case kAXFocusedWindowChangedNotification:
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { reportFocus(of: pid) }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let id = entry.windows[key] else { return }
            delegate?.trackerWindowFrameChanged(id)
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            guard let id = entry.windows[key] else { return }
            delegate?.trackerWindowMinimized(id, minimized: notification == kAXWindowMiniaturizedNotification)
        default:
            break
        }
    }

    private func reportFocus(of pid: pid_t) {
        if apps[pid] == nil, let app = NSRunningApplication(processIdentifier: pid), shouldTrack(app) {
            let found = attachNow(app)
            if !found.isEmpty { delegate?.trackerDidDiscover(found, atLaunch: false) }
        }
        guard let entry = apps[pid] else { return }
        guard let focused = entry.element.element(kAXFocusedWindowAttribute) else {
            delegate?.trackerFocusLeftManagedWindows()
            return
        }
        if let id = entry.windows[AXElementKey(element: focused)] {
            delegate?.trackerWindowFocused(id)
        } else if let window = register(focused, in: entry) {
            delegate?.trackerWindowCreated(window)
            delegate?.trackerWindowFocused(window.id)
        } else {
            delegate?.trackerFocusLeftManagedWindows()
        }
    }
}

private func trackerCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                             _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    MainActor.assumeIsolated { tracker.handle(name, element: element) }
}
