import CoreGraphics
import Synchronization

public enum SplitAxis: String, Codable, Sendable { case horizontal, vertical }
public indirect enum BSPNode: Equatable, Sendable { case leaf(WindowID), split(SplitAxis, ratio: Double, BSPNode, BSPNode) }

extension BSPNode: Codable {
    private enum CodingKeys: String, CodingKey { case window, axis, ratio, first, second }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let w = try c.decodeIfPresent(WindowID.self, forKey: .window) { self = .leaf(w) } else {
            self = .split(try c.decode(SplitAxis.self, forKey: .axis), ratio: BSPTree.clampRatio(try c.decode(Double.self, forKey: .ratio)),
                          try c.decode(BSPNode.self, forKey: .first), try c.decode(BSPNode.self, forKey: .second))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let w): try c.encode(w, forKey: .window)
        case .split(let ax, let r, let a, let b): try c.encode(ax, forKey: .axis); try c.encode(r, forKey: .ratio); try c.encode(a, forKey: .first); try c.encode(b, forKey: .second)
        }
    }
}

public struct BSPSplit: Equatable, Sendable {
    public let path: [Bool], axis: SplitAxis, ratio: Double, frame: CGRect, divider: CGRect
    public func ratio(at point: CGPoint, gap: CGFloat) -> Double {
        let length = (axis == .horizontal ? frame.width : frame.height) - gap; guard length > 0 else { return ratio }
        return BSPTree.clampRatio(Double(((axis == .horizontal ? point.x - frame.minX : point.y - frame.minY) - gap / 2) / length))
    }
}

private let shapeStampCounter = Atomic<UInt64>(1)

public struct BSPTree: Equatable, Sendable, Codable {
    public static let ratioRange = 0.1...0.9
    private struct FlatNode: Equatable, Sendable {
        var parent: Int32, left: Int32, right: Int32, window: WindowID, axis: SplitAxis, ratio: Double
        var isLeaf: Bool { left < 0 }
    }

    private var nodes: [FlatNode] = [], leafIndex: [WindowID: Int] = [:], shapeStamp: UInt64 = 0
    public private(set) var windows: [WindowID] = []

    public init(root: BSPNode? = nil) {
        if let root { var seen = Set<WindowID>(); if let clean = Self.remapped(root, { seen.insert($0).inserted ? $0 : nil }) { buildFrom(clean, parent: -1); rebuildLeaves(); bumpShape() } }
    }
    private enum CodingKeys: String, CodingKey { case root }
    public init(from decoder: Decoder) throws { self.init(root: try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(BSPNode.self, forKey: .root)) }
    public func encode(to encoder: Encoder) throws { var c = encoder.container(keyedBy: CodingKeys.self); try c.encode(root, forKey: .root) }

    public static func == (lhs: BSPTree, rhs: BSPTree) -> Bool {
        if lhs.shapeStamp == rhs.shapeStamp, lhs.nodes.count == rhs.nodes.count {
            return lhs.nodes.withUnsafeBufferPointer { lb in rhs.nodes.withUnsafeBufferPointer { rb in
                for i in 0..<lb.count where !lb[i].isLeaf && lb[i].ratio != rb[i].ratio { return false }; return true
            } }
        }
        guard lhs.windows == rhs.windows else { return false }
        if lhs.isEmpty && rhs.isEmpty { return true }
        return lhs.nodes.withUnsafeBufferPointer { lb in rhs.nodes.withUnsafeBufferPointer { sameNode(lb, 0, $0, 0, checkRatio: true) } }
    }

    public var root: BSPNode? { isEmpty ? nil : exportNode(0) }
    public var isEmpty: Bool { nodes.isEmpty }
    public func contains(_ id: WindowID) -> Bool { leafIndex[id] != nil }

    public func frame(of id: WindowID, in area: CGRect, gap: CGFloat) -> CGRect? {
        guard let leaf = leafIndex[id] else { return nil }
        return nodes.withUnsafeBufferPointer { buf in
            var bits: UInt64 = 0, depth = 0, cur = leaf
            while buf[cur].parent >= 0 {
                let p = Int(buf[cur].parent)
                if depth < 64 { if Int(buf[p].right) == cur { bits |= (1 << depth) }; depth += 1; cur = p }
                else { return slowFrame(of: leaf, in: area, gap: gap, buf: buf) }
            }
            var r = area, idx = 0
            for d in stride(from: depth - 1, through: 0, by: -1) {
                let n = buf[idx], step = (bits & (1 << d)) != 0, (a, b) = Self.divide(r, n.axis, n.ratio, gap)
                r = step ? b : a; idx = step ? Int(n.right) : Int(n.left)
            }
            return r
        }
    }

