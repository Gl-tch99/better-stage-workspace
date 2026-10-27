import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
private let gap: CGFloat = 10
private func w(_ n: UInt32) -> WindowID { WindowID(n) }

/// 1 on the left, 2 above 3 on the right.
private func threeWindowTree() -> BSPTree {
    var tree = BSPTree()
    tree.insert(w(1), splitting: nil, in: area, gap: gap)
    tree.insert(w(2), splitting: w(1), in: area, gap: gap)
    tree.insert(w(3), splitting: w(2), in: area, gap: gap)
    return tree
}

@Suite("BSP tree")
struct BSPTreeTests {
    @Test func aWindowCanTakeAnySideOfAnotherOnesCell() {
        var tree = threeWindowTree()
        tree.remove(w(3))
        tree.insert(w(3), beside: w(1), on: .left)
        let frames = tree.frames(in: area, gap: gap)
        // 1's half is split side by side, 3 first.
        #expect(frames[w(3)] == CGRect(x: 0, y: 0, width: 242.5, height: 600))
        #expect(frames[w(1)] == CGRect(x: 252.5, y: 0, width: 242.5, height: 600))
        #expect(frames[w(2)] == CGRect(x: 505, y: 0, width: 495, height: 600))
        var below = threeWindowTree()
        below.remove(w(2))
        below.insert(w(2), beside: w(1), on: .down)
        #expect(below.frames(in: area, gap: gap)[w(2)] == CGRect(x: 0, y: 305, width: 495, height: 295))
        // Already in the tree, or no such target: nothing changes.
        var unchanged = threeWindowTree()
        unchanged.insert(w(1), beside: w(2), on: .up)
        unchanged.insert(w(9), beside: w(8), on: .up)
        #expect(unchanged == threeWindowTree())
    }

    @Test func aWindowCanTakeAWholeSideOfTheArea() {
        var tree = threeWindowTree()
        tree.remove(w(3))
        tree.insert(w(3), along: .down)
        let frames = tree.frames(in: area, gap: gap)
        #expect(frames[w(3)] == CGRect(x: 0, y: 305, width: 1000, height: 295))
        #expect(frames[w(1)] == CGRect(x: 0, y: 0, width: 495, height: 295))
        #expect(frames[w(2)] == CGRect(x: 505, y: 0, width: 495, height: 295))
        var left = BSPTree()
        left.insert(w(1), along: .left)
        left.insert(w(2), along: .left)
        #expect(left.windows == [w(2), w(1)])
    }

    @Test func splitsListEveryDividerOutermostFirst() {
        let splits = threeWindowTree().splits(in: area, gap: gap)
        #expect(splits.map(\.path) == [[], [true]])
        #expect(splits[0].divider == CGRect(x: 495, y: 0, width: 10, height: 600))
        #expect(splits[1].axis == .vertical)
        #expect(splits[1].divider == CGRect(x: 505, y: 295, width: 495, height: 10))
        var tree = threeWindowTree()
        let changed = tree.setRatio(at: [true], to: 0.25, in: area, gap: gap)
        #expect(changed)
        #expect(tree.frames(in: area, gap: gap)[w(2)]?.height == 147.5)
        let again = tree.setRatio(at: [true], to: 0.25, in: area, gap: gap)
        let onALeaf = tree.setRatio(at: [false], to: 0.3, in: area, gap: gap)
        #expect(!again && !onALeaf)
    }

