import AppKit
import ApplicationServices
import CoreGraphics

enum Permissions {
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    @MainActor private static var screenRecordingCache: (granted: Bool, at: Date)?
    @MainActor private static var screenRecordingCheckRunning = false

    /// `hasScreenRecording` about a second old, for paths that run on every UI refresh. The check
    /// blocks for milliseconds, so after the first one it runs off the main thread and a later call
    /// sees its answer.
    @MainActor static var hasScreenRecordingRecently: Bool {
        guard let cached = screenRecordingCache else {
            let granted = hasScreenRecording
            screenRecordingCache = (granted, Date())
            return granted
        }
        if Date().timeIntervalSince(cached.at) >= 1, !screenRecordingCheckRunning {
            screenRecordingCheckRunning = true
            DispatchQueue.global(qos: .utility).async {
                let granted = hasScreenRecording
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        screenRecordingCache = (granted, Date())
                        screenRecordingCheckRunning = false
                    }
                }
            }
        }
        return cached.granted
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
