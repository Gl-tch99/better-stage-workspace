import CoreGraphics
import Testing
@testable import WorkspaceCore

@Suite("Drag gestures")
struct DragGestureTests {
    let start = CGRect(x: 100, y: 100, width: 400, height: 300)
    let titleBar = CGPoint(x: 300, y: 112)
    let rightEdge = CGPoint(x: 502, y: 250)
    let bottomRightCorner = CGPoint(x: 498, y: 398)

    @Test func edgesAreThoseWhoseResizeAreaHoldsThePoint() {
        #expect(DragGesture.edges(at: titleBar, of: start).isEmpty)
        #expect(DragGesture.edges(at: rightEdge, of: start) == [.right])
        #expect(DragGesture.edges(at: CGPoint(x: 92, y: 250), of: start) == [.left])
        #expect(DragGesture.edges(at: bottomRightCorner, of: start) == [.right, .down])
        // Beside the window, not along its edge.
        #expect(DragGesture.edges(at: CGPoint(x: 502, y: 600), of: start).isEmpty)
    }

    @Test func nothingIsDecidedBeforeTheFrameChanges() {
        #expect(DragGesture.classify(start: start, grab: rightEdge, current: start) == nil)
        #expect(DragGesture.classify(start: start, grab: titleBar, current: start.offsetBy(dx: 1, dy: 1)) == nil)
    }

    @Test func aWindowGrabbedInsideOnlyMoves() {
        #expect(DragGesture.classify(start: start, grab: titleBar, current: start.offsetBy(dx: 80, dy: 30)) == .move)
        // macOS tiling it against the screen edge on the way changes its size: still a move.
        let tiled = CGRect(x: 0, y: 30, width: 720, height: 900)
        #expect(DragGesture.classify(start: start, grab: titleBar, current: tiled) == .move)
    }

    @Test func anEdgeGrabResizesOnlyThatEdge() {
        let wider = CGRect(x: 100, y: 100, width: 520, height: 300)
        #expect(DragGesture.classify(start: start, grab: rightEdge, current: wider) == .resize([.right]))
        // An app keeping its aspect ratio changes its height too; only the dragged edge counts.
        let keptAspect = CGRect(x: 100, y: 100, width: 520, height: 390)
        #expect(DragGesture.classify(start: start, grab: rightEdge, current: keptAspect) == .resize([.right]))
        // A corner moves both of its edges, or one at a time.
        let both = CGRect(x: 100, y: 100, width: 450, height: 350)
        #expect(DragGesture.classify(start: start, grab: bottomRightCorner, current: both) == .resize([.right, .down]))
        #expect(DragGesture.classify(start: start, grab: bottomRightCorner, current: wider) == .resize([.right]))
    }

    @Test func aWindowThatMovesWholeIsNotResizedWhereverItWasGrabbed() {
        // Grabbed at the top, where the title bar meets the edge, and moved.
        let top = CGPoint(x: 300, y: 102)
        #expect(DragGesture.classify(start: start, grab: top, current: start.offsetBy(dx: 0, dy: 60)) == .move)
        // Both ends of one side moved: the system or the app resized it, not the pointer.
        let zoomed = CGRect(x: 60, y: 100, width: 520, height: 300)
        #expect(DragGesture.classify(start: start, grab: rightEdge, current: zoomed) == .move)
    }

    @Test func aPressMayBeOnAnyWindowWithinReachUntilOneInFrontHoldsThePoint() {
        // Two tiles 8 pt apart, 1 in front, and 3 behind 2.
        let one = ScreenWindow(id: 1, layer: 0, frame: CGRect(x: 0, y: 0, width: 500, height: 600), alpha: 1)
        let two = ScreenWindow(id: 2, layer: 0, frame: CGRect(x: 508, y: 0, width: 500, height: 600), alpha: 1)
        let three = ScreenWindow(id: 3, layer: 0, frame: CGRect(x: 600, y: 0, width: 400, height: 600), alpha: 1)
        let menu = ScreenWindow(id: 4, layer: 25, frame: CGRect(x: 0, y: 0, width: 1000, height: 600), alpha: 1)
        let windows = [menu, one, two, three]
        // In the gap: whichever edge moves is the one the user grabbed.
        #expect(DragGesture.pressed(at: CGPoint(x: 504, y: 300), in: windows).map(\.id) == [1, 2])
        // Inside 2 near its left edge, still within reach of 1's right edge.
        #expect(DragGesture.pressed(at: CGPoint(x: 509, y: 300), in: windows).map(\.id) == [1, 2])
        // Well inside 2: only 2, never 3 behind it.
        #expect(DragGesture.pressed(at: CGPoint(x: 700, y: 300), in: windows).map(\.id) == [2])
        #expect(DragGesture.pressed(at: CGPoint(x: 700, y: 900), in: windows).isEmpty)
    }
}
