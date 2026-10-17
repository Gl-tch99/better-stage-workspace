import CoreGraphics

/// All rectangles in WorkspaceCore use the global Accessibility coordinate space:
/// origin at the top-left of the primary display, y growing downwards.
public typealias DisplayID = UInt32

public struct DisplayInfo: Equatable, Sendable {
    public var id: DisplayID
    public var name: String
    public var frame: CGRect
    /// Frame minus the menu bar and Dock.
    public var visibleFrame: CGRect
    public var isMain: Bool

    public init(id: DisplayID, name: String, frame: CGRect, visibleFrame: CGRect, isMain: Bool) {
        self.id = id
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isMain = isMain
    }

    /// Display whose frame contains most of the rectangle, or the nearest one when none does.
    public static func display(containing rect: CGRect, in displays: [DisplayInfo]) -> DisplayID? {
        let scored = displays.map { d -> (DisplayID, CGFloat) in
            let i = d.frame.intersection(rect)
            return (d.id, i.isNull ? 0 : i.width * i.height)
        }
        if let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 { return best.0 }
        let center = FrameMath.center(rect)
        return displays.min {
            hypot(FrameMath.center($0.frame).x - center.x, FrameMath.center($0.frame).y - center.y)
                < hypot(FrameMath.center($1.frame).x - center.x, FrameMath.center($1.frame).y - center.y)
        }?.id
    }
}

public enum StripPosition: String, Codable, Sendable, CaseIterable {
    case left, right, top
}

public struct StripSettings: Equatable, Sendable {
    public var position: StripPosition
    /// Width of a side strip, or height of a top strip, in points.
    public var thickness: Double
    /// The outer gap: spacing between the visible frame's edges, the strip and the window area.
    public var gap: Double
    public var showsWallpaper: Bool
    /// Previews of other workspaces update continuously; when off they show the last still.
    public var livePreview: Bool

    public init(position: StripPosition = .left, thickness: Double = 212, gap: Double = 12, showsWallpaper: Bool = true,
                livePreview: Bool = true) {
        self.position = position
        self.thickness = thickness
        self.gap = gap
        self.showsWallpaper = showsWallpaper
        self.livePreview = livePreview
    }
}

public enum StripGeometry {
    public static func stripFrame(visibleFrame v: CGRect, settings s: StripSettings) -> CGRect {
        let t = s.thickness, g = s.gap
        switch s.position {
        case .right: return CGRect(x: v.maxX - t - g, y: v.minY + g, width: t, height: v.height - 2 * g)
        case .left: return CGRect(x: v.minX + g, y: v.minY + g, width: t, height: v.height - 2 * g)
        case .top: return CGRect(x: v.minX + g, y: v.minY + g, width: v.width - 2 * g, height: t)
        }
    }

    /// The window area: what is left once the strip is reserved, with the outer gap on every side.
    public static func availableFrame(visibleFrame v: CGRect, settings s: StripSettings) -> CGRect {
        let g = s.gap, reserved = s.thickness + 2 * g
        switch s.position {
        case .right: return CGRect(x: v.minX + g, y: v.minY + g, width: v.width - reserved - g, height: v.height - 2 * g)
        case .left: return CGRect(x: v.minX + reserved, y: v.minY + g, width: v.width - reserved - g, height: v.height - 2 * g)
        case .top: return CGRect(x: v.minX + g, y: v.minY + reserved, width: v.width - 2 * g, height: v.height - reserved - g)
        }
    }
}

