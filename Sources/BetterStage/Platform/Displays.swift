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

    struct MenuBarPopupCandidate: Equatable, Sendable {
        let id: CGWindowID?
        let layer: Int
        let frame: CGRect
        let distanceToMenuBar: CGFloat
    }

    static let menuBarPopupPreferredMinLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
    static let popUpMenuMinLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))

    static func menuBarBottom(of display: DisplayInfo) -> CGFloat {
        display.visibleFrame.minY > display.frame.minY + 2 ? display.visibleFrame.minY : display.frame.minY + 32
    }

    static func isPointInMenuBar(_ axPoint: CGPoint, displays: [DisplayInfo]) -> Bool {
        displays.contains { $0.frame.contains(axPoint) && axPoint.y < menuBarBottom(of: $0) }
    }

    static func isPointNearDock(_ axPoint: CGPoint, displays: [DisplayInfo]) -> Bool {
        guard !isPointInMenuBar(axPoint, displays: displays),
              let d = displays.first(where: { $0.frame.contains(axPoint) }) else { return false }
        let f = d.frame, v = d.visibleFrame
        let leftInset = v.minX > f.minX + 2
        let rightInset = v.maxX < f.maxX - 2
        let bottomInset = v.maxY < f.maxY - 2
        if leftInset || rightInset || bottomInset {
            if leftInset && axPoint.x <= v.minX + 16 { return true }
            if rightInset && axPoint.x >= v.maxX - 16 { return true }
            if bottomInset && axPoint.y >= v.maxY - 16 { return true }
            return false
        }
        // Auto-hide Dock fallback: any non-top edge band up to 140pt.
        return axPoint.x <= f.minX + 140 || axPoint.x >= f.maxX - 140 || axPoint.y >= f.maxY - 140
    }

    static func isMenuBarPopupFrame(_ frame: CGRect, displays: [DisplayInfo]) -> Bool {
        guard frame.width >= 60, frame.height >= 40,
              let displayID = DisplayInfo.display(containing: frame, in: displays),
              let display = displays.first(where: { $0.id == displayID }) else { return false }
        let barBottom = menuBarBottom(of: display)
        return frame.minY >= display.frame.minY - 4 && frame.minY <= barBottom + 16 && frame.maxY > barBottom + 20
    }

    static func onScreenMenuBarPopups(for pid: pid_t, displays: [DisplayInfo]) -> [MenuBarPopupCandidate] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return onScreenMenuBarPopups(for: pid, windows: info, displays: displays)
    }

    static func onScreenMenuBarPopups(for pid: pid_t, windows info: [[String: Any]], displays: [DisplayInfo]) -> [MenuBarPopupCandidate] {
        info.compactMap { e in
            guard (e[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let layer = e[kCGWindowLayer as String] as? Int, layer > 0,
                  (e[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = e[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b),
                  isMenuBarPopupFrame(frame, displays: displays),
                  let displayID = DisplayInfo.display(containing: frame, in: displays),
                  let display = displays.first(where: { $0.id == displayID }) else { return nil }
            let id = (e[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            let distance = abs(frame.minY - menuBarBottom(of: display))
            return MenuBarPopupCandidate(id: id, layer: layer, frame: frame, distanceToMenuBar: distance)
        }
    }

    static func onScreenMenuBarPopupIDs(displays: [DisplayInfo]) -> Set<CGWindowID> {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(info.compactMap { e in
            guard let layer = e[kCGWindowLayer as String] as? Int,
                  layer >= 0, layer < menuBarPopupPreferredMinLayer,
                  (e[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = e[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b),
                  isMenuBarPopupFrame(frame, displays: displays),
                  let id = (e[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            return id
        })
    }

    static func selectActiveMenuBarPopups(
        from candidates: [MenuBarPopupCandidate],
        clickPoint: CGPoint? = nil,
        excluding preClickIDs: Set<CGWindowID> = []
    ) -> [MenuBarPopupCandidate] {
        guard !candidates.isEmpty else { return [] }
        var pool = candidates
        if !preClickIDs.isEmpty {
            pool = pool.filter { $0.id.map { !preClickIDs.contains($0) } ?? true }
            guard !pool.isEmpty else { return [] }
        }
        if let clickX = clickPoint?.x {
            let aligned = pool.filter { clickX >= $0.frame.minX - 24 && clickX <= $0.frame.maxX + 24 }
            if !aligned.isEmpty {
                pool = aligned
            } else {
                pool = pool.filter { $0.layer >= menuBarPopupPreferredMinLayer }
                guard !pool.isEmpty else { return [] }
            }
        }
        let menuBarTier = pool.filter { $0.layer >= menuBarPopupPreferredMinLayer }
        if !menuBarTier.isEmpty { pool = menuBarTier }
        if pool.count > 1 {
            let flush = pool.filter { $0.distanceToMenuBar <= 4 }
            if !flush.isEmpty { pool = flush }
        }
        return pool
    }

    static func hasOnScreenMenuBarPopup(for pid: pid_t, windows info: [[String: Any]], displays: [DisplayInfo]) -> Bool {
        !onScreenMenuBarPopups(for: pid, windows: info, displays: displays).isEmpty
    }

    static func hasAnyMenuBarPopup(for pids: Set<pid_t>, near clickPoint: CGPoint?, displays: [DisplayInfo]) -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return hasAnyMenuBarPopup(for: pids, near: clickPoint, windows: info, displays: displays)
    }

    static func hasAnyMenuBarPopup(for pids: Set<pid_t>, near clickPoint: CGPoint?, windows info: [[String: Any]], displays: [DisplayInfo]) -> Bool {
        if pids.contains(where: { !onScreenMenuBarPopups(for: $0, windows: info, displays: displays).isEmpty }) {
            return true
        }
        return info.contains { e in
            guard let layer = e[kCGWindowLayer as String] as? Int, layer >= popUpMenuMinLayer,
                  (e[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = e[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b),
                  isMenuBarPopupFrame(frame, displays: displays) else { return false }
            if let clickX = clickPoint?.x {
                return clickX >= frame.minX - 24 && clickX <= frame.maxX + 24
            }
            return true
        }
    }
}
