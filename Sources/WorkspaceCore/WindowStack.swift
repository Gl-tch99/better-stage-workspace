import CoreGraphics

/// The tiled windows of one workspace as a deck of cards: the front window fills the window area
/// below a band where the top edge of every card behind it peeks out, each a step higher than the
/// one in front of it, and those cards wait parked. Holding ⌃⌥ fans the deck out to pick a card;
/// flipping turns the deck round like a carousel, so flipping on in one direction visits every window.
public struct WindowStack: Equatable, Sendable, Codable {
    /// Height of the edge each card behind the front one shows, room for its app and title.
    public static let peekHeight: CGFloat = 30
    /// Maximum number of peeking card rows shown directly in the band before overflowing.
    public static let maxVisiblePeeking: Int = 4
    /// Height of the compact overflow strip when more than `maxVisiblePeeking` cards sit behind.
    public static let overflowHeight: CGFloat = 24

    /// Front first, then the cards behind it in order.
    public private(set) var windows: [WindowID] = []

    public init() {}

    public var isEmpty: Bool { windows.isEmpty }
    public var front: WindowID? { windows.first }
    public func contains(_ id: WindowID) -> Bool { windows.contains(id) }

    /// The cards peeking out behind the front window, nearest first: all of them.
    public var peeking: ArraySlice<WindowID> { windows.dropFirst() }

    /// The cards shown directly as full-height peeking rows in the band (nearest first).
    public var visiblePeeking: ArraySlice<WindowID> { peeking.prefix(Self.maxVisiblePeeking) }

    /// Number of cards behind `visiblePeeking` summarized in the top overflow strip.
    public var overflowCount: Int { max(0, peeking.count - Self.maxVisiblePeeking) }

    /// Where the cards behind show their edges, above the front window; nil with a single card.
    public func band(in area: CGRect) -> CGRect? {
        guard !peeking.isEmpty else { return nil }
        let visible = min(peeking.count, Self.maxVisiblePeeking)
        let extra: CGFloat = overflowCount > 0 ? Self.overflowHeight : 0
        return CGRect(x: area.minX, y: area.minY, width: area.width, height: CGFloat(visible) * Self.peekHeight + extra)
    }

    /// Every card has the front window's frame, below the band and the gap: the cards behind it
    /// are parked, and take that frame as they come to the front.
    public func frames(in area: CGRect, gap: CGFloat) -> [WindowID: CGRect] {
        var front = area
        if let band = band(in: area) {
            let top = band.maxY + gap
            front = CGRect(x: area.minX, y: top, width: area.width, height: max(0, area.maxY - top))
        }
        return Dictionary(uniqueKeysWithValues: windows.map { ($0, front) })
    }

    // MARK: Membership

    /// A new card goes on top.
    public mutating func insert(_ id: WindowID) {
        guard !contains(id) else { return }
        windows.insert(id, at: 0)
    }

    public mutating func remove(_ id: WindowID) {
        windows.removeAll { $0 == id }
    }

    /// Changes the window on a card while keeping its place in the deck.
    mutating func replace(_ id: WindowID, with replacement: WindowID) {
        guard let index = windows.firstIndex(of: id), !contains(replacement) else { return }
        windows[index] = replacement
    }

    public mutating func swap(_ a: WindowID, _ b: WindowID) {
        guard let i = windows.firstIndex(of: a), let j = windows.firstIndex(of: b) else { return }
        windows.swapAt(i, j)
    }

    public mutating func prune(keeping ids: Set<WindowID>) {
        remapWindows { ids.contains($0) ? $0 : nil }
    }

    /// Updates saved cards in place and drops cards without a replacement.
    mutating func remapWindows(_ transform: (WindowID) -> WindowID?) {
        windows = windows.compactMap(transform)
    }

    // MARK: Flipping

    /// Turns the deck until the window is in front; the cards keep their order round the deck.
    @discardableResult
    public mutating func bringToFront(_ id: WindowID) -> Bool {
        guard let i = windows.firstIndex(of: id), i > 0 else { return false }
        windows = Array(windows[i...] + windows[..<i])
        return true
    }

    /// Flips forward (+1: the nearest card comes to the front, the front card goes to the back) or
    /// back (-1: the last card comes to the front). Returns the new front card.
    public mutating func flip(by step: Int) -> WindowID? {
        guard windows.count > 1 else { return nil }
        let target = windows[(step % windows.count + windows.count) % windows.count]
        bringToFront(target)
        return target
    }
}