public enum FrameMath {
    public static func clamp(_ frame: CGRect, to area: CGRect) -> CGRect {
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        let x = min(max(frame.minX, area.minX), area.maxX - width)
        let y = min(max(frame.minY, area.minY), area.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Fits a frame that macOS or the user produced against the whole visible frame into the
    /// area beside the strip.
    ///
    /// - Zoomed, filled and tiled windows (every edge on an edge or midline of the visible frame,
    ///   tile margins included) are mapped onto the same lines of the available area, so "fill"
    ///   covers exactly the main area and halves stay halves.
    /// - Frames already inside the available area are left alone. Elsewhere only the strip side
    ///   is enforced: a window moved into the strip is shifted out, one resized into it is trimmed.
    public static func fit(_ frame: CGRect, visible v: CGRect, available a: CGRect, position: StripPosition,
                           previous: CGRect? = nil, tolerance t: CGFloat = 24) -> CGRect {
        func snap(_ value: CGFloat, _ lines: [(CGFloat, CGFloat)]) -> CGFloat? {
            lines.first { abs($0.0 - value) <= t }?.1
        }
        let xLines = [(v.minX, a.minX), (v.midX, a.midX), (v.maxX, a.maxX)]
        let yLines = [(v.minY, a.minY), (v.midY, a.midY), (v.maxY, a.maxY)]
        if let x0 = snap(frame.minX, xLines), let x1 = snap(frame.maxX, xLines),
           let y0 = snap(frame.minY, yLines), let y1 = snap(frame.maxY, yLines), x1 > x0, y1 > y0 {
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        if a.contains(frame) { return frame }

        let resized = previous.map { abs($0.width - frame.width) > 0.5 || abs($0.height - frame.height) > 0.5 } ?? false
        let minimumTrim: CGFloat = 120
        var r = frame
        r.size.width = min(r.width, a.width)
        r.size.height = min(r.height, a.height)
        switch position {
        case .left where frame.minX < a.minX:
            let kept = min(frame.maxX, a.maxX) - a.minX
            if resized, kept >= minimumTrim { r.size.width = kept }
            r.origin.x = a.minX
        case .right where frame.maxX > a.maxX:
            let kept = a.maxX - max(frame.minX, a.minX)
            if resized, kept >= minimumTrim { r.size.width = kept }
            r.origin.x = a.maxX - r.width
        case .top where frame.minY < a.minY:
            let kept = min(frame.maxY, a.maxY) - a.minY
            if resized, kept >= minimumTrim { r.size.height = kept }
            r.origin.y = a.minY
        default:
            break
        }
        return r
    }

    /// Moves a frame to the same relative position in another area, then clamps it.
    public static func remap(_ frame: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return clamp(frame, to: target) }
        let rx = (frame.minX - source.minX) / source.width
        let ry = (frame.minY - source.minY) / source.height
        let moved = CGRect(x: target.minX + rx * target.width, y: target.minY + ry * target.height,
                           width: frame.width, height: frame.height)
        return clamp(moved, to: target)
    }

    public static func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    /// Edges of a window, named by the side they face, that moved between two of its frames.
    public static func movedEdges(from start: CGRect, to frame: CGRect, tolerance: CGFloat = 2) -> Set<Direction> {
        var edges: Set<Direction> = []
        if abs(frame.minX - start.minX) > tolerance { edges.insert(.left) }
        if abs(frame.maxX - start.maxX) > tolerance { edges.insert(.right) }
        if abs(frame.minY - start.minY) > tolerance { edges.insert(.up) }
        if abs(frame.maxY - start.maxY) > tolerance { edges.insert(.down) }
        return edges
    }

    /// The window whose center lies closest in the given direction; sideways distance counts double.
    /// Equally close windows go to the one focused most recently, so moving back returns to where
    /// the user came from.
    public static func neighbor(of id: WindowID, in frames: [WindowID: CGRect], toward direction: Direction,
                                recentFirst: [WindowID] = []) -> WindowID? {
        guard let from = frames[id] else { return nil }
        let c = center(from)
        let recency = Dictionary(recentFirst.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let rank = { (window: WindowID) in recency[window] ?? Int.max }
        var best: (id: WindowID, score: CGFloat)?
        for (other, rect) in frames.sorted(by: { $0.key < $1.key }) where other != id {
            let o = center(rect)
            let (along, across): (CGFloat, CGFloat)
            switch direction {
            case .left: (along, across) = (c.x - o.x, abs(c.y - o.y))
            case .right: (along, across) = (o.x - c.x, abs(c.y - o.y))
            case .up: (along, across) = (c.y - o.y, abs(c.x - o.x))
            case .down: (along, across) = (o.y - c.y, abs(c.x - o.x))
            }
            guard along > 1 else { continue }
            let score = along + 2 * across
            guard let current = best else {
                best = (other, score)
                continue
            }
            if score < current.score - 1 || (abs(score - current.score) <= 1 && rank(other) < rank(current.id)) {
                best = (other, score)
            }
        }
        return best?.id
    }
}

/// Inactive windows are parked in a bottom corner of their display with a single pixel left
/// on screen, so ScreenCaptureKit keeps capturing them and macOS does not snap them back.
public enum ParkingGeometry {
    public static func parkedOrigin(windowSize: CGSize, display: CGRect, allDisplays: [CGRect]) -> CGPoint {
        let others = allDisplays.filter { $0 != display }
        let candidates = [
            CGPoint(x: display.maxX - 1, y: display.maxY - 1),
            CGPoint(x: display.minX - windowSize.width + 1, y: display.maxY - 1),
        ]
        for origin in candidates {
            let rect = CGRect(origin: origin, size: windowSize)
            if !others.contains(where: { $0.intersects(rect) }) { return origin }
        }
        return candidates[0]
    }

    /// True when less than a sliver of the window remains on any display.
    public static func looksParked(_ frame: CGRect, displays: [CGRect]) -> Bool {
        let visible = displays.reduce(0.0) { sum, display in
            let i = display.intersection(frame)
            return i.isNull ? sum : sum + i.width * i.height
        }
        return visible <= max(frame.width, frame.height) * 2
    }
}
