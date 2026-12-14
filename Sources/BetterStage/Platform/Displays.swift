import AppKit
import WorkspaceCore

enum ScreenSpace {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    static func toAX(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height) }
    static func toCocoa(_ rect: CGRect) -> CGRect { toAX(rect) }
    static func toAX(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: primaryHeight - point.y) }
}

extension NSScreen {
    var displayID: DisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    static func screen(for display: DisplayID) -> NSScreen? { screens.first { $0.displayID == display } }
}

enum Displays {
    static func current() -> [DisplayInfo] {
        let mainID = NSScreen.screens.first?.displayID
        return NSScreen.screens.map {
            DisplayInfo(id: $0.displayID, name: $0.localizedName,
                        frame: ScreenSpace.toAX($0.frame), visibleFrame: ScreenSpace.toAX($0.visibleFrame),
                        isMain: $0.displayID == mainID)
        }
    }
}

extension CGRect {
    func isAlmostEqual(to other: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

enum ScreenWindows {
    static func onScreen() -> [ScreenWindow] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { e in
            guard let id = e[kCGWindowNumber as String] as? CGWindowID,
                  let layer = e[kCGWindowLayer as String] as? Int,
                  let b = e[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b) else { return nil }
            return ScreenWindow(id: id, layer: layer, frame: frame, alpha: e[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    static func onScreenWindowsByPID() -> [pid_t: [(id: WindowID, frame: CGRect)]] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var result: [pid_t: [(id: WindowID, frame: CGRect)]] = [:]
        for e in info {
            guard (e[kCGWindowLayer as String] as? Int) == 0,
                  (e[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let raw = e[kCGWindowNumber as String] as? CGWindowID,
                  let pid = e[kCGWindowOwnerPID as String] as? pid_t,
                  let b = e[kCGWindowBounds as String] as? NSDictionary,
                  let f = CGRect(dictionaryRepresentation: b), f.width > 1, f.height > 1 else { continue }
            result[pid, default: []].append((WindowID(raw), f))
        }
        return result
    }

    static func onscreenFrames(for ids: [WindowID]) -> [WindowID: CGRect] {
        guard !ids.isEmpty else { return [:] }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0.rawValue)) }
        guard let list = CFArrayCreate(nil, &pointers, pointers.count, nil),
              let info = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] else { return [:] }
        var frames: [WindowID: CGRect] = [:]
        frames.reserveCapacity(info.count)
        for e in info {
            guard (e[kCGWindowIsOnscreen as String] as? Bool) == true,
                  (e[kCGWindowLayer as String] as? Int) == 0,
                  (e[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let raw = e[kCGWindowNumber as String] as? CGWindowID,
                  let b = e[kCGWindowBounds as String] as? NSDictionary,
                  let f = CGRect(dictionaryRepresentation: b), f.width > 1, f.height > 1 else { continue }
            frames[WindowID(raw)] = f
        }
        return frames
    }
}