    private func slowFrame(of leaf: Int, in area: CGRect, gap: CGFloat, buf: UnsafeBufferPointer<FlatNode>) -> CGRect {
        var steps: [Bool] = [], cur = leaf
        while buf[cur].parent >= 0 { let p = Int(buf[cur].parent); steps.append(Int(buf[p].right) == cur); cur = p }
        var r = area, idx = 0
        for step in steps.reversed() { let n = buf[idx], (a, b) = Self.divide(r, n.axis, n.ratio, gap); r = step ? b : a; idx = step ? Int(n.right) : Int(n.left) }
        return r
    }

    public func frames(in area: CGRect, gap: CGFloat) -> [WindowID: CGRect] {
        var frames: [WindowID: CGRect] = [:]; guard !isEmpty else { return frames }; frames.reserveCapacity(windows.count)
        nodes.withUnsafeBufferPointer { Self.layout($0, 0, in: area, gap: gap, into: &frames) }; return frames
    }

    public func split(at path: [Bool], in area: CGRect, gap: CGFloat) -> BSPSplit? {
        guard !isEmpty, let (idx, r) = nodeAndRect(at: path[...], in: area, gap: gap) else { return nil }
        let n = nodes[idx]; return n.isLeaf ? nil : Self.makeSplit(path: path, axis: n.axis, ratio: n.ratio, in: r, gap: gap)
    }

    @discardableResult
    public mutating func insert(_ id: WindowID, splitting target: WindowID?, in area: CGRect, gap: CGFloat) -> WindowID? {
        if isEmpty { nodes.append(FlatNode(parent: -1, left: -1, right: -1, window: id, axis: .horizontal, ratio: 0.5)); leafIndex[id] = 0; windows = [id]; bumpShape(); return nil }
        guard !contains(id) else { return nil }
        let chosen: WindowID, cell: CGRect
        if let target, let tr = frame(of: target, in: area, gap: gap) { chosen = target; cell = tr } else {
            var best: (id: WindowID, cell: CGRect, area: CGFloat)?
            nodes.withUnsafeBufferPointer { Self.scanLargest($0, 0, in: area, gap: gap, best: &best) }
            guard let best else { return nil }; chosen = best.id; cell = best.cell
        }
        guard let idx = leafIndex[chosen] else { return nil }
        splitLeaf(at: idx, newWindow: id, axis: cell.width >= cell.height ? .horizontal : .vertical, newFirst: false); return chosen
    }

    public mutating func insert(_ id: WindowID, beside target: WindowID, on side: Direction) {
        guard !isEmpty, !contains(id), let idx = leafIndex[target] else { return }
        splitLeaf(at: idx, newWindow: id, axis: (side == .left || side == .right) ? .horizontal : .vertical, newFirst: side == .left || side == .up)
    }

    public mutating func insert(_ id: WindowID, along side: Direction) {
        guard !contains(id) else { return }
        if isEmpty { nodes.append(FlatNode(parent: -1, left: -1, right: -1, window: id, axis: .horizontal, ratio: 0.5)); leafIndex[id] = 0; windows = [id]; bumpShape(); return }
        let axis: SplitAxis = (side == .left || side == .right) ? .horizontal : .vertical, newFirst = side == .left || side == .up
        let moved = nodes.count; var oldRoot = nodes[0]; oldRoot.parent = 0; nodes.append(oldRoot)
        if oldRoot.isLeaf { leafIndex[oldRoot.window] = moved } else { nodes[Int(oldRoot.left)].parent = Int32(moved); nodes[Int(oldRoot.right)].parent = Int32(moved) }
        let newLeaf = nodes.count; nodes.append(FlatNode(parent: 0, left: -1, right: -1, window: id, axis: .horizontal, ratio: 0.5)); leafIndex[id] = newLeaf
        nodes[0] = FlatNode(parent: -1, left: Int32(newFirst ? newLeaf : moved), right: Int32(newFirst ? moved : newLeaf), window: WindowID(0), axis: axis, ratio: 0.5)
        if newFirst { windows.insert(id, at: 0) } else { windows.append(id) }; bumpShape()
    }

