import AppKit
import ScreenCaptureKit
import WorkspaceCore

/// One picture of the whole main display, taken just before a switch so the curtain shows
/// exactly what was on screen. Better Stage's own overlays are left out of it.
@MainActor
final class ScreenSnapshot {
    private var content: SCShareableContent?
    private var refreshing = false

    /// Loads the displays and windows to filter; call again after display changes.
    func refresh() {
        guard !refreshing, Permissions.hasScreenRecordingRecently else { return }
        refreshing = true
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refreshing = false
                    if let content { self?.content = content }
                }
            }
        }
    }

    /// Calls back with nil when no picture arrives within `timeout`, so a switch is never held up.
    func capture(display: DisplayID, excluding windowNumbers: [Int], timeout: TimeInterval = 0.2,
                 completion: @escaping (CGImage?) -> Void) {
        guard let content, let scDisplay = content.displays.first(where: { $0.displayID == display }),
              let screen = NSScreen.screen(for: display) else {
            refresh()
            completion(nil)
            return
        }
        let numbers = Set(windowNumbers.map(UInt32.init))
        let excluded = content.windows.filter { numbers.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
        let configuration = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        configuration.width = Int(screen.frame.width * scale)
        configuration.height = Int(screen.frame.height * scale)
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.captureResolution = .best
        var answered = false
        let deliver = { (image: CGImage?) in
            guard !answered else { return }
            answered = true
            completion(image)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { deliver(nil) }
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, _ in
            nonisolated(unsafe) let image = image
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(image) } }
        }
    }
}
