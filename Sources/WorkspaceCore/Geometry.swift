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

/// The key held to show the overview of every workspace, or none.
public enum OverviewKey: String, Codable, Sendable, CaseIterable {
    case option
    case off
}

/// Everything about the screen that is not a window: the outer gap, the shelf of workspace
/// previews and how previews are captured.
public struct StageSettings: Equatable, Sendable {
    /// Spacing between the visible frame's edges and the window area.
    public var gap: Double
    /// The shelf stays on screen below the menu bar, and the window area starts below it.
    /// Otherwise it only drops down on demand and takes no room.
    public var shelfPinned: Bool
    /// Height of the shelf, pinned or dropped down.
    public var shelfHeight: Double
    public var showsWallpaper: Bool
    /// Previews of other workspaces update continuously while they are on screen; when off they
    /// show the last still.
    public var livePreview: Bool
    public var overviewKey: OverviewKey
    /// Holding ⌃⌥ on a deck fans it out; otherwise the fan opens only from the menu bar panel.
    public var fanDeckOnHold: Bool
    /// Seconds ⌥ (overview) or ⌃⌥ (deck fan) must be held before either opens, so shortcuts
    /// of other apps that start with those keys do not set them off.
    public var holdDelay: Double

    public init(gap: Double = 12, shelfPinned: Bool = false, shelfHeight: Double = 150, showsWallpaper: Bool = true,
                livePreview: Bool = true, overviewKey: OverviewKey = .option, fanDeckOnHold: Bool = false,
                holdDelay: Double = 1) {
        self.gap = gap
        self.shelfPinned = shelfPinned
        self.shelfHeight = shelfHeight
        self.showsWallpaper = showsWallpaper
        self.livePreview = livePreview
        self.overviewKey = overviewKey
        self.fanDeckOnHold = fanDeckOnHold
        self.holdDelay = holdDelay
    }
}

public enum StageGeometry {
    /// Where the shelf appears: a band along the top of the visible frame, inside the outer gap.
    public static func shelfFrame(visibleFrame v: CGRect, settings s: StageSettings) -> CGRect {
        let g = s.gap
        return CGRect(x: v.minX + g, y: v.minY + g, width: v.width - 2 * g, height: s.shelfHeight)
    }

    /// The window area: the visible frame inside the outer gap, below the shelf when it is pinned.
    public static func availableFrame(visibleFrame v: CGRect, settings s: StageSettings) -> CGRect {
        let g = s.gap, top = s.shelfPinned ? s.shelfHeight + g : 0
        return CGRect(x: v.minX + g, y: v.minY + g + top, width: v.width - 2 * g, height: v.height - 2 * g - top)
    }

    /// The window the pinned shelf steps behind so that windows over it can be clicked: dialogs,
    /// windows that are not managed or that refuse their place. Of the normal-level windows over
    /// its glass it is the one furthest back, so all of them come out on top; nil when none is.
    /// `windows` are front to back, as the window server lists them.
    public static func shelfCover(glass: CGRect, windows: [ScreenWindow], ignoring: Set<UInt32> = []) -> UInt32? {
        windows.last { window in
            guard window.layer == 0, window.alpha > 0, !ignoring.contains(window.id) else { return false }
            let overlap = window.frame.intersection(glass)
            // Frames are rounded; a sliver is no overlap.
            return !overlap.isNull && overlap.width > 2 && overlap.height > 2
        }?.id
    }
}

/// A window as the window server lists it, in AX coordinates.
public struct ScreenWindow: Equatable, Sendable {
    public var id: UInt32
    public var layer: Int
    public var frame: CGRect
    public var alpha: Double

    public init(id: UInt32, layer: Int, frame: CGRect, alpha: Double) {
        self.id = id
        self.layer = layer
        self.frame = frame
        self.alpha = alpha
    }
}

/// What dropping a dragged tiled window does: trade places with the window under the pointer,
/// split that one's cell and take the side the pointer is on, or take a whole side of the window
/// area when the pointer is along its edge.
public enum DropZone: Equatable, Sendable {
    case swap
    case side(Direction)
    case dock(Direction)

