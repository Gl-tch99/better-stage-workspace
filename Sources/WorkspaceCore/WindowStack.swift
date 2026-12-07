import CoreGraphics

public struct WindowStack: Equatable, Sendable, Codable {
    public static let peekHeight: CGFloat = 30
    public static let maxVisiblePeeking: Int = 4
    public static let overflowHeight: CGFloat = 24

    public private(set) var windows: [WindowID] = []
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var seen = Set<WindowID>()
        windows = try c.decode([WindowID].self, forKey: .windows).filter { seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey { case windows }

    public var isEmpty: Bool { windows.isEmpty }
    public var front: WindowID? { windows.first }
    public func contains(_ id: WindowID) -> Bool { windows.contains(id) }
    public var peeking: ArraySlice<WindowID> { windows.dropFirst() }
    public var visiblePeeking: ArraySlice<WindowID> { peeking.prefix(Self.maxVisiblePeeking) }
    public var overflowCount: Int { max(0, peeking.count - Self.maxVisiblePeeking) }

    public func band(in area: CGRect) -> CGRect? {
        guard !peeking.isEmpty else { return nil }
        let extra: CGFloat = overflowCount > 0 ? Self.overflowHeight : 0
        return CGRect(x: area.minX, y: area.minY, width: area.width,
                      height: CGFloat(min(peeking.count, Self.maxVisiblePeeking)) * Self.peekHeight + extra)
    }

    public func frontFrame(in area: CGRect, gap: CGFloat) -> CGRect {
        guard let band = band(in: area) else { return area }
        let top = band.maxY + gap
        return CGRect(x: area.minX, y: top, width: area.width, height: max(0, area.maxY - top))
    }

    public func frame(of id: WindowID, in area: CGRect, gap: CGFloat) -> CGRect? {
        contains(id) ? frontFrame(in: area, gap: gap) : nil
    }

    public func frames(in area: CGRect, gap: CGFloat) -> [WindowID: CGRect] {
        let f = frontFrame(in: area, gap: gap)
        return Dictionary(uniqueKeysWithValues: windows.map { ($0, f) })
    }

    public mutating func insert(_ id: WindowID) {
        if !contains(id) { windows.insert(id, at: 0) }
    }

    public mutating func remove(_ id: WindowID) { windows.removeAll { $0 == id } }

    mutating func replace(_ id: WindowID, with replacement: WindowID) {
        guard let i = windows.firstIndex(of: id), !contains(replacement) else { return }
        windows[i] = replacement
    }

    public mutating func swap(_ a: WindowID, _ b: WindowID) {
        guard let i = windows.firstIndex(of: a), let j = windows.firstIndex(of: b) else { return }
        windows.swapAt(i, j)
    }

    public mutating func prune(keeping ids: Set<WindowID>) { remapWindows { ids.contains($0) ? $0 : nil } }

    mutating func remapWindows(_ transform: (WindowID) -> WindowID?) {
        var seen = Set<WindowID>()
        windows = windows.compactMap { id in
            guard let mapped = transform(id), seen.insert(mapped).inserted else { return nil }
            return mapped
        }
    }

    @discardableResult
    public mutating func bringToFront(_ id: WindowID) -> Bool {
        guard let i = windows.firstIndex(of: id), i > 0 else { return false }
        windows = Array(windows[i...] + windows[..<i])
        return true
    }

    public mutating func flip(by step: Int) -> WindowID? {
        guard windows.count > 1 else { return nil }
        let target = windows[(step % windows.count + windows.count) % windows.count]
        bringToFront(target)
        return target
    }
}
