import CoreGraphics

/// `horizontal` places the two children side by side, `vertical` stacks them.
public enum SplitAxis: String, Codable, Sendable {
    case horizontal, vertical
}

public indirect enum BSPNode: Equatable, Sendable {
    case leaf(WindowID)
    /// `ratio` is the first child's share of the length left after the gap.
    case split(SplitAxis, ratio: Double, BSPNode, BSPNode)
}

extension BSPNode: Codable {
    private enum CodingKeys: String, CodingKey { case window, axis, ratio, first, second }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let window = try c.decodeIfPresent(WindowID.self, forKey: .window) {
            self = .leaf(window)
        } else {
            self = .split(try c.decode(SplitAxis.self, forKey: .axis), ratio: try c.decode(Double.self, forKey: .ratio),
                          try c.decode(BSPNode.self, forKey: .first), try c.decode(BSPNode.self, forKey: .second))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let window):
            try c.encode(window, forKey: .window)
        case .split(let axis, let ratio, let first, let second):
            try c.encode(axis, forKey: .axis)
            try c.encode(ratio, forKey: .ratio)
            try c.encode(first, forKey: .first)
            try c.encode(second, forKey: .second)
        }
    }
}

/// A split line of a tree laid out in an area: the gap between the two sides of a split.
public struct BSPSplit: Equatable, Sendable {
    /// Addresses the split node: `false` picks the first child, `true` the second.
    public let path: [Bool]
    public let axis: SplitAxis
    /// The first side's share of the length left after the gap.
    public let ratio: Double
    /// The cell the split divides.
    public let frame: CGRect
    /// The gap between the two sides, where its handle sits.
    public let divider: CGRect

    /// The ratio that puts the split line's middle at `point`, inside the allowed range.
    public func ratio(at point: CGPoint, gap: CGFloat) -> Double {
        let length = (axis == .horizontal ? frame.width : frame.height) - gap
        guard length > 0 else { return ratio }
        let offset = (axis == .horizontal ? point.x - frame.minX : point.y - frame.minY) - gap / 2
        return min(max(Double(offset / length), BSPTree.ratioRange.lowerBound), BSPTree.ratioRange.upperBound)
    }
}

/// The tiled windows of one workspace as a binary space partitioning tree.
///
/// The tree stores structure and ratios only; frames are computed for whatever area the
/// workspace currently has, so moving between displays or changing gaps never reshapes it.
/// Internally a path addresses a node: `false` picks the first child, `true` the second.
public struct BSPTree: Equatable, Sendable, Codable {
    public static let ratioRange = 0.1...0.9

    public private(set) var root: BSPNode?

    public init(root: BSPNode? = nil) {
        self.root = root
    }

    public var isEmpty: Bool { root == nil }

    /// Leaves in order: first children before second children.
    public var windows: [WindowID] { root.map(Self.leaves) ?? [] }

    public func contains(_ id: WindowID) -> Bool { path(to: id) != nil }

    public func frames(in area: CGRect, gap: CGFloat) -> [WindowID: CGRect] {
        var frames: [WindowID: CGRect] = [:]
        if let root { Self.layout(root, in: area, gap: gap, into: &frames) }
        return frames
    }

    /// Splits `target`'s cell in half, new window second, along the cell's longer side (side by
    /// side when square), as yabai's automatic split does. Without a usable target the largest cell
    /// is split. Returns the window whose cell was split.
    @discardableResult
    public mutating func insert(_ id: WindowID, splitting target: WindowID?, in area: CGRect, gap: CGFloat) -> WindowID? {
        guard let root else {
            self.root = .leaf(id)
            return nil
        }
        guard !contains(id) else { return nil }
        let frames = frames(in: area, gap: gap)
        let surface = { (id: WindowID) -> CGFloat in frames[id].map { $0.width * $0.height } ?? 0 }
        guard let chosen = target.flatMap({ contains($0) ? $0 : nil }) ?? windows.max(by: { surface($0) < surface($1) }),
              let path = path(to: chosen) else { return nil }
        let cell = frames[chosen] ?? area
        let axis: SplitAxis = cell.width >= cell.height ? .horizontal : .vertical
        self.root = Self.replacing(root, at: path[...], with: .split(axis, ratio: 0.5, .leaf(chosen), .leaf(id)))
        return chosen
    }

