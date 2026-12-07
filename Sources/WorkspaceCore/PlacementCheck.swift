import CoreGraphics
import Foundation

public struct PlacementCheck: Sendable {
    public enum Goal: Equatable, Sendable { case cell(CGRect), parked(displays: [CGRect]) }
    public enum Verdict: Equatable, Sendable { case settled, retry, accept, refuse(CGSize), giveUp }

    public static let tolerance: CGFloat = 2
    public static let delays: [TimeInterval] = [0.1, 0.2, 0.3, 0.5, 1.0]
    public static let insistence: TimeInterval = 0.75

    public let goal: Goal
    public private(set) var attempts = 0
    private var kept: (frame: CGRect, since: Date)?

    public init(_ goal: Goal) { self.goal = goal }
    public var nextDelay: TimeInterval? { attempts < Self.delays.count ? Self.delays[attempts] : nil }

    public mutating func check(_ actual: CGRect?, answered: Bool, at now: Date) -> Verdict {
        attempts += 1
        let isLast = attempts >= Self.delays.count
        guard let actual else { return isLast ? .giveUp : .retry }
        switch goal {
        case .parked(let displays):
            return ParkingGeometry.looksParked(actual, displays: displays) ? .settled : (isLast ? .giveUp : .retry)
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
            return !isLast ? .retry : (inside ? .accept : .giveUp)
        }
    }

    public static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }
}

public struct CorrectionBudget: Sendable {
    public static let limit = 3
    public static let window: TimeInterval = 10
    private var spent: [Date] = []
    public init() {}

    public mutating func spend(at now: Date) -> Bool {
        spent.removeAll { now.timeIntervalSince($0) >= Self.window }
        guard spent.count < Self.limit else { return false }
        spent.append(now)
        return true
    }
}
