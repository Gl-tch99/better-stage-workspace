import CoreGraphics

public typealias DisplayID = UInt32

public struct DisplayInfo: Equatable, Sendable {
    public var id: DisplayID, name: String, frame: CGRect, visibleFrame: CGRect, isMain: Bool
    public init(id: DisplayID, name: String, frame: CGRect, visibleFrame: CGRect, isMain: Bool) {
        self.id = id; self.name = name; self.frame = frame; self.visibleFrame = visibleFrame; self.isMain = isMain
    }
    public static func display(containing rect: CGRect, in displays: [DisplayInfo]) -> DisplayID? {
        var best: (id: DisplayID, area: CGFloat)?
        for d in displays {
            let i = d.frame.intersection(rect), area = i.isNull ? 0 : i.width * i.height
            if area > 0, best.map({ area > $0.area }) ?? true { best = (d.id, area) }
        }
        if let best { return best.id }
        let c = FrameMath.center(rect)
        return displays.min { hypot(FrameMath.center($0.frame).x - c.x, FrameMath.center($0.frame).y - c.y) < hypot(FrameMath.center($1.frame).x - c.x, FrameMath.center($1.frame).y - c.y) }?.id
    }
}

public enum OverviewKey: String, Codable, Sendable, CaseIterable { case option, off }
public struct StageSettings: Equatable, Sendable {
    public var gap: Double, shelfPinned: Bool, overviewKey: OverviewKey, fanDeckOnHold: Bool, holdDelay: Double, padding: Double
    public var menuBarHoverEnabled: Bool

    public init(
        gap: Double = 12,
        shelfPinned: Bool = false,
        overviewKey: OverviewKey = .option,
        fanDeckOnHold: Bool = false,
        holdDelay: Double = 1,
        padding: Double = 0,
        menuBarHoverEnabled: Bool = true
    ) {
        self.gap = gap
        self.shelfPinned = shelfPinned
        self.overviewKey = overviewKey
        self.fanDeckOnHold = fanDeckOnHold
        self.holdDelay = holdDelay
        self.padding = padding
        self.menuBarHoverEnabled = menuBarHoverEnabled
    }
}

public enum StageGeometry {
    public static let compactShelfHeight: CGFloat = 38
    public static func shelfFrame(visibleFrame v: CGRect, settings s: StageSettings) -> CGRect {
        CGRect(x: v.minX + s.gap, y: v.minY + 4, width: v.width - 2 * s.gap, height: compactShelfHeight + 2)
    }
    public static func taskbarFrame(visibleFrame v: CGRect) -> CGRect {
        let h = min(44, v.height)
        return CGRect(x: v.minX, y: v.minY, width: v.width, height: h)
    }
    public static func workspaceGlassFrame(visibleFrame v: CGRect, settings s: StageSettings) -> CGRect {
        let gap = max(0, s.gap)
        let exposed = min(16, (gap * 0.85).rounded(.down))
        let top = s.shelfPinned
            ? shelfFrame(visibleFrame: v, settings: s).maxY
            : v.minY

        return insetKeepingOnePoint(
            CGRect(
                x: v.minX,
                y: top,
                width: max(1, v.width),
                height: max(1, v.maxY - top)
            ),
            by: gap - exposed
        )
    }
    public static func availableFrame(visibleFrame v: CGRect, settings s: StageSettings) -> CGRect {
        insetKeepingOnePoint(workspaceGlassFrame(visibleFrame: v, settings: s), by: max(0, s.padding))
    }
    public static let focusedTilePadding: CGFloat = 6
    public static let focusedTileMinNeighborGap: CGFloat = 1
    public static let focusedTileOuterClearance: CGFloat = 2
    /// Computes an outset frame around a focused tiled window, clamped to neighbor gaps and the outer workspace container.
    public static func focusedTileContainerFrame(
        windowFrame: CGRect,
        otherTiledFrames: [CGRect],
        outerBounds: CGRect,
        preferredPadding: CGFloat = focusedTilePadding,
        minNeighborGap: CGFloat = focusedTileMinNeighborGap
    ) -> CGRect {
        let pad = max(0, preferredPadding)
        var left = pad, right = pad, top = pad, bottom = pad
        let clearX = min(focusedTileOuterClearance, max(0, (outerBounds.width - windowFrame.width) / 2))
        let clearY = min(focusedTileOuterClearance, max(0, (outerBounds.height - windowFrame.height) / 2))
        let limit = outerBounds.insetBy(dx: clearX, dy: clearY)
        left = min(left, max(0, windowFrame.minX - limit.minX))
        right = min(right, max(0, limit.maxX - windowFrame.maxX))
        top = min(top, max(0, windowFrame.minY - limit.minY))
        bottom = min(bottom, max(0, limit.maxY - windowFrame.maxY))
        for other in otherTiledFrames {
            if min(windowFrame.maxY, other.maxY) > max(windowFrame.minY, other.minY) + 1 {
                if other.maxX <= windowFrame.minX + 1 {
                    left = min(left, max(0, windowFrame.minX - other.maxX - minNeighborGap))
                }
                if other.minX >= windowFrame.maxX - 1 {
                    right = min(right, max(0, other.minX - windowFrame.maxX - minNeighborGap))
                }
            }
            if min(windowFrame.maxX, other.maxX) > max(windowFrame.minX, other.minX) + 1 {
                if other.maxY <= windowFrame.minY + 1 {
                    top = min(top, max(0, windowFrame.minY - other.maxY - minNeighborGap))
                }
                if other.minY >= windowFrame.maxY - 1 {
                    bottom = min(bottom, max(0, other.minY - windowFrame.maxY - minNeighborGap))
                }
            }
        }
        return CGRect(
            x: windowFrame.minX - left,
            y: windowFrame.minY - top,
            width: windowFrame.width + left + right,
            height: windowFrame.height + top + bottom
        )
    }
    private static func insetKeepingOnePoint(_ frame: CGRect, by inset: CGFloat) -> CGRect {
        frame.insetBy(dx: min(inset, (frame.width - 1) / 2), dy: min(inset, (frame.height - 1) / 2))
    }
    public static func shelfCover(glass: CGRect, windows: [ScreenWindow], ignoring: Set<UInt32> = []) -> UInt32? {
        windows.last {
            guard $0.layer == 0, $0.alpha > 0, !ignoring.contains($0.id) else { return false }
            let o = $0.frame.intersection(glass); return !o.isNull && o.width > 2 && o.height > 2
        }?.id
    }
}