    /// The side of the window area whose band along the edge holds the point, nearest first. The
    /// band is 12% of the area across, between 48 and 120 pt.
    public static func dock(at point: CGPoint, in area: CGRect) -> Direction? {
        guard area.contains(point) else { return nil }
        let band = { (length: CGFloat) in min(max(length * 0.12, 48), 120) }
        let distances: [(Direction, CGFloat, CGFloat)] = [
            (.left, point.x - area.minX, band(area.width)), (.right, area.maxX - point.x, band(area.width)),
            (.up, point.y - area.minY, band(area.height)), (.down, area.maxY - point.y, band(area.height)),
        ]
        return distances.filter { $0.1 <= $0.2 }.min { $0.1 < $1.1 }?.0
    }

    /// The middle half of the target (in both directions) swaps; elsewhere the nearest edge wins.
    public static func at(_ point: CGPoint, in rect: CGRect) -> DropZone {
        guard rect.width > 0, rect.height > 0 else { return .swap }
        let x = (point.x - rect.minX) / rect.width, y = (point.y - rect.minY) / rect.height
        if (0.25...0.75).contains(x), (0.25...0.75).contains(y) { return .swap }
        let distances: [(Direction, CGFloat)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
        return .side(distances.min { $0.1 < $1.1 }!.0)
    }
}

/// What the user does to a window they hold: move it, or drag some of its edges. Told apart by
/// where the button went down and how the frame changed since, never by a size change alone:
/// macOS tiles windows dragged against the screen edge and some apps resize themselves on the way.
public enum DragGesture: Equatable, Sendable {
    case move
    /// The edges, named by the side they face, the pointer drags.
    case resize(Set<Direction>)

    /// How far inside or outside an edge a press may be to have grabbed it. Generous: a size
    /// change still has to show that edge moving and the one across from it staying.
    public static let edgeReach: CGFloat = 10

    /// Windows a press at the point may have grabbed, front to back: those within reach of it, up
    /// to the first one right under it, which hides those behind. `windows` are front to back.
    /// Which of them the user holds shows once one of them moves.
    public static func pressed(at point: CGPoint, in windows: [ScreenWindow]) -> [ScreenWindow] {
        var result: [ScreenWindow] = []
        for window in windows where window.layer == 0 && window.alpha > 0 {
            guard window.frame.insetBy(dx: -edgeReach, dy: -edgeReach).contains(point) else { continue }
            result.append(window)
            if window.frame.contains(point) { break }
        }
        return result
    }

    /// Edges whose resize area holds the point, two of them at a corner.
    public static func edges(at point: CGPoint, of frame: CGRect) -> Set<Direction> {
        let r = edgeReach
        guard frame.insetBy(dx: -r, dy: -r).contains(point) else { return [] }
        var edges: Set<Direction> = []
        if abs(point.x - frame.minX) <= r { edges.insert(.left) }
        if abs(point.x - frame.maxX) <= r { edges.insert(.right) }
        if abs(point.y - frame.minY) <= r { edges.insert(.up) }
        if abs(point.y - frame.maxY) <= r { edges.insert(.down) }
        return edges
    }

    /// The gesture the frame shows, nil while it has not changed. `start` is the window's frame
    /// when the button went down on `grab`. Edges the pointer drags are grabbed ones that moved
    /// while the edge across from them stayed; any other change is the window moving.
    public static func classify(start: CGRect, grab: CGPoint, current: CGRect) -> DragGesture? {
        let moved = FrameMath.movedEdges(from: start, to: current)
        guard !moved.isEmpty else { return nil }
        let dragged = moved.intersection(edges(at: grab, of: start))
        let acrossMoved = moved.isSuperset(of: [.left, .right]) || moved.isSuperset(of: [.up, .down])
        return dragged.isEmpty || acrossMoved ? .move : .resize(dragged)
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
    /// window area.
    ///
    /// - Zoomed, filled and tiled windows (every edge on an edge or midline of the visible frame,
    ///   tile margins included) are mapped onto the same lines of the available area, so "fill"
    ///   covers exactly the window area and halves stay halves.
    /// - Frames already inside the available area are left alone. Elsewhere only the top is
    ///   enforced, where the shelf drops down: a window moved above it is shifted down, one resized
    ///   into it is trimmed.
    public static func fit(_ frame: CGRect, visible v: CGRect, available a: CGRect,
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
        if frame.minY < a.minY {
            let kept = min(frame.maxY, a.maxY) - a.minY
            if resized, kept >= minimumTrim { r.size.height = kept }
            r.origin.y = a.minY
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