    /// Splits `target`'s cell in half and puts the window on the given side of it, as when it is
    /// dropped on that edge of the target. Does nothing when the window is already in the tree.
    public mutating func insert(_ id: WindowID, beside target: WindowID, on side: Direction) {
        guard let root, !contains(id), let path = path(to: target) else { return }
        let axis: SplitAxis = side == .left || side == .right ? .horizontal : .vertical
        let first = side == .left || side == .up
        let split = BSPNode.split(axis, ratio: 0.5, first ? .leaf(id) : .leaf(target), first ? .leaf(target) : .leaf(id))
        self.root = Self.replacing(root, at: path[...], with: split)
    }

    /// Puts the window along a whole side of the area, as when it is dropped on that edge: a new
    /// outermost split gives it half the area there. Does nothing when it is already in the tree.
    public mutating func insert(_ id: WindowID, along side: Direction) {
        guard !contains(id) else { return }
        guard let root else {
            self.root = .leaf(id)
            return
        }
        let axis: SplitAxis = side == .left || side == .right ? .horizontal : .vertical
        let first = side == .left || side == .up
        self.root = .split(axis, ratio: 0.5, first ? .leaf(id) : root, first ? root : .leaf(id))
    }

    /// Every split line, outermost first.
    public func splits(in area: CGRect, gap: CGFloat) -> [BSPSplit] {
        var result: [BSPSplit] = []
        if let root { Self.collectSplits(root, in: area, gap: gap, path: [], into: &result) }
        return result
    }

    /// Sets the ratio of the split at `path`, kept inside the allowed range. Lines beyond it stay
    /// where they are on screen, as when a window edge on it is dragged.
    @discardableResult
    public mutating func setRatio(at path: [Bool], to ratio: Double, in area: CGRect, gap: CGFloat) -> Bool {
        guard let root, Self.isSplit(root, at: path[...]),
              case .split(_, let current, _, _) = Self.node(root, at: path[...]) else { return false }
        let updated = Self.clampRatio(ratio)
        guard abs(updated - current) > 1e-9 else { return false }
        let cell = Self.rect(at: path[...], in: root, area: area, gap: gap)
        self.root = Self.replacing(root, at: path[...], with: Self.moving(Self.node(root, at: path[...]), to: updated,
                                                                          in: cell, gap: gap))
        return true
    }

    /// Same windows in the same places, whatever the split lines' positions.
    public func hasSameShape(as other: BSPTree) -> Bool {
        root.map(Self.balanced) == other.root.map(Self.balanced)
    }

    /// Removes a window; its sibling takes over the parent's cell.
    public mutating func remove(_ id: WindowID) {
        guard let root, let path = path(to: id) else { return }
        guard let last = path.last else {
            self.root = nil
            return
        }
        let parent = path.dropLast()
        guard case .split(_, _, let first, let second) = Self.node(root, at: parent) else { return }
        self.root = Self.replacing(root, at: parent, with: last ? first : second)
    }

    /// Changes the window in a leaf while keeping every split in place.
    mutating func replace(_ id: WindowID, with replacement: WindowID) {
        guard let root, let path = path(to: id), !contains(replacement) else { return }
        self.root = Self.replacing(root, at: path[...], with: .leaf(replacement))
    }

    public mutating func swap(_ a: WindowID, _ b: WindowID) {
        guard let root, contains(a), contains(b) else { return }
        self.root = Self.mapLeaves(root) { $0 == a ? b : $0 == b ? a : $0 }
    }

    /// Grows (positive delta) or shrinks the window's share of its parent split.
    @discardableResult
    public mutating func adjustRatio(of id: WindowID, by delta: Double) -> Bool {
        guard let root, let path = path(to: id), let last = path.last else { return false }
        let parent = path.dropLast()
        guard case .split(let axis, let ratio, let first, let second) = Self.node(root, at: parent) else { return false }
        let updated = Self.clampRatio(ratio + (last ? -delta : delta))
        guard updated != ratio else { return false }
        self.root = Self.replacing(root, at: parent, with: .split(axis, ratio: updated, first, second))
        return true
    }