    public func splits(in area: CGRect, gap: CGFloat) -> [BSPSplit] {
        var result: [BSPSplit] = [], path: [Bool] = []; if !isEmpty { collectSplits(0, in: area, gap: gap, path: &path, into: &result) }; return result
    }

    @discardableResult
    public mutating func setRatio(at path: [Bool], to ratio: Double, in area: CGRect, gap: CGFloat) -> Bool {
        guard !isEmpty, let (idx, cell) = nodeAndRect(at: path[...], in: area, gap: gap) else { return false }
        let n = nodes[idx], upd = Self.clampRatio(ratio); guard !n.isLeaf, abs(upd - n.ratio) > 1e-9 else { return false }
        nodes.withUnsafeMutableBufferPointer { Self.moveSplit($0, at: idx, to: upd, in: cell, gap: gap) }; return true
    }

    public func hasSameShape(as other: BSPTree) -> Bool {
        if shapeStamp == other.shapeStamp { return true }
        guard windows.count == other.windows.count else { return false }
        if isEmpty && other.isEmpty { return true }
        return nodes.withUnsafeBufferPointer { lb in other.nodes.withUnsafeBufferPointer { Self.sameNode(lb, 0, $0, 0, checkRatio: false) } }
    }

    public mutating func remove(_ id: WindowID) {
        guard let leaf = leafIndex.removeValue(forKey: id) else { return }; bumpShape()
        let p = Int(nodes[leaf].parent)
        if p < 0 { nodes.removeAll(keepingCapacity: true); windows.removeAll(keepingCapacity: true); return }
        let sibIdx = Int(nodes[p].left) == leaf ? Int(nodes[p].right) : Int(nodes[p].left)
        var promoted = nodes[sibIdx]; promoted.parent = nodes[p].parent; nodes[p] = promoted
        if promoted.isLeaf { leafIndex[promoted.window] = p } else { nodes[Int(promoted.left)].parent = Int32(p); nodes[Int(promoted.right)].parent = Int32(p) }
        let dead = FlatNode(parent: -2, left: -1, right: -1, window: WindowID(0), axis: .horizontal, ratio: 0.5)
        nodes[leaf] = dead; nodes[sibIdx] = dead
        windows.removeAll { $0 == id }; if nodes.count > windows.count * 2 + 8 { compact() }
    }

    mutating func replace(_ id: WindowID, with rep: WindowID) {
        guard let idx = leafIndex[id], !contains(rep) else { return }
        leafIndex.removeValue(forKey: id); leafIndex[rep] = idx; nodes[idx].window = rep
        if let wi = windows.firstIndex(of: id) { windows[wi] = rep }; bumpShape()
    }

    public mutating func swap(_ a: WindowID, _ b: WindowID) {
        guard a != b, let ia = leafIndex[a], let ib = leafIndex[b] else { return }
        nodes[ia].window = b; nodes[ib].window = a; leafIndex[a] = ib; leafIndex[b] = ia
        if let wa = windows.firstIndex(of: a), let wb = windows.firstIndex(of: b) { windows.swapAt(wa, wb) }; bumpShape()
    }

    @discardableResult
    public mutating func adjustRatio(of id: WindowID, by delta: Double) -> Bool {
        guard let leaf = leafIndex[id], nodes[leaf].parent >= 0 else { return false }
        let p = Int(nodes[leaf].parent), r = nodes[p].ratio, upd = Self.clampRatio(r + (Int(nodes[p].right) == leaf ? -delta : delta))
        guard upd != r else { return false }; nodes[p].ratio = upd; return true
    }

    @discardableResult
    public mutating func fit(minimums: [WindowID: CGSize], in area: CGRect, gap: CGFloat, sharingShortfall: Bool = true) -> Bool {
        guard !isEmpty, !minimums.isEmpty else { return false }
        let count = nodes.count
        return withUnsafeTemporaryAllocation(of: (CGFloat, CGFloat).self, capacity: count) { needs in
            withUnsafeTemporaryAllocation(of: Double.self, capacity: count) { ratios in
                var didChange = false
                nodes.withUnsafeBufferPointer { buf in
                    _ = Self.collectMinimums(buf, 0, gap: gap, minimums: minimums, into: needs, ratios: ratios)
                    Self.fitted(buf, 0, in: area, gap: gap, childNeeds: needs, ratios: ratios, sharingShortfall: sharingShortfall, changed: &didChange)
                }
                guard didChange else { return false }
                nodes.withUnsafeMutableBufferPointer { buf in Self.applyRatios(buf, 0, ratios) }
                return true
            }
        }
    }

