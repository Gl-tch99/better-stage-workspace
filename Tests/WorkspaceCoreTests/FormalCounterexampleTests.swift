import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

@Suite("Z3 Formal Invariant Regressions")
struct FormalCounterexampleTests {

    // Z3 Counterexample #1: BSPTree.fit must propagate nested subtree ratio clamp (0.9) in collectMinimums
    // so refusing child A inside ((A|B)|C) receives at least minA without falling into refusal loops.
    @Test func z3Counterexample_bspFitNestedRatioClampUnderAllocatesRefusingWindow() {
        let area = CGRect(x: 0, y: 0, width: 401, height: 800)
        let gap: CGFloat = 8
        let a = WindowID(1), b = WindowID(2), c = WindowID(3)
        let root = BSPNode.split(.horizontal, ratio: 0.25,
                                 .split(.horizontal, ratio: 0.5, .leaf(a), .leaf(b)),
                                 .leaf(c))
        var tree = BSPTree(root: root)
        let minA: CGFloat = 101 // Easily fits in 401pt wide area!
        let changed = tree.fit(minimums: [a: CGSize(width: minA, height: 100)], in: area, gap: gap)
        #expect(changed)
        let actualA = tree.frame(of: a, in: area, gap: gap)!
        #expect(actualA.width >= minA)
    }
}
