import CoreGraphics
import Foundation

/// Follows one placement until the window is where it should be.
///
/// Apps do not always take the frame they are given: they may still be busy, put the window back
/// where they like it a moment later, or keep a minimum size or a character grid. AeroSpace
/// answers this by applying its layout again after every event; here a placement is read back
/// after it ran and applied again until the window is in place. Only an app that answered the
/// placement and keeps exactly the same wrong frame for a while counts as insisting: a size larger
/// than the cell refuses it, a frame inside the cell (size increments) is accepted.
public struct PlacementCheck: Sendable {
    public enum Goal: Equatable, Sendable {
        /// Fill this cell.
        case cell(CGRect)
        /// Stay parked: (nearly) off all of these displays.
        case parked(displays: [CGRect])
    }

    public enum Verdict: Equatable, Sendable {
        /// In place.
        case settled
        /// Place it again and check after the next delay.
        case retry
        /// The app keeps the window inside its cell, a little smaller; leave it there.
        case accept
        /// The app keeps the window larger than its cell, e.g. at its minimum size.
        case refuse(CGSize)
        /// The app keeps the window somewhere else; leave it until the layout changes.
        case giveUp
    }

    /// AX and apps round frames; smaller differences are not differences.
    public static let tolerance: CGFloat = 2
    /// Delay before each check, counted from the end of the placement it follows. Their number
    /// bounds the attempts.
    public static let delays: [TimeInterval] = [0.1, 0.2, 0.3, 0.5, 1.0]
    /// How long an app has to keep the same wrong frame before it counts as insisting, so a slow
    /// app that has not caught up yet is not mistaken for one that refuses its cell.
    public static let insistence: TimeInterval = 0.75

    public let goal: Goal
    public private(set) var attempts = 0
    /// The wrong frame the app keeps answering with, and since when.
    private var kept: (frame: CGRect, since: Date)?

    public init(_ goal: Goal) {
        self.goal = goal
    }

    /// Delay before the next check; nil once every attempt is used.
    public var nextDelay: TimeInterval? {
        attempts < Self.delays.count ? Self.delays[attempts] : nil
    }

    /// Judges the frame read after the latest placement (nil when it could not be read).
    /// `answered` is false when the app did not answer that placement in time: it may still apply
    /// it later, so the frame read now says nothing about what the app accepts.
    public mutating func check(_ actual: CGRect?, answered: Bool, at now: Date) -> Verdict {
        attempts += 1
        let isLast = attempts >= Self.delays.count
        guard let actual else { return isLast ? .giveUp : .retry }
        switch goal {
        case .parked(let displays):
            if ParkingGeometry.looksParked(actual, displays: displays) { return .settled }
            return isLast ? .giveUp : .retry
        case .cell(let cell):
            if Self.matches(actual, cell) { return .settled }
            let inside = cell.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(actual)
            if answered, let kept, Self.matches(actual, kept.frame) {
                if now.timeIntervalSince(kept.since) >= Self.insistence {
                    if inside { return .accept }
                    if actual.width > cell.width + Self.tolerance || actual.height > cell.height + Self.tolerance {
                        return .refuse(actual.size)
                    }
                }
            } else {
                kept = answered ? (actual, now) : nil
            }
            if !isLast { return .retry }
            return inside ? .accept : .giveUp
        }
    }

    /// Same frame up to rounding.
    public static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }
}

/// Limits how often a window that moves on its own is put back into place, so an app that keeps
/// resizing its window (a player fitting its video, say) is not fought forever.
public struct CorrectionBudget: Sendable {
    public static let limit = 3
    public static let window: TimeInterval = 10

    private var spent: [Date] = []

    public init() {}

    /// Uses one correction if any is left in the current window.
    public mutating func spend(at now: Date) -> Bool {
        spent.removeAll { now.timeIntervalSince($0) >= Self.window }
        guard spent.count < Self.limit else { return false }
        spent.append(now)
        return true
    }
}