    @discardableResult
    public mutating func resize(_ id: WindowID, to frame: CGRect, in area: CGRect, gap: CGFloat) -> Bool {
        guard let cur = self.frame(of: id, in: area, gap: gap) else { return false }
        return resize(id, edges: FrameMath.movedEdges(from: cur, to: frame, tolerance: 1), to: frame, in: area, gap: gap)
    }

    @discardableResult
    public mutating func resize(_ id: WindowID, edges moved: Set<Direction>, to frame: CGRect, in area: CGRect, gap: CGFloat) -> Bool {
        guard let leaf = leafIndex[id] else { return false }
        var path: [Bool] = [], cur = leaf
        while nodes[cur].parent >= 0 { let p = Int(nodes[cur].parent); path.append(Int(nodes[p].right) == cur); cur = p }
        path.reverse()
        let edges: [(Direction, SplitAxis, Bool, CGFloat)] = [
            (.right, .horizontal, false, frame.maxX), (.left, .horizontal, true, frame.minX),
            (.down, .vertical, false, frame.maxY), (.up, .vertical, true, frame.minY),
        ]
        var changed = false
        for (side, axis, inSecond, edge) in edges where moved.contains(side) {
            for depth in stride(from: path.count - 1, through: 0, by: -1) where path[depth] == inSecond {
                guard let (idx, cell) = nodeAndRect(at: path[..<depth], in: area, gap: gap), !nodes[idx].isLeaf, nodes[idx].axis == axis else { continue }
                let len = (axis == .horizontal ? cell.width : cell.height) - gap; guard len > 0 else { break }
                let orig = axis == .horizontal ? cell.minX : cell.minY
                let upd = Self.clampRatio(Double((inSecond ? edge - gap - orig : edge - orig) / len))
                if upd != nodes[idx].ratio { nodes.withUnsafeMutableBufferPointer { Self.moveSplit($0, at: idx, to: upd, in: cell, gap: gap) }; changed = true }
                break
            }
        }
        return changed
    }

    @discardableResult
    public mutating func rotate(around id: WindowID) -> Bool {
        guard let leaf = leafIndex[id], nodes[leaf].parent >= 0 else { return false }
        rotateSubtree(Int(nodes[leaf].parent)); rebuildLeaves(); bumpShape(); return true
    }

    public mutating func balance() { if !isEmpty { nodes.withUnsafeMutableBufferPointer { Self.balanceNode($0, 0) } } }
    private static func balanceNode(_ buf: UnsafeMutableBufferPointer<FlatNode>, _ idx: Int) {
        if buf[idx].isLeaf { return }; buf[idx].ratio = 0.5
        balanceNode(buf, Int(buf[idx].left)); balanceNode(buf, Int(buf[idx].right))
    }
    public mutating func prune(keeping ids: Set<WindowID>) { remapWindows { ids.contains($0) ? $0 : nil } }

    mutating func remapWindows(_ transform: (WindowID) -> WindowID?) {
        guard !isEmpty else { return }; var seen = Set<WindowID>()
        guard let rebuilt = exportRemapped(0, { transform($0).flatMap { seen.insert($0).inserted ? $0 : nil } }) else {
            nodes.removeAll(keepingCapacity: true); leafIndex.removeAll(keepingCapacity: true); windows.removeAll(keepingCapacity: true); bumpShape(); return
        }
        nodes.removeAll(keepingCapacity: true); leafIndex.removeAll(keepingCapacity: true); windows.removeAll(keepingCapacity: true)
        buildFrom(rebuilt, parent: -1); rebuildLeaves(); bumpShape()
    }

    static func clampRatio(_ ratio: Double) -> Double { ratio.isNaN ? 0.5 : min(max(ratio, ratioRange.lowerBound), ratioRange.upperBound) }
    private mutating func bumpShape() { shapeStamp = shapeStampCounter.wrappingAdd(1, ordering: .relaxed).newValue }