    /// Moves split lines so each window's cell is at least its minimum size, taking the room from
    /// its neighbours down to their own minimums and the smallest share of a split. Where the
    /// minimums on both sides do not fit, each side falls short in proportion to its minimum, or
    /// with `sharingShortfall` off the line stays where it is, as one the user is dragging does.
    @discardableResult
    public mutating func fit(minimums: [WindowID: CGSize], in area: CGRect, gap: CGFloat,
                             sharingShortfall: Bool = true) -> Bool {
        guard let root, !minimums.isEmpty else { return false }
        var changed = false
        self.root = Self.fitted(root, in: area, gap: gap, minimums: minimums, sharingShortfall: sharingShortfall,
                                changed: &changed)
        return changed
    }

    /// Follows a window edge the user dragged: each edge that differs from the window's cell
    /// updates the nearest split line on that side of the window.
    @discardableResult
    public mutating func resize(_ id: WindowID, to frame: CGRect, in area: CGRect, gap: CGFloat) -> Bool {
        guard let current = frames(in: area, gap: gap)[id] else { return false }
        return resize(id, edges: FrameMath.movedEdges(from: current, to: frame, tolerance: 1), to: frame, in: area, gap: gap)
    }

    /// Moves the nearest split line beside each of the given edges (named by the side they face)
    /// to where that edge is in `frame`. Other edges keep their split lines, even where the window
    /// does not quite fill its cell (character grids, size increments), and so do the lines beyond
    /// a moved one: only the windows along it change size.
    @discardableResult
    public mutating func resize(_ id: WindowID, edges moved: Set<Direction>, to frame: CGRect, in area: CGRect,
                                gap: CGFloat) -> Bool {
        guard let path = path(to: id) else { return false }
        // Edge, split axis, whether the window lies in the second child, new split position.
        let edges: [(Direction, SplitAxis, Bool, CGFloat)] = [
            (.right, .horizontal, false, frame.maxX),
            (.left, .horizontal, true, frame.minX),
            (.down, .vertical, false, frame.maxY),
            (.up, .vertical, true, frame.minY),
        ]
        var changed = false
        for (side, axis, inSecond, edge) in edges where moved.contains(side) {
            for depth in stride(from: path.count - 1, through: 0, by: -1) where path[depth] == inSecond {
                let prefix = path[..<depth]
                guard let root, case .split(let nodeAxis, let ratio, _, _) = Self.node(root, at: prefix),
                      nodeAxis == axis else { continue }
                let cell = Self.rect(at: prefix, in: root, area: area, gap: gap)
                let length = (axis == .horizontal ? cell.width : cell.height) - gap
                guard length > 0 else { break }
                let origin = axis == .horizontal ? cell.minX : cell.minY
                let updated = Self.clampRatio(Double((inSecond ? edge - gap - origin : edge - origin) / length))
                if updated != ratio {
                    self.root = Self.replacing(root, at: prefix, with: Self.moving(Self.node(root, at: prefix), to: updated,
                                                                                   in: cell, gap: gap))
                    changed = true
                }
                break
            }
        }
        return changed
    }

    /// Turns the subtree containing the window and its sibling 90° clockwise.
    @discardableResult
    public mutating func rotate(around id: WindowID) -> Bool {
        guard let root, let path = path(to: id), !path.isEmpty else { return false }
        let parent = path.dropLast()
        self.root = Self.replacing(root, at: parent, with: Self.rotated(Self.node(root, at: parent)))
        return true
    }

    public mutating func balance() {
        root = root.map(Self.balanced)
    }

    /// Drops leaves that are not in `ids`, collapsing their splits.
    public mutating func prune(keeping ids: Set<WindowID>) {
        remapWindows { ids.contains($0) ? $0 : nil }
    }

    /// Updates saved leaves in order, collapsing splits where a leaf is dropped.
    mutating func remapWindows(_ transform: (WindowID) -> WindowID?) {
        root = root.flatMap { Self.remapped($0, transform) }
    }

    // MARK: Helpers

    private static func clampRatio(_ ratio: Double) -> Double {
        min(max(ratio, ratioRange.lowerBound), ratioRange.upperBound)
    }

    private func path(to id: WindowID) -> [Bool]? {
        root.flatMap { Self.path(to: id, in: $0) }
    }

    private static func path(to id: WindowID, in node: BSPNode) -> [Bool]? {
        switch node {
        case .leaf(let window):
            return window == id ? [] : nil
        case .split(_, _, let first, let second):
            if let p = path(to: id, in: first) { return [false] + p }
            if let p = path(to: id, in: second) { return [true] + p }
            return nil
        }
    }

