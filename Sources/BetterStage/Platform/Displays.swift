import AppKit
import WorkspaceCore

/// Converts between AppKit screen coordinates (bottom-left origin) and the global
/// Accessibility coordinate space (top-left origin of the primary display).
enum ScreenSpace {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func toCocoa(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func toAX(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}

extension NSScreen {
    var displayID: DisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func screen(for display: DisplayID) -> NSScreen? {
        screens.first { $0.displayID == display }
    }
}

enum Displays {
    /// Every connected display. Only the main one is managed; the others still matter for
    /// parking windows off screen and for telling where a window is.
    static func current() -> [DisplayInfo] {
        let mainID = NSScreen.screens.first?.displayID
        return NSScreen.screens.map { screen in
            DisplayInfo(id: screen.displayID, name: screen.localizedName,
                        frame: ScreenSpace.toAX(screen.frame),
                        visibleFrame: ScreenSpace.toAX(screen.visibleFrame),
                        isMain: screen.displayID == mainID)
        }
    }
}

extension CGRect {
    /// AX reports integral points, apps may round sizes; treat sub-2pt differences as equal.
    func isAlmostEqual(to other: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

/// Windows on screen in the current Space, front to back.
enum ScreenWindows {
    static func onScreen() -> [ScreenWindow] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return ScreenWindow(id: id, layer: layer, frame: frame, alpha: entry[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Live WindowServer bounds in AX coordinates for the requested windows, restricted to
    /// windows currently on screen in the active macOS Space at normal layer with non-zero alpha.
    static func onscreenFrames(for ids: [WindowID]) -> [WindowID: CGRect] {
        guard !ids.isEmpty else { return [:] }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0.rawValue)) }
        guard let list = CFArrayCreate(nil, &pointers, pointers.count, nil),
              let info = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] else { return [:] }
        var frames: [WindowID: CGRect] = [:]
        frames.reserveCapacity(info.count)
        for entry in info {
            guard (entry[kCGWindowIsOnscreen as String] as? Bool) == true,
                  (entry[kCGWindowLayer as String] as? Int) == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let raw = entry[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 1, frame.height > 1 else { continue }
            frames[WindowID(raw)] = frame
        }
        return frames
    }
}