    private mutating func splitLeaf(at idx: Int, newWindow id: WindowID, axis: SplitAxis, newFirst: Bool) {
        let old = nodes[idx].window, l = nodes.count, r = l + 1
        nodes.append(FlatNode(parent: Int32(idx), left: -1, right: -1, window: newFirst ? id : old, axis: .horizontal, ratio: 0.5))
        nodes.append(FlatNode(parent: Int32(idx), left: -1, right: -1, window: newFirst ? old : id, axis: .horizontal, ratio: 0.5))
        nodes[idx].left = Int32(l); nodes[idx].right = Int32(r); nodes[idx].axis = axis; nodes[idx].ratio = 0.5
        leafIndex[old] = newFirst ? r : l; leafIndex[id] = newFirst ? l : r
        if let wi = windows.firstIndex(of: old) { windows.insert(id, at: newFirst ? wi : wi + 1) } else { rebuildLeaves() }
        bumpShape()
    }

    private mutating func compact() {
        guard let exported = root else { return }; nodes.removeAll(keepingCapacity: true); leafIndex.removeAll(keepingCapacity: true); buildFrom(exported, parent: -1)
    }

    @discardableResult private mutating func buildFrom(_ node: BSPNode, parent: Int32) -> Int {
        let idx = nodes.count
        switch node {
        case .leaf(let w): nodes.append(FlatNode(parent: parent, left: -1, right: -1, window: w, axis: .horizontal, ratio: 0.5)); leafIndex[w] = idx
        case .split(let axis, let ratio, let first, let second):
            nodes.append(FlatNode(parent: parent, left: -1, right: -1, window: WindowID(0), axis: axis, ratio: ratio))
            let l = buildFrom(first, parent: Int32(idx)), r = buildFrom(second, parent: Int32(idx)); nodes[idx].left = Int32(l); nodes[idx].right = Int32(r)
        }
        return idx
    }

    private mutating func rebuildLeaves() { windows.removeAll(keepingCapacity: true); if !isEmpty { collectLeaves(0) } }
    private mutating func collectLeaves(_ idx: Int) { let n = nodes[idx]; if n.isLeaf { windows.append(n.window) } else { collectLeaves(Int(n.left)); collectLeaves(Int(n.right)) } }
    private func exportNode(_ idx: Int) -> BSPNode { let n = nodes[idx]; return n.isLeaf ? .leaf(n.window) : .split(n.axis, ratio: n.ratio, exportNode(Int(n.left)), exportNode(Int(n.right))) }
    private func exportRemapped(_ idx: Int, _ transform: (WindowID) -> WindowID?) -> BSPNode? {
        let n = nodes[idx]; if n.isLeaf { return transform(n.window).map(BSPNode.leaf) }
        switch (exportRemapped(Int(n.left), transform), exportRemapped(Int(n.right), transform)) {
        case let (l?, r?): return .split(n.axis, ratio: n.ratio, l, r); case let (l?, nil): return l; case let (nil, r?): return r; case (nil, nil): return nil
        }
    }

    @inline(__always) private static func divide(_ r: CGRect, _ axis: SplitAxis, _ ratio: Double, _ gap: CGFloat) -> (CGRect, CGRect) {
        if axis == .horizontal {
            let g = min(max(0, gap), r.width), w = max(0, (r.width - g) * CGFloat(ratio))
            return (CGRect(x: r.minX, y: r.minY, width: w, height: r.height), CGRect(x: r.minX + w + g, y: r.minY, width: max(0, r.width - w - g), height: r.height))
        }
        let g = min(max(0, gap), r.height), h = max(0, (r.height - g) * CGFloat(ratio))
        return (CGRect(x: r.minX, y: r.minY, width: r.width, height: h), CGRect(x: r.minX, y: r.minY + h + g, width: r.width, height: max(0, r.height - h - g)))
    }

    private func nodeAndRect(at path: ArraySlice<Bool>, in area: CGRect, gap: CGFloat) -> (Int, CGRect)? {
        nodes.withUnsafeBufferPointer { buf in
            var idx = 0, r = area
            for step in path { let n = buf[idx]; guard !n.isLeaf else { return nil }; let (a, b) = Self.divide(r, n.axis, n.ratio, gap); idx = step ? Int(n.right) : Int(n.left); r = step ? b : a }
            return (idx, r)
        }
    }