    private static func node(_ node: BSPNode, at path: ArraySlice<Bool>) -> BSPNode {
        guard let step = path.first, case .split(_, _, let first, let second) = node else { return node }
        return self.node(step ? second : first, at: path.dropFirst())
    }

    private static func replacing(_ node: BSPNode, at path: ArraySlice<Bool>, with replacement: BSPNode) -> BSPNode {
        guard let step = path.first, case .split(let axis, let ratio, let first, let second) = node else { return replacement }
        let rest = path.dropFirst()
        return step
            ? .split(axis, ratio: ratio, first, replacing(second, at: rest, with: replacement))
            : .split(axis, ratio: ratio, replacing(first, at: rest, with: replacement), second)
    }

    private static func divide(_ r: CGRect, _ axis: SplitAxis, _ ratio: Double, _ gap: CGFloat) -> (CGRect, CGRect) {
        switch axis {
        case .horizontal:
            let w = max(0, (r.width - gap) * CGFloat(ratio))
            return (CGRect(x: r.minX, y: r.minY, width: w, height: r.height),
                    CGRect(x: r.minX + w + gap, y: r.minY, width: max(0, r.width - w - gap), height: r.height))
        case .vertical:
            let h = max(0, (r.height - gap) * CGFloat(ratio))
            return (CGRect(x: r.minX, y: r.minY, width: r.width, height: h),
                    CGRect(x: r.minX, y: r.minY + h + gap, width: r.width, height: max(0, r.height - h - gap)))
        }
    }

    private static func layout(_ node: BSPNode, in r: CGRect, gap: CGFloat, into frames: inout [WindowID: CGRect]) {
        switch node {
        case .leaf(let window):
            frames[window] = r
        case .split(let axis, let ratio, let first, let second):
            let (a, b) = divide(r, axis, ratio, gap)
            layout(first, in: a, gap: gap, into: &frames)
            layout(second, in: b, gap: gap, into: &frames)
        }
    }

    /// The split laid out in `r` with its line moved to `ratio`. Lines inside it that run the same
    /// way keep their place on screen as far as their cells allow, instead of moving along.
    private static func moving(_ node: BSPNode, to ratio: Double, in r: CGRect, gap: CGFloat) -> BSPNode {
        guard case .split(let axis, let current, let first, let second) = node else { return node }
        let (oldA, oldB) = divide(r, axis, current, gap)
        let (a, b) = divide(r, axis, ratio, gap)
        return .split(axis, ratio: ratio, pinned(first, along: axis, from: oldA, to: a, gap: gap),
                      pinned(second, along: axis, from: oldB, to: b, gap: gap))
    }

    /// The subtree laid out in `new` instead of `old`, its lines across `axis` where they were.
    private static func pinned(_ node: BSPNode, along axis: SplitAxis, from old: CGRect, to new: CGRect,
                               gap: CGFloat) -> BSPNode {
        guard case .split(let nodeAxis, var ratio, let first, let second) = node else { return node }
        let (oldA, oldB) = divide(old, nodeAxis, ratio, gap)
        if nodeAxis == axis {
            let length = (axis == .horizontal ? new.width : new.height) - gap
            let line = axis == .horizontal ? oldA.maxX - new.minX : oldA.maxY - new.minY
            if length > 0 { ratio = clampRatio(Double(line / length)) }
        }
        let (a, b) = divide(new, nodeAxis, ratio, gap)
        return .split(nodeAxis, ratio: ratio, pinned(first, along: axis, from: oldA, to: a, gap: gap),
                      pinned(second, along: axis, from: oldB, to: b, gap: gap))
    }

    private static func fitted(_ node: BSPNode, in r: CGRect, gap: CGFloat, minimums: [WindowID: CGSize],
                               sharingShortfall: Bool, changed: inout Bool) -> BSPNode {
        guard case .split(let axis, var ratio, let first, let second) = node else { return node }
        let length = (axis == .horizontal ? r.width : r.height) - gap
        if length > 0 {
            let needFirst = minimum(of: first, along: axis, gap: gap, minimums: minimums)
            let needSecond = minimum(of: second, along: axis, gap: gap, minimums: minimums)
            let current = length * CGFloat(ratio)
            let wanted = needFirst + needSecond <= length
                ? min(max(current, needFirst), length - needSecond)
                : sharingShortfall ? length * needFirst / (needFirst + needSecond) : current
            // Half a point keeps rounding from counting as a change.
            if abs(wanted - current) > 0.5 {
                let updated = clampRatio(Double(wanted / length))
                if updated != ratio {
                    ratio = updated
                    changed = true
                }
            }
        }
        let (a, b) = divide(r, axis, ratio, gap)
        return .split(axis, ratio: ratio,
                      fitted(first, in: a, gap: gap, minimums: minimums, sharingShortfall: sharingShortfall, changed: &changed),
                      fitted(second, in: b, gap: gap, minimums: minimums, sharingShortfall: sharingShortfall, changed: &changed))
    }

