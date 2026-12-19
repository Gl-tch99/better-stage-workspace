import AppKit
@preconcurrency import ApplicationServices

enum SystemClickTarget: Equatable, Sendable {
    case dockApp(pid: pid_t, bundleID: String?)
    case dockMinimizedWindow(title: String?)
    case menuBarExtra(rawPID: pid_t, bundleID: String?)
}

enum SystemClickResolver {
    enum Kind: Sendable { case dock, menuBar }

    private static let queue = DispatchQueue(label: "dev.betterstage.system-click", qos: .userInteractive)

    static func resolve(
        at axPoint: CGPoint,
        kind: Kind,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        completion: @escaping @Sendable @MainActor (SystemClickTarget?) -> Void
    ) {
        queue.async {
            let target = resolveSync(at: axPoint, kind: kind, ownPID: ownPID)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(target) }
            }
        }
    }

    static func resolveSync(at axPoint: CGPoint, kind: Kind, ownPID: pid_t) -> SystemClickTarget? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.15)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(axPoint.x), Float(axPoint.y), &hit) == .success, let hit else {
            return nil
        }

        switch kind {
        case .dock:
            guard hit.role == "AXDockItem" else { return nil }
            let subrole = hit.subrole
            if subrole == "AXApplicationDockItem" {
                guard hit.bool("AXIsApplicationRunning") == true else { return nil }
                let url = hit.url?.standardizedFileURL
                let title = hit.title
                guard let app = matchRunningRegularApp(url: url, title: title, ownPID: ownPID) else { return nil }
                return .dockApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
            } else if subrole == "AXMinimizedWindowDockItem" {
                return .dockMinimizedWindow(title: hit.title)
            }
            return nil

        case .menuBar:
            guard hit.role == kAXMenuBarItemRole, hit.subrole == "AXMenuExtra",
                  let rawPID = hit.pid, rawPID != ownPID else { return nil }
            let bundleID = NSRunningApplication(processIdentifier: rawPID)?.bundleIdentifier
            return .menuBarExtra(rawPID: rawPID, bundleID: bundleID)
        }
    }

    private static func matchRunningRegularApp(url: URL?, title: String?, ownPID: pid_t) -> NSRunningApplication? {
        let regular = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID
        }
        if let url {
            if let exact = regular.first(where: { $0.bundleURL?.standardizedFileURL == url }) {
                return exact
            }
            if let bundleID = Bundle(url: url)?.bundleIdentifier,
               let byBundle = regular.first(where: { $0.bundleIdentifier == bundleID }) {
                return byBundle
            }
        }
        if let title, !title.isEmpty {
            let matches = regular.filter { $0.localizedName == title }
            if matches.count == 1 { return matches[0] }
        }
        return nil
    }
}