    private static func layout(_ buf: UnsafeBufferPointer<FlatNode>, _ idx: Int, in r: CGRect, gap: CGFloat, into frames: inout [WindowID: CGRect]) {
        let n = buf[idx]; if n.isLeaf { frames[n.window] = r; return }; let (a, b) = divide(r, n.axis, n.ratio, gap)
        layout(buf, Int(n.left), in: a, gap: gap, into: &frames); layout(buf, Int(n.right), in: b, gap: gap, into: &frames)
    }

    private static func scanLargest(_ buf: UnsafeBufferPointer<FlatNode>, _ idx: Int, in r: CGRect, gap: CGFloat, best: inout (id: WindowID, cell: CGRect, area: CGFloat)?) {
        let n = buf[idx]; if n.isLeaf { let s = r.width * r.height; if best == nil || s > best!.area { best = (n.window, r, s) }; return }
        let (a, b) = divide(r, n.axis, n.ratio, gap); scanLargest(buf, Int(n.left), in: a, gap: gap, best: &best); scanLargest(buf, Int(n.right), in: b, gap: gap, best: &best)
    }

    private static func moveSplit(_ buf: UnsafeMutableBufferPointer<FlatNode>, at idx: Int, to ratio: Double, in r: CGRect, gap: CGFloat) {
        let n = buf[idx]; guard !n.isLeaf else { return }
        let (oldA, oldB) = divide(r, n.axis, n.ratio, gap), (a, b) = divide(r, n.axis, ratio, gap); buf[idx].ratio = ratio
        pinSubtree(buf, Int(n.left), along: n.axis, from: oldA, to: a, gap: gap); pinSubtree(buf, Int(n.right), along: n.axis, from: oldB, to: b, gap: gap)
    }

    private static func pinSubtree(_ buf: UnsafeMutableBufferPointer<FlatNode>, _ idx: Int, along axis: SplitAxis, from old: CGRect, to new: CGRect, gap: CGFloat) {
        let n = buf[idx]; guard !n.isLeaf else { return }; var ratio = n.ratio; let (oldA, oldB) = divide(old, n.axis, ratio, gap)
        if n.axis == axis {
            let len = (axis == .horizontal ? new.width : new.height) - gap, line = axis == .horizontal ? oldA.maxX - new.minX : oldA.maxY - new.minY
            if len > 0 { ratio = clampRatio(Double(line / len)); buf[idx].ratio = ratio }
        }
        let (a, b) = divide(new, n.axis, ratio, gap)
        pinSubtree(buf, Int(n.left), along: axis, from: oldA, to: a, gap: gap); pinSubtree(buf, Int(n.right), along: axis, from: oldB, to: b, gap: gap)
    }

    private static func collectMinimums(_ buf: UnsafeBufferPointer<FlatNode>, _ idx: Int, gap: CGFloat, minimums: [WindowID: CGSize],
                                        into needs: UnsafeMutableBufferPointer<(CGFloat, CGFloat)>, ratios: UnsafeMutableBufferPointer<Double>) -> CGSize {
        let n = buf[idx]; if n.isLeaf { return minimums[n.window] ?? .zero }; ratios[idx] = n.ratio
        let a = collectMinimums(buf, Int(n.left), gap: gap, minimums: minimums, into: needs, ratios: ratios)
        let b = collectMinimums(buf, Int(n.right), gap: gap, minimums: minimums, into: needs, ratios: ratios)
        needs[idx] = n.axis == .horizontal ? (a.width, b.width) : (a.height, b.height)
        func splitSpan(_ aw: CGFloat, _ bw: CGFloat) -> CGFloat {
            guard aw > 0 || bw > 0 else { return 0 }
            let capRatio = ratioRange.upperBound
            return max(aw + bw, (max(aw, bw) / capRatio).rounded(.up)) + gap
        }
        return CGSize(width: n.axis == .horizontal ? splitSpan(a.width, b.width) : max(a.width, b.width),
                      height: n.axis == .vertical ? splitSpan(a.height, b.height) : max(a.height, b.height))
    }