    @Test func theFirstWindowFillsTheArea() {
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: area, gap: gap)
        #expect(tree.frames(in: area, gap: gap) == [w(1): area])
    }

    @Test func newWindowsSplitTheTargetInHalf() {
        let frames = threeWindowTree().frames(in: area, gap: gap)
        #expect(frames[w(1)] == CGRect(x: 0, y: 0, width: 495, height: 600))
        #expect(frames[w(2)] == CGRect(x: 505, y: 0, width: 495, height: 295))
        #expect(frames[w(3)] == CGRect(x: 505, y: 305, width: 495, height: 295))
    }

    @Test func splitsFollowTheLongerSideOfTheTargetCell() {
        // Cells stay wider than tall until the fourth split, which then stacks.
        let wide = CGRect(x: 0, y: 0, width: 3000, height: 500)
        var tree = BSPTree()
        for n: UInt32 in 1...5 { tree.insert(w(n), splitting: n > 1 ? w(n - 1) : nil, in: wide, gap: gap) }
        let frames = tree.frames(in: wide, gap: gap)
        #expect(frames[w(1)] == CGRect(x: 0, y: 0, width: 1495, height: 500))
        #expect(frames[w(2)] == CGRect(x: 1505, y: 0, width: 742.5, height: 500))
        #expect(frames[w(3)] == CGRect(x: 2257.5, y: 0, width: 366.25, height: 500))
        #expect(frames[w(4)] == CGRect(x: 2633.75, y: 0, width: 366.25, height: 245))
        #expect(frames[w(5)] == CGRect(x: 2633.75, y: 255, width: 366.25, height: 245))
    }

    @Test func aSquareCellIsSplitSideBySide() {
        let square = CGRect(x: 0, y: 0, width: 800, height: 800)
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: square, gap: gap)
        tree.insert(w(2), splitting: w(1), in: square, gap: gap)
        #expect(tree.frames(in: square, gap: gap)[w(2)] == CGRect(x: 405, y: 0, width: 395, height: 800))
    }

    @Test func theFirstSplitFollowsTheLongerSideOfTheArea() {
        let tall = CGRect(x: 0, y: 0, width: 600, height: 1000)
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: tall, gap: gap)
        tree.insert(w(2), splitting: w(1), in: tall, gap: gap)
        #expect(tree.frames(in: tall, gap: gap)[w(2)] == CGRect(x: 0, y: 505, width: 600, height: 495))
    }

    @Test func withoutATargetTheLargestCellIsSplit() {
        var tree = threeWindowTree()
        let split = tree.insert(w(4), splitting: nil, in: area, gap: gap)
        #expect(split == w(1))
        let frames = tree.frames(in: area, gap: gap)
        #expect(frames[w(1)] == CGRect(x: 0, y: 0, width: 495, height: 295))
        #expect(frames[w(4)] == CGRect(x: 0, y: 305, width: 495, height: 295))
    }

    @Test func removingAWindowGivesItsSpaceToTheSibling() {
        var tree = threeWindowTree()
        tree.remove(w(2))
        let frames = tree.frames(in: area, gap: gap)
        #expect(frames[w(3)] == CGRect(x: 505, y: 0, width: 495, height: 600))
        #expect(tree.windows == [w(1), w(3)])
        tree.remove(w(1))
        tree.remove(w(3))
        #expect(tree.isEmpty)
    }

    @Test func swappingExchangesCells() {
        var tree = threeWindowTree()
        let before = tree.frames(in: area, gap: gap)
        tree.swap(w(1), w(3))
        let after = tree.frames(in: area, gap: gap)
        #expect(after[w(1)] == before[w(3)])
        #expect(after[w(3)] == before[w(1)])
    }

    @Test func adjustingTheRatioGrowsTheGivenWindowAndStaysInRange() {
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: area, gap: gap)
        tree.insert(w(2), splitting: w(1), in: area, gap: gap)
        let grew = tree.adjustRatio(of: w(2), by: 0.05)
        #expect(grew)
        #expect(tree.frames(in: area, gap: gap)[w(2)]!.width > 495)
        for _ in 0..<40 { tree.adjustRatio(of: w(2), by: 0.05) }
        let width = tree.frames(in: area, gap: gap)[w(2)]!.width
        #expect(abs(width - 990 * BSPTree.ratioRange.upperBound) < 0.001)

        var single = BSPTree()
        single.insert(w(1), splitting: nil, in: area, gap: gap)
        let singleChanged = single.adjustRatio(of: w(1), by: 0.05)
        #expect(!singleChanged)
    }

    @Test func fittingMinimumsMovesTheSplitLinesTowardTheNeighbours() {
        var tree = threeWindowTree()
        let changed = tree.fit(minimums: [w(2): CGSize(width: 700, height: 400)], in: area, gap: gap)
        #expect(changed)
        let frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(1)]!.width - 290) < 0.001)
        #expect(abs(frames[w(2)]!.width - 700) < 0.001)
        #expect(abs(frames[w(2)]!.height - 400) < 0.001)
        #expect(abs(frames[w(3)]!.height - 190) < 0.001)
        let again = tree.fit(minimums: [w(2): CGSize(width: 700, height: 400)], in: area, gap: gap)
        #expect(!again)
    }

    @Test func fittingKeepsTheNeighboursMinimumsAndSharesAShortfall() {
        var tree = threeWindowTree()
        tree.fit(minimums: [w(1): CGSize(width: 400, height: 0), w(2): CGSize(width: 550, height: 0)], in: area, gap: gap)
        #expect(abs(tree.frames(in: area, gap: gap)[w(1)]!.width - 440) < 0.001)

        // 400 + 700 is more than the 990 pt there are: each side falls short by its share.
        tree.fit(minimums: [w(1): CGSize(width: 400, height: 0), w(3): CGSize(width: 700, height: 0)], in: area, gap: gap)
        let frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(1)]!.width - 360) < 0.001)
        #expect(abs(frames[w(3)]!.width - 630) < 0.001)
    }

    @Test func fittingLeavesNeighboursTheSmallestShare() {
        var tree = threeWindowTree()
        tree.fit(minimums: [w(2): CGSize(width: 2000, height: 0)], in: area, gap: gap)
        #expect(abs(tree.frames(in: area, gap: gap)[w(1)]!.width - 990 * BSPTree.ratioRange.lowerBound) < 0.001)
    }

    @Test func draggingAnEdgeMovesTheMatchingSplitLine() {
        var tree = threeWindowTree()
        // Right edge of window 1 dragged to x = 600.
        let movedRight = tree.resize(w(1), to: CGRect(x: 0, y: 0, width: 600, height: 600), in: area, gap: gap)
        #expect(movedRight)
        var frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(1)]!.maxX - 600) < 0.001)
        #expect(abs(frames[w(2)]!.minX - 610) < 0.001)
        // Bottom edge of window 2 dragged to y = 200 changes only the vertical split.
        let two = frames[w(2)]!
        let movedBottom = tree.resize(w(2), to: CGRect(x: two.minX, y: 0, width: two.width, height: 200), in: area, gap: gap)
        #expect(movedBottom)
        frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(2)]!.maxY - 200) < 0.001)
        #expect(abs(frames[w(3)]!.minY - 210) < 0.001)
        #expect(abs(frames[w(1)]!.maxX - 600) < 0.001)
        // Left edge of window 3 dragged to x = 400 moves the outer split again.
        let three = frames[w(3)]!
        let movedLeft = tree.resize(w(3), to: CGRect(x: 400, y: three.minY, width: three.maxX - 400, height: three.height), in: area, gap: gap)
        #expect(movedLeft)
        #expect(abs(tree.frames(in: area, gap: gap)[w(1)]!.maxX - 390) < 0.001)
    }

    @Test func onlyTheGivenEdgesMoveTheirSplitLines() {
        var tree = threeWindowTree()
        // Window 2's bottom edge sits short of its cell (a snapped height); only its left edge is dragged.
        let moved = tree.resize(w(2), edges: [.left], to: CGRect(x: 405, y: 0, width: 595, height: 280), in: area, gap: gap)
        #expect(moved)
        let frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(1)]!.maxX - 395) < 0.001)
        #expect(frames[w(3)]!.minY == 305)
    }

    @Test func movedEdgesAreTheOnesThatLeftTheirStart() {
        let start = CGRect(x: 505, y: 0, width: 495, height: 280)
        #expect(FrameMath.movedEdges(from: start, to: CGRect(x: 405, y: 0, width: 595, height: 280)) == [.left])
        #expect(FrameMath.movedEdges(from: start, to: CGRect(x: 505, y: 0, width: 400, height: 300)) == [.right, .down])
        #expect(FrameMath.movedEdges(from: start, to: CGRect(x: 505, y: -50, width: 495, height: 330)) == [.up])
        // Rounding is not a move.
        #expect(FrameMath.movedEdges(from: start, to: start.offsetBy(dx: 1, dy: -1)).isEmpty)
    }

    @Test func movingALineLeavesTheLinesBeyondItInPlace() {
        // 1, 2 and 3 side by side: 2 and 3 share the right half.
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: area, gap: gap)
        tree.insert(w(2), beside: w(1), on: .right)
        tree.insert(w(3), beside: w(2), on: .right)
        let before = tree.frames(in: area, gap: gap)
        // The right edge of 1 dragged to x = 600: only 2, on the other side of that line, shrinks.
        tree.resize(w(1), edges: [.right], to: CGRect(x: 0, y: 0, width: 600, height: 600), in: area, gap: gap)
        var frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(1)]!.maxX - 600) < 0.001)
        #expect(abs(frames[w(2)]!.minX - 610) < 0.001)
        #expect(abs(frames[w(2)]!.maxX - before[w(2)]!.maxX) < 0.001)
        #expect(abs(frames[w(3)]!.minX - before[w(3)]!.minX) < 0.001)
        // The same for a split line dragged by its handle.
        tree.setRatio(at: [], to: 0.25, in: area, gap: gap)
        frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(1)]!.width - 247.5) < 0.001)
        #expect(abs(frames[w(3)]!.minX - before[w(3)]!.minX) < 0.001)
        // Pushed past it, the line beyond gives way as far as it has to.
        tree.setRatio(at: [], to: 0.9, in: area, gap: gap)
        frames = tree.frames(in: area, gap: gap)
        #expect(abs(frames[w(2)]!.width - (frames[w(2)]!.width + frames[w(3)]!.width) * 0.1) < 0.001)
        #expect(frames[w(3)]!.minX > before[w(3)]!.minX)
    }

    @Test func treesOfTheSameShapeDifferOnlyInTheirLines() {
        var tree = threeWindowTree()
        tree.adjustRatio(of: w(1), by: 0.2)
        #expect(tree.hasSameShape(as: threeWindowTree()))
        tree.swap(w(1), w(2))
        #expect(!tree.hasSameShape(as: threeWindowTree()))
    }

    @Test func rotatingTurnsTheSubtreeClockwise() {
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: area, gap: gap)
        tree.insert(w(2), splitting: w(1), in: area, gap: gap)
        let rotatedOnce = tree.rotate(around: w(1))
        #expect(rotatedOnce)
        var frames = tree.frames(in: area, gap: gap)
        #expect(frames[w(1)] == CGRect(x: 0, y: 0, width: 1000, height: 295))
        #expect(frames[w(2)] == CGRect(x: 0, y: 305, width: 1000, height: 295))
        let rotatedTwice = tree.rotate(around: w(1))
        #expect(rotatedTwice)
        frames = tree.frames(in: area, gap: gap)
        #expect(frames[w(2)] == CGRect(x: 0, y: 0, width: 495, height: 600))
        #expect(frames[w(1)] == CGRect(x: 505, y: 0, width: 495, height: 600))
    }

    @Test func balancingResetsEverySplit() {
        var tree = threeWindowTree()
        tree.adjustRatio(of: w(1), by: 0.2)
        tree.adjustRatio(of: w(3), by: 0.2)
        tree.balance()
        #expect(tree.frames(in: area, gap: gap) == threeWindowTree().frames(in: area, gap: gap))
    }

    @Test func pruningDropsUnknownWindowsAndCollapsesTheirSplits() {
        var tree = threeWindowTree()
        tree.prune(keeping: [w(1), w(3)])
        #expect(tree.windows == [w(1), w(3)])
        #expect(tree.frames(in: area, gap: gap)[w(3)] == CGRect(x: 505, y: 0, width: 495, height: 600))
    }

    @Test func treesSurviveAJSONRoundTrip() throws {
        var tree = threeWindowTree()
        tree.adjustRatio(of: w(1), by: 0.1)
        let data = try JSONEncoder().encode(tree)
        #expect(try JSONDecoder().decode(BSPTree.self, from: data) == tree)
    }

    @Test func zeroGapTilesEdgeToEdge() {
        var tree = BSPTree()
        tree.insert(w(1), splitting: nil, in: area, gap: 0)
        tree.insert(w(2), splitting: w(1), in: area, gap: 0)
        let frames = tree.frames(in: area, gap: 0)
        #expect(frames[w(1)]!.maxX == frames[w(2)]!.minX)
    }
}

