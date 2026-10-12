import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private let cell = CGRect(x: 916, y: 42, width: 672, height: 946)
private let display = CGRect(x: 0, y: 0, width: 1600, height: 1000)
private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

/// Feeds the frames read after successive placements at the scheduled check times and collects
/// the verdicts until one is final.
private func verdicts(_ frames: [CGRect?], goal: PlacementCheck.Goal = .cell(cell),
                      answered: Bool = true) -> [PlacementCheck.Verdict] {
    var check = PlacementCheck(goal)
    var now = t0
    var result: [PlacementCheck.Verdict] = []
    for frame in frames {
        guard let delay = check.nextDelay else { break }
        now += delay
        let verdict = check.check(frame, answered: answered, at: now)
        result.append(verdict)
        if verdict != .retry { break }
    }
    return result
}

@Suite("Placement checks")
struct PlacementCheckTests {
    @Test func aWindowInItsCellIsSettled() {
        #expect(verdicts([cell]) == [.settled])
        // AX and apps round frames.
        #expect(verdicts([cell.insetBy(dx: 0.5, dy: 1)]) == [.settled])
    }

    @Test func anAppThatPutsItsWindowBackIsPlacedAgain() {
        // Restores its saved frame right after the placement, then keeps the cell.
        let saved = CGRect(x: 640, y: 340, width: 500, height: 300)
        #expect(verdicts([saved, cell]) == [.retry, .settled])
    }

    @Test func aSlowAppIsNotMistakenForARefusal() {
        // Still reports its old, larger frame for a while, then catches up.
        let old = CGRect(x: 236, y: 42, width: 1352, height: 946)
        #expect(verdicts([old, old, old, cell]) == [.retry, .retry, .retry, .settled])
    }

    @Test func aMinimumSizeRefusesTheCellOnceTheAppInsists() {
        let minimum = CGRect(x: 916, y: 42, width: 900, height: 946)
        let result = verdicts(Array(repeating: minimum, count: 5))
        #expect(result == [.retry, .retry, .retry, .refuse(CGSize(width: 900, height: 946))])
    }

    @Test func aCharacterGridInsideTheCellIsAccepted() {
        let snapped = CGRect(x: 916, y: 42, width: 672, height: 925)
        #expect(verdicts(Array(repeating: snapped, count: 5)) == [.retry, .retry, .retry, .accept])
    }

    @Test func unansweredPlacementsNeverCountAsRefusals() {
        // The app did not answer in time; it may still apply the queued placement later.
        let old = CGRect(x: 236, y: 42, width: 1352, height: 946)
        #expect(verdicts(Array(repeating: old, count: 5), answered: false) == [.retry, .retry, .retry, .retry, .giveUp])
    }

    @Test func anAppThatKeepsMovingTheWindowIsLeftAloneEventually() {
        let frames = (0..<5).map { CGRect(x: 900 + CGFloat($0) * 10, y: 42, width: 700, height: 946) }
        #expect(verdicts(frames) == [.retry, .retry, .retry, .retry, .giveUp])
        // Wandering inside the cell is left where it ended.
        let inside = (0..<5).map { CGRect(x: 916, y: 42 + CGFloat($0) * 5, width: 600, height: 900) }
        #expect(verdicts(inside) == [.retry, .retry, .retry, .retry, .accept])
    }

    @Test func aWindowThatCannotBeReadIsRetriedThenLeftAlone() {
        #expect(verdicts([nil, nil, nil, nil, nil]) == [.retry, .retry, .retry, .retry, .giveUp])
    }

    @Test func parkedWindowsOnlyNeedToBeOffScreen() {
        let goal = PlacementCheck.Goal.parked(displays: [display])
        // macOS keeps part of the title bar on screen: a sliver still counts as parked.
        let clamped = CGRect(x: 1599, y: 892, width: 640, height: 420)
        #expect(verdicts([clamped], goal: goal) == [.settled])
        let back = CGRect(x: 400, y: 100, width: 640, height: 420)
        #expect(verdicts([back, clamped], goal: goal) == [.retry, .settled])
        #expect(verdicts(Array(repeating: back, count: 5), goal: goal) == [.retry, .retry, .retry, .retry, .giveUp])
    }

    @Test func checksStopAfterTheLastAttempt() {
        var check = PlacementCheck(.cell(cell))
        var now = t0
        var count = 0
        while let delay = check.nextDelay {
            now += delay
            _ = check.check(cell.offsetBy(dx: 50, dy: 0), answered: true, at: now)
            count += 1
        }
        #expect(count == PlacementCheck.delays.count)
    }
}

@Suite("Correction budget")
struct CorrectionBudgetTests {
    @Test func correctionsAreLimitedThenRecover() {
        var budget = CorrectionBudget()
        let offsets: [TimeInterval] = [0, 1, 2, 3, CorrectionBudget.window, CorrectionBudget.window + 0.5]
        let allowed = offsets.map { budget.spend(at: t0 + $0) }
        // Three corrections, then none until the oldest ages out of the window.
        #expect(allowed == [true, true, true, false, true, false])
    }
}