    private static func fitted(_ buf: UnsafeBufferPointer<FlatNode>, _ idx: Int, in r: CGRect, gap: CGFloat,
                               childNeeds: UnsafeMutableBufferPointer<(CGFloat, CGFloat)>, ratios: UnsafeMutableBufferPointer<Double>,
                               sharingShortfall: Bool, changed: inout Bool) {
        let n = buf[idx]; guard !n.isLeaf else { return }; let (nf, ns) = childNeeds[idx]; var ratio = n.ratio
        let len = (n.axis == .horizontal ? r.width : r.height) - gap
        if len > 0 {
            let cur = len * CGFloat(ratio)
            let wanted = nf + ns <= len ? min(max(cur, nf), len - ns) : (sharingShortfall ? len * nf / (nf + ns) : cur)
            if abs(wanted - cur) > 0.5 { let upd = clampRatio(Double(wanted / len)); if upd != ratio { ratio = upd; ratios[idx] = upd; changed = true } }
        }
        let (a, b) = divide(r, n.axis, ratio, gap)
        fitted(buf, Int(n.left), in: a, gap: gap, childNeeds: childNeeds, ratios: ratios, sharingShortfall: sharingShortfall, changed: &changed)
        fitted(buf, Int(n.right), in: b, gap: gap, childNeeds: childNeeds, ratios: ratios, sharingShortfall: sharingShortfall, changed: &changed)
    }

    private static func applyRatios(_ buf: UnsafeMutableBufferPointer<FlatNode>, _ idx: Int, _ ratios: UnsafeMutableBufferPointer<Double>) {
        if buf[idx].isLeaf { return }; buf[idx].ratio = ratios[idx]
        applyRatios(buf, Int(buf[idx].left), ratios); applyRatios(buf, Int(buf[idx].right), ratios)
    }

    private static func makeSplit(path: [Bool], axis: SplitAxis, ratio: Double, in r: CGRect, gap: CGFloat) -> BSPSplit {
        let (a, b) = divide(r, axis, ratio, gap)
        let div = axis == .horizontal ? CGRect(x: a.maxX, y: r.minY, width: b.minX - a.maxX, height: r.height)
                                      : CGRect(x: r.minX, y: a.maxY, width: r.width, height: b.minY - a.maxY)
        return BSPSplit(path: path, axis: axis, ratio: ratio, frame: r, divider: div)
    }

    private func collectSplits(_ idx: Int, in r: CGRect, gap: CGFloat, path: inout [Bool], into res: inout [BSPSplit]) {
        let n = nodes[idx]; guard !n.isLeaf else { return }; let (a, b) = Self.divide(r, n.axis, n.ratio, gap)
        res.append(Self.makeSplit(path: path, axis: n.axis, ratio: n.ratio, in: r, gap: gap))
        path.append(false); collectSplits(Int(n.left), in: a, gap: gap, path: &path, into: &res)
        path[path.count - 1] = true; collectSplits(Int(n.right), in: b, gap: gap, path: &path, into: &res); path.removeLast()
    }

    private static func sameNode(_ lb: UnsafeBufferPointer<FlatNode>, _ ia: Int, _ rb: UnsafeBufferPointer<FlatNode>, _ ib: Int, checkRatio: Bool) -> Bool {
        let na = lb[ia], nb = rb[ib]; if na.isLeaf || nb.isLeaf { return na.isLeaf && nb.isLeaf && na.window == nb.window }
        guard na.axis == nb.axis, !checkRatio || na.ratio == nb.ratio else { return false }
        return sameNode(lb, Int(na.left), rb, Int(nb.left), checkRatio: checkRatio) && sameNode(lb, Int(na.right), rb, Int(nb.right), checkRatio: checkRatio)
    }

    private mutating func rotateSubtree(_ idx: Int) {
        let n = nodes[idx]; guard !n.isLeaf else { return }; let l = Int(n.left), r = Int(n.right)
        if n.axis == .horizontal { nodes[idx].axis = .vertical }
        else { nodes[idx].axis = .horizontal; nodes[idx].ratio = 1 - n.ratio; nodes[idx].left = Int32(r); nodes[idx].right = Int32(l) }
        rotateSubtree(l); rotateSubtree(r)
    }

    private static func remapped(_ node: BSPNode, _ transform: (WindowID) -> WindowID?) -> BSPNode? {
        switch node {
        case .leaf(let w): return transform(w).map(BSPNode.leaf)
        case .split(let axis, let ratio, let a, let b):
            switch (remapped(a, transform), remapped(b, transform)) {
            case let (l?, r?): return .split(axis, ratio: ratio, l, r); case let (l?, nil): return l; case let (nil, r?): return r; case (nil, nil): return nil
            }
        }
    }
}
