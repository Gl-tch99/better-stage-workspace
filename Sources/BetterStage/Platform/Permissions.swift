import AppKit
import ApplicationServices
import CoreGraphics

enum Permissions {
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    @MainActor private static var screenRecordingCache: (granted: Bool, at: Date)?

    /// `hasScreenRecording` at most a second old, for paths that run on every UI refresh.
    @MainActor static var hasScreenRecordingRecently: Bool {
        let now = Date()
        if let cached = screenRecordingCache, now.timeIntervalSince(cached.at) < 1 { return cached.granted }
        let granted = hasScreenRecording
        screenRecordingCache = (granted, now)
        return granted
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    /// The first version expects the system Stage Manager to be off.
    static var systemStageManagerEnabled: Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}