public struct ScreenWindow: Equatable, Sendable {
    public var id: UInt32, layer: Int, frame: CGRect, alpha: Double
    public init(id: UInt32, layer: Int, frame: CGRect, alpha: Double) { self.id = id; self.layer = layer; self.frame = frame; self.alpha = alpha }
}

public enum DropZone: Equatable, Sendable {
    case swap, side(Direction), dock(Direction)
    public static func dock(at point: CGPoint, in area: CGRect) -> Direction? {
        guard area.contains(point) else { return nil }
        let bw = min(max(area.width * 0.12, 48), 120), bh = min(max(area.height * 0.12, 48), 120)
        let sides: [(Direction, CGFloat, CGFloat)] = [(.left, point.x - area.minX, bw), (.right, area.maxX - point.x, bw), (.up, point.y - area.minY, bh), (.down, area.maxY - point.y, bh)]
        return sides.filter { $0.1 <= $0.2 }.min { $0.1 < $1.1 }?.0
    }
    public static func at(_ point: CGPoint, in rect: CGRect) -> DropZone {
        guard rect.width > 0, rect.height > 0 else { return .swap }
        let x = (point.x - rect.minX) / rect.width, y = (point.y - rect.minY) / rect.height
        if (0.25...0.75).contains(x), (0.25...0.75).contains(y) { return .swap }
        let distances: [(Direction, CGFloat)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
        return .side(distances.min { $0.1 < $1.1 }!.0)
    }
}

public enum DragGesture: Equatable, Sendable {
    case move, resize(Set<Direction>); public static let edgeReach: CGFloat = 10
    public static func pressed(at point: CGPoint, in windows: [ScreenWindow]) -> [ScreenWindow] {
        var result: [ScreenWindow] = []
        for w in windows where w.layer == 0 && w.alpha > 0 && w.frame.insetBy(dx: -edgeReach, dy: -edgeReach).contains(point) {
            result.append(w); if w.frame.contains(point) { break }
        }
        return result
    }
    public static func edges(at point: CGPoint, of frame: CGRect) -> Set<Direction> {
        let r = edgeReach; guard frame.insetBy(dx: -r, dy: -r).contains(point) else { return [] }
        var e: Set<Direction> = []
        if abs(point.x - frame.minX) <= r { e.insert(.left) }; if abs(point.x - frame.maxX) <= r { e.insert(.right) }
        if abs(point.y - frame.minY) <= r { e.insert(.up) }; if abs(point.y - frame.maxY) <= r { e.insert(.down) }; return e
    }
    public static func classify(start: CGRect, grab: CGPoint, current: CGRect) -> DragGesture? {
        let moved = FrameMath.movedEdges(from: start, to: current); guard !moved.isEmpty else { return nil }
        let dragged = moved.intersection(edges(at: grab, of: start))
        return dragged.isEmpty || moved.isSuperset(of: [.left, .right]) || moved.isSuperset(of: [.up, .down]) ? .move : .resize(dragged)
    }
}

public enum FrameMath {
    public static func clamp(_ frame: CGRect, to area: CGRect) -> CGRect {
        let w = min(frame.width, area.width), h = min(frame.height, area.height)
        return CGRect(x: min(max(frame.minX, area.minX), area.maxX - w), y: min(max(frame.minY, area.minY), area.maxY - h), width: w, height: h)
    }
    public static func fit(_ frame: CGRect, visible v: CGRect, available a: CGRect, previous: CGRect? = nil, tolerance t: CGFloat = 24) -> CGRect {
        func snap(_ val: CGFloat, _ lines: [(CGFloat, CGFloat)]) -> CGFloat? { lines.first { abs($0.0 - val) <= t }?.1 }
        let xl = [(v.minX, a.minX), (v.midX, a.midX), (v.maxX, a.maxX)], yl = [(v.minY, a.minY), (v.midY, a.midY), (v.maxY, a.maxY)]
        if let x0 = snap(frame.minX, xl), let x1 = snap(frame.maxX, xl), let y0 = snap(frame.minY, yl), let y1 = snap(frame.maxY, yl), x1 > x0, y1 > y0 {
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        if a.contains(frame) { return frame }
        let resized = previous.map { abs($0.width - frame.width) > 0.5 || abs($0.height - frame.height) > 0.5 } ?? false
        var r = frame; r.size.width = min(r.width, a.width); r.size.height = min(r.height, a.height)
        if frame.minY < a.minY { let k = min(frame.maxY, a.maxY) - a.minY; if resized, k >= 120 { r.size.height = k }; r.origin.y = a.minY }
        if r.maxY > a.maxY { let k = a.maxY - r.minY; if resized, k >= 120 { r.size.height = k }; r.origin.y = a.maxY - r.height }
        return r
    }
    public static func remap(_ frame: CGRect, from src: CGRect, to dst: CGRect) -> CGRect {
        guard src.width > 0, src.height > 0 else { return clamp(frame, to: dst) }
        return clamp(CGRect(x: dst.minX + (frame.minX - src.minX) / src.width * dst.width,
                            y: dst.minY + (frame.minY - src.minY) / src.height * dst.height, width: frame.width, height: frame.height), to: dst)
    }
    public static func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    public static func movedEdges(from start: CGRect, to frame: CGRect, tolerance: CGFloat = 2) -> Set<Direction> {
        var e: Set<Direction> = []
        if abs(frame.minX - start.minX) > tolerance { e.insert(.left) }; if abs(frame.maxX - start.maxX) > tolerance { e.insert(.right) }
        if abs(frame.minY - start.minY) > tolerance { e.insert(.up) }; if abs(frame.maxY - start.maxY) > tolerance { e.insert(.down) }; return e
    }
    public static func neighbor(of id: WindowID, in frames: [WindowID: CGRect], toward direction: Direction, recentFirst: [WindowID] = []) -> WindowID? {
        guard let from = frames[id] else { return nil }; let c = center(from)
        @inline(__always) func score(for rect: CGRect) -> CGFloat? {
            let o = center(rect), (along, across): (CGFloat, CGFloat) = switch direction {
            case .left: (c.x - o.x, abs(c.y - o.y)); case .right: (o.x - c.x, abs(c.y - o.y))
            case .up: (c.y - o.y, abs(c.x - o.x)); case .down: (o.y - c.y, abs(c.x - o.x))
            }
            return along > 1 ? along + 2 * across : nil
        }
        var minS = CGFloat.greatestFiniteMagnitude, minID = WindowID(UInt32.max)
        for (other, rect) in frames where other != id { if let s = score(for: rect), s < minS || (s == minS && other < minID) { minS = s; minID = other } }
        guard minS < .greatestFiniteMagnitude else { return nil }
        let threshold = minS + 1; var near = 0
        for (other, rect) in frames where other != id { if let s = score(for: rect), s <= threshold { near += 1; if near > 1 { break } } }
        if near == 1 { return minID }
        var best: (id: WindowID, rank: Int, score: CGFloat)?
        for (other, rect) in frames where other != id {
            guard let s = score(for: rect), s <= threshold else { continue }
            let r = recentFirst.firstIndex(of: other) ?? Int.max
            if let cur = best { if (r, s, other) < (cur.rank, cur.score, cur.id) { best = (other, r, s) } } else { best = (other, r, s) }
        }
        return best?.id
    }
}

public enum ParkingGeometry {
    public static func safeParkedOrigin(windowSize sz: CGSize, display d: CGRect, allDisplays: [CGRect]) -> CGPoint? {
        let others = allDisplays.filter { $0 != d }
        let bottom = [CGPoint(x: d.maxX - 1, y: d.maxY - 1), CGPoint(x: d.minX - sz.width + 1, y: d.maxY - 1)]
        let top = [CGPoint(x: d.maxX - 1, y: d.minY - sz.height + 1), CGPoint(x: d.minX - sz.width + 1, y: d.minY - sz.height + 1)]
        func overlapArea(_ o: CGPoint) -> CGFloat {
            let rect = CGRect(origin: o, size: sz)
            return others.reduce(CGFloat(0)) { sum, od in let i = od.intersection(rect); return i.isNull ? sum : sum + i.width * i.height }
        }
        if let clean = bottom.first(where: { overlapArea($0) == 0 && looksParked(CGRect(origin: $0, size: sz), displays: allDisplays) }) {
            return clean
        }
        let parkedBottom = bottom.filter { looksParked(CGRect(origin: $0, size: sz), displays: allDisplays) }
        if !parkedBottom.isEmpty { return parkedBottom.min { overlapArea($0) < overlapArea($1) } }
        let parkedTop = top.filter { looksParked(CGRect(origin: $0, size: sz), displays: allDisplays) }
        if !parkedTop.isEmpty { return parkedTop.min { overlapArea($0) < overlapArea($1) } }

        var edges: [CGPoint] = []
        if sz.width <= d.width {
            edges.append(CGPoint(x: d.midX - sz.width / 2, y: d.maxY - 1))
            edges.append(CGPoint(x: d.midX - sz.width / 2, y: d.minY - sz.height + 1))
        }
        if sz.height <= d.height {
            edges.append(CGPoint(x: d.maxX - 1, y: d.midY - sz.height / 2))
            edges.append(CGPoint(x: d.minX - sz.width + 1, y: d.midY - sz.height / 2))
        }
        return edges.first { overlapArea($0) == 0 && looksParked(CGRect(origin: $0, size: sz), displays: allDisplays) }
    }
    public static func parkedOrigin(windowSize sz: CGSize, display d: CGRect, allDisplays: [CGRect]) -> CGPoint {
        if let safe = safeParkedOrigin(windowSize: sz, display: d, allDisplays: allDisplays) { return safe }
        let others = allDisplays.filter { $0 != d }
        let bottom = [CGPoint(x: d.maxX - 1, y: d.maxY - 1), CGPoint(x: d.minX - sz.width + 1, y: d.maxY - 1)]
        let top = [CGPoint(x: d.maxX - 1, y: d.minY - sz.height + 1), CGPoint(x: d.minX - sz.width + 1, y: d.minY - sz.height + 1)]
        func overlapArea(_ o: CGPoint) -> CGFloat {
            let rect = CGRect(origin: o, size: sz)
            return others.reduce(CGFloat(0)) { sum, od in let i = od.intersection(rect); return i.isNull ? sum : sum + i.width * i.height }
        }
        return (bottom + top).min { overlapArea($0) < overlapArea($1) } ?? bottom[0]
    }
    public static func looksParked(_ frame: CGRect, displays: [CGRect]) -> Bool {
        let visible = displays.reduce(0.0) { s, d in let i = d.intersection(frame); return i.isNull ? s : s + i.width * i.height }
        return visible <= max(frame.width, frame.height) * 2
    }
    public static func stageHideablePIDs(
        plan: [WorkspaceState.PlacementEntry],
        windows: [WindowID: ManagedWindow],
        excluding excluded: WindowID? = nil,
        unmanagedOnScreenPIDs: Set<Int32> = [],
        blockedPIDs: Set<Int32> = []
    ) -> Set<Int32> {
        var hasHidden: Set<Int32> = []
        var disqualified = unmanagedOnScreenPIDs.union(blockedPIDs)
        if let excluded, let pid = windows[excluded]?.pid { disqualified.insert(pid) }
        for w in windows.values where w.isFullscreen { disqualified.insert(w.pid) }
        for e in plan {
            if e.isVisible { disqualified.insert(e.pid) } else { hasHidden.insert(e.pid) }
        }
        return hasHidden.subtracting(disqualified)
    }
}
