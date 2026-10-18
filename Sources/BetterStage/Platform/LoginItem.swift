import Foundation
import ServiceManagement

/// Launch at login through the system's login items (System Settings › General › Login Items).
/// The system owns this state; it is not part of the stored settings.
enum LoginItem {
    /// Only an app bundle can be registered; binaries started with `swift run` cannot.
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    static var isEnabled: Bool { isAvailable && SMAppService.mainApp.status == .enabled }
    /// Registered, but the user still has to allow it in System Settings.
    static var needsApproval: Bool { isAvailable && SMAppService.mainApp.status == .requiresApproval }

    static func enable() throws { try SMAppService.mainApp.register() }
    static func disable() throws { try SMAppService.mainApp.unregister() }
    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