    /// The smallest length along the axis that holds the minimums of all windows in the subtree.
    private static func minimum(of node: BSPNode, along axis: SplitAxis, gap: CGFloat,
                                minimums: [WindowID: CGSize]) -> CGFloat {
        switch node {
        case .leaf(let window):
            guard let size = minimums[window] else { return 0 }
            return axis == .horizontal ? size.width : size.height
        case .split(let nodeAxis, _, let first, let second):
            let a = minimum(of: first, along: axis, gap: gap, minimums: minimums)
            let b = minimum(of: second, along: axis, gap: gap, minimums: minimums)
            guard nodeAxis == axis else { return max(a, b) }
            return a == 0 && b == 0 ? 0 : a + gap + b
        }
    }

    private static func rect(at path: ArraySlice<Bool>, in root: BSPNode, area: CGRect, gap: CGFloat) -> CGRect {
        var node = root
        var r = area
        for step in path {
            guard case .split(let axis, let ratio, let first, let second) = node else { break }
            let (a, b) = divide(r, axis, ratio, gap)
            node = step ? second : first
            r = step ? b : a
        }
        return r
    }

    /// Whether the path ends on a split node, not stopping early at a leaf.
    private static func isSplit(_ node: BSPNode, at path: ArraySlice<Bool>) -> Bool {
        guard case .split(_, _, let first, let second) = node else { return false }
        guard let step = path.first else { return true }
        return isSplit(step ? second : first, at: path.dropFirst())
    }

    private static func collectSplits(_ node: BSPNode, in r: CGRect, gap: CGFloat, path: [Bool], into result: inout [BSPSplit]) {
        guard case .split(let axis, let ratio, let first, let second) = node else { return }
        let (a, b) = divide(r, axis, ratio, gap)
        let divider = axis == .horizontal
            ? CGRect(x: a.maxX, y: r.minY, width: b.minX - a.maxX, height: r.height)
            : CGRect(x: r.minX, y: a.maxY, width: r.width, height: b.minY - a.maxY)
        result.append(BSPSplit(path: path, axis: axis, ratio: ratio, frame: r, divider: divider))
        collectSplits(first, in: a, gap: gap, path: path + [false], into: &result)
        collectSplits(second, in: b, gap: gap, path: path + [true], into: &result)
    }

    private static func leaves(_ node: BSPNode) -> [WindowID] {
        switch node {
        case .leaf(let window): [window]
        case .split(_, _, let first, let second): leaves(first) + leaves(second)
        }
    }

    private static func mapLeaves(_ node: BSPNode, _ transform: (WindowID) -> WindowID) -> BSPNode {
        switch node {
        case .leaf(let window): .leaf(transform(window))
        case .split(let axis, let ratio, let first, let second):
            .split(axis, ratio: ratio, mapLeaves(first, transform), mapLeaves(second, transform))
        }
    }

    private static func rotated(_ node: BSPNode) -> BSPNode {
        guard case .split(let axis, let ratio, let first, let second) = node else { return node }
        switch axis {
        case .horizontal: return .split(.vertical, ratio: ratio, rotated(first), rotated(second))
        case .vertical: return .split(.horizontal, ratio: 1 - ratio, rotated(second), rotated(first))
        }
    }

    private static func balanced(_ node: BSPNode) -> BSPNode {
        guard case .split(let axis, _, let first, let second) = node else { return node }
        return .split(axis, ratio: 0.5, balanced(first), balanced(second))
    }

    private static func remapped(_ node: BSPNode, _ transform: (WindowID) -> WindowID?) -> BSPNode? {
        switch node {
        case .leaf(let window):
            return transform(window).map(BSPNode.leaf)
        case .split(let axis, let ratio, let first, let second):
            switch (remapped(first, transform), remapped(second, transform)) {
            case let (a?, b?): return .split(axis, ratio: ratio, a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }
    }
}