@Suite("Directional neighbours")
struct NeighbourTests {
    let frames: [WindowID: CGRect] = [
        WindowID(1): CGRect(x: 0, y: 0, width: 495, height: 600),
        WindowID(2): CGRect(x: 505, y: 0, width: 495, height: 295),
        WindowID(3): CGRect(x: 505, y: 305, width: 495, height: 295),
    ]

    @Test func picksTheClosestWindowInTheDirection() {
        #expect(FrameMath.neighbor(of: WindowID(1), in: frames, toward: .right) == WindowID(2))
        #expect(FrameMath.neighbor(of: WindowID(3), in: frames, toward: .left) == WindowID(1))
        #expect(FrameMath.neighbor(of: WindowID(3), in: frames, toward: .up) == WindowID(2))
        #expect(FrameMath.neighbor(of: WindowID(2), in: frames, toward: .down) == WindowID(3))
        #expect(FrameMath.neighbor(of: WindowID(1), in: frames, toward: .left) == nil)
    }

    @Test func equallyCloseWindowsGoToTheMostRecentlyFocused() {
        // 2 and 3 are the same distance to the right of 1.
        #expect(FrameMath.neighbor(of: WindowID(1), in: frames, toward: .right, recentFirst: [WindowID(3), WindowID(2)]) == WindowID(3))
        #expect(FrameMath.neighbor(of: WindowID(1), in: frames, toward: .right, recentFirst: [WindowID(2), WindowID(3)]) == WindowID(2))
    }
}
