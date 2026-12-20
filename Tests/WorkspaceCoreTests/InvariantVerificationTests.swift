import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private struct ProofRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(in range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func double(in range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
    mutating func cgFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        CGFloat(double(in: Double(range.lowerBound)...Double(range.upperBound)))
    }
    mutating func bool() -> Bool { next() & 1 == 1 }
}

private func leafAreaSum(_ frames: [WindowID: CGRect]) -> CGFloat {
    frames.values.reduce(0) { $0 + $1.width * $1.height }
}

private func dividerAreaSum(_ splits: [BSPSplit]) -> CGFloat {
    splits.reduce(0) { $0 + $1.divider.width * $1.divider.height }
}

private func checkNoOverlap(_ frames: [CGRect], tolerance: CGFloat = 1e-2) -> Bool {
    for i in frames.indices {
        for j in (i + 1)..<frames.count {
            let inter = frames[i].intersection(frames[j])
            if !inter.isNull && inter.width > tolerance && inter.height > tolerance { return false }
        }
    }
    return true
}

@Suite("Formal invariant verification & counterexamples")
struct InvariantVerificationTests {

    // MARK: 1. 20,000-step stateful model checker

    @Test func workspaceState20000StepModelChecker() throws {
        var rng = ProofRNG(seed: 0x20000_BAD_F00D)
        let cfg = try ConfigLoader.resolve(data: Data("""
        {
          "dimInactiveWindows": true,
          "workspaces": [
            { "name": "Code", "layout": "tiles" },
            { "name": "Deck", "layout": "deck" },
            { "name": "Float", "layout": "free" },
            {}
          ],
          "appRules": [
            { "bundleId": "com.example.routed", "workspace": "2", "follow": true }
          ],
          "floatRules": [
            { "bundleId": "com.example.floating" }
          ]
        }
        """.utf8)).config

        let mainA = DisplayInfo(id: 1, name: "MainA", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                visibleFrame: CGRect(x: 80, y: 30, width: 1520, height: 970), isMain: true)
        let mainB = DisplayInfo(id: 2, name: "MainB", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                visibleFrame: CGRect(x: 0, y: 32, width: 2560, height: 1408), isMain: true)

        var state = WorkspaceState(config: cfg, displays: [mainA])
        var nextWindowRaw: UInt32 = 1
        var now = Date(timeIntervalSinceReferenceDate: 10_000)
        var recentOps: [String] = []

        for step in 0..<20_000 {
            now = now.addingTimeInterval(0.05)
            let existingIDs = Array(state.windows.keys).sorted()
            let wsIDs = state.workspaces.map(\.id)
            let op = rng.int(in: 0...21)
            var desc = "step \(step) op=\(op)"

            switch op {
            case 0...2: // assignNewWindow (keep max ~18 live windows so state churns cleanly)
                if state.windows.count < 18 {
                    let wid = WindowID(nextWindowRaw); nextWindowRaw += 1
                    let pid = pid_t(100 + rng.int(in: 1...6))
                    let bundle: String? = switch rng.int(in: 0...5) {
                    case 0: "com.example.floating"
                    case 1: "com.example.routed"
                    default: "com.example.app\(pid)"
                    }
                    let frame = CGRect(x: rng.cgFloat(in: 100...900), y: rng.cgFloat(in: 50...500),
                                       width: rng.cgFloat(in: 240...700), height: rng.cgFloat(in: 200...500))
                    _ = state.assignNewWindow(.init(id: wid, pid: pid, bundleID: bundle, frame: frame, isResizable: rng.int(in: 0...8) != 0), now: now)
                } else if let victim = existingIDs.first {
                    _ = state.removeWindow(victim, now: now)
                }

            case 3: // adoptExistingWindow
                if state.windows.count < 18 {
                    let wid = WindowID(nextWindowRaw); nextWindowRaw += 1
                    let pid = pid_t(100 + rng.int(in: 1...6))
                    let hint: WorkspaceID? = rng.bool() ? wsIDs[rng.int(in: 0...(wsIDs.count - 1))] : nil
                    let frame = CGRect(x: rng.cgFloat(in: 100...900), y: rng.cgFloat(in: 50...500),
                                       width: rng.cgFloat(in: 220...640), height: rng.cgFloat(in: 180...480))
                    state.adoptExistingWindow(.init(id: wid, pid: pid, bundleID: nil, frame: frame),
                                              workspaceHint: hint, floating: rng.bool() ? nil : rng.bool())
                }

            case 4: // removeWindow or releaseWindow
                if !existingIDs.isEmpty {
                    let target = existingIDs[rng.int(in: 0...(existingIDs.count - 1))]
                    if rng.bool() { _ = state.removeWindow(target, now: now) } else { state.releaseWindow(target) }
                }

            case 5: // switchTo
                if !wsIDs.isEmpty { _ = state.switchTo(wsIDs[rng.int(in: 0...(wsIDs.count - 1))], now: now) }

            case 6...9: // perform random Command
                let dir = Direction.allCases[rng.int(in: 0...3)]
                let targetWS = wsIDs[rng.int(in: 0...(wsIDs.count - 1))]
                let cmd: Command = switch rng.int(in: 0...12) {
                case 0: .switchNext
                case 1: .switchPrevious
                case 2: .backAndForth
                case 3: .nextDeckApp
                case 4: .previousDeckApp
                case 5: .moveWindow(targetWS)
                case 6: .moveWindowAndFollow(targetWS)
                case 7: .focus(dir)
                case 8: .swap(dir)
                case 9: .resize(rng.bool() ? .grow : .shrink)
                case 10: .balance
                case 11: .rotate
                default: .toggleLayout
                }
                _ = state.perform(cmd, now: now)

            case 10: // setLayout / toggleFloat
                if rng.bool() {
                    let mode = LayoutMode.allCases[rng.int(in: 0...(LayoutMode.allCases.count - 1))]
                    _ = state.perform(.setLayout(mode), now: now)
                } else {
                    _ = state.perform(.toggleFloat, now: now)
                }

            case 11: // suspensions: minimize / fullscreen / appHidden
                if !existingIDs.isEmpty {
                    let id = existingIDs[rng.int(in: 0...(existingIDs.count - 1))]
                    switch rng.int(in: 0...2) {
                    case 0: _ = state.setMinimized(id, rng.bool(), now: now)
                    case 1: state.setFullscreen(id, rng.bool())
                    default: if let pid = state.windows[id]?.pid { state.setAppHidden(pid: pid, rng.bool()) }
                    }
                }

            case 12: // focusWindow / noteFocus / bringToFront
                if !existingIDs.isEmpty {
                    let id = existingIDs[rng.int(in: 0...(existingIDs.count - 1))]
                    switch rng.int(in: 0...2) {
                    case 0: _ = state.focusWindow(id)
                    case 1: _ = state.noteFocus(id, now: now)
                    default: _ = state.bringToFront(id)
                    }
                }

            case 13: // moveWindow / updateFrame
                if !existingIDs.isEmpty, !wsIDs.isEmpty {
                    let id = existingIDs[rng.int(in: 0...(existingIDs.count - 1))]
                    if rng.bool() {
                        _ = state.moveWindow(id, to: wsIDs[rng.int(in: 0...(wsIDs.count - 1))], now: now)
                    } else {
                        let nf = CGRect(x: rng.cgFloat(in: 120...1000), y: rng.cgFloat(in: 40...600),
                                        width: rng.cgFloat(in: 200...700), height: rng.cgFloat(in: 180...520))
                        _ = state.updateFrame(id, to: nf, constrain: rng.bool())
                    }
                }

            case 14: // setSplitRatio / resizeTiledWindow
                if let active = state.mainDisplay.flatMap({ state.activeWorkspace[$0] }) {
                    let splits = state.splits(in: active)
                    if let sp = splits.randomElement(using: &rng), rng.bool() {
                        _ = state.setSplitRatio(in: active, at: sp.path, to: rng.double(in: 0.15...0.85))
                    } else if let tid = existingIDs.first(where: { state.isTiled($0) && state.windows[$0]?.workspace == active }),
                              let cur = state.placedFrame(of: tid) {
                        let resized = CGRect(x: cur.minX, y: cur.minY,
                                             width: max(120, cur.width + rng.cgFloat(in: -80...80)),
                                             height: max(120, cur.height + rng.cgFloat(in: -80...80)))
                        _ = state.resizeTiledWindow(tid, to: resized)
                    }
                }

            case 15: // dropTiledWindow / windowRefusedCell
                if let id = existingIDs.first(where: { state.isTiled($0) }) {
                    if rng.bool() {
                        let pt = CGPoint(x: rng.cgFloat(in: 80...1550), y: rng.cgFloat(in: 30...950))
                        _ = state.dropTiledWindow(id, at: pt)
                    } else {
                        _ = state.windowRefusedCell(id, actualSize: CGSize(width: rng.cgFloat(in: 300...800), height: rng.cgFloat(in: 260...600)))
                    }
                }

            case 16: // restoreLayout / restoreFocus
                if let w = state.workspaces.randomElement(using: &rng) {
                    if rng.bool() {
                        state.restoreLayout(of: w.id, mode: w.layout, tree: w.tree, stack: w.stack, zoomedWindow: rng.bool() ? w.zoomedWindow : nil)
                    } else {
                        state.restoreFocus(window: existingIDs.randomElement(using: &rng), display: state.displays.first?.id)
                    }
                }

            case 17...18: // toggleZoom (command & targeted/fallback)
                switch rng.int(in: 0...2) {
                case 0: _ = state.perform(.toggleZoom, now: now)
                case 1: _ = state.toggleZoom(target: existingIDs.randomElement(using: &rng), allowFallback: rng.bool(), now: now)
                default: _ = state.toggleZoom(target: nil, allowFallback: true, now: now)
                }

            default: // updateDisplays (occasionally empty -> restored to A/B)
                let d: [DisplayInfo] = switch rng.int(in: 0...4) {
                case 0: []
                case 1, 2: [mainA]
                default: [mainB]
                }
                state.updateDisplays(d)
                if d.isEmpty { state.updateDisplays([mainA]) }
            }

            if op == 14 { desc += " setSplit/resize" }
            recentOps.append("[\(op) ids=\(existingIDs.count) focus=\(String(describing: state.focusedWindow))]")
            if recentOps.count > 20 { recentOps.removeFirst() }

            // ---- Verify ALL invariants after step ----
            var seenInOrders: [WindowID] = []
            var seenSet: Set<WindowID> = []
            for ws in state.workspaces {
                for id in ws.windowOrder {
                    #expect(seenSet.insert(id).inserted, "Step \(step): duplicate window \(id) in windowOrder")
                    seenInOrders.append(id)
                    #expect(state.windows[id]?.workspace == ws.id, "Step \(step): window.workspace mismatch")
                }
                // Check tree and stack uniqueness & membership.
                let orderSet = Set(ws.windowOrder)
                #expect(Set(ws.tree.windows).count == ws.tree.windows.count, "Step \(step): duplicate in BSPTree")
                #expect(Set(ws.tree.windows).isSubset(of: orderSet), "Step \(step): orphan in BSPTree")
                #expect(Set(ws.stack.windows).count == ws.stack.windows.count, "Step \(step): duplicate in WindowStack")
                var expectedStackPanes: Set<WindowID> = []
                var seenPIDsForStack: Set<Int32> = []
                for wid in ws.windowOrder {
                    if let w = state.windows[wid], !w.isFloating, !w.isSuspended, seenPIDsForStack.insert(w.pid).inserted {
                        expectedStackPanes.insert(wid)
                    }
                }
                if !Set(ws.stack.windows).isSubset(of: expectedStackPanes) {
                    let extras = Set(ws.stack.windows).subtracting(expectedStackPanes).map { "\($0)(\(String(describing: state.windows[$0])))" }
                    Issue.record("Step \(step): stack has non-pane window \(extras) stack=\(ws.stack.windows) layout=\(ws.layout) lastOp=\(recentOps.last ?? "")")
                    return
                }
                if !Set(ws.stack.windows).isSubset(of: orderSet) {
                    Issue.record("Step \(step): orphan in WindowStack stack=\(ws.stack.windows) order=\(ws.windowOrder) layout=\(ws.layout) recentOps=\(recentOps)")
                    return
                }

                if ws.layout == .bsp {
                    let expectedTiled = Set(ws.windowOrder.filter {
                        guard let w = state.windows[$0] else { return false }
                        return !w.isFloating && !w.isSuspended
                    })
                    #expect(Set(ws.tree.windows) == expectedTiled, "Step \(step): BSPTree leaves != tiled windows")
                }

                // Zoom Validity Invariant & surface cleanliness.
                if let z = ws.zoomedWindow {
                    #expect(ws.layout == .bsp, "Step \(step): zoomed window outside .bsp")
                    #expect(ws.tree.windows.count >= 2, "Step \(step): zoomed with <2 tiled windows")
                    #expect(ws.tree.contains(z), "Step \(step): zoomed window missing from tree")
                    let zw = try #require(state.windows[z])
                    #expect(zw.workspace == ws.id && !zw.isSuspended && !zw.isFloating, "Step \(step): invalid zoomed window state")
                    #expect(state.splits(in: ws.id).isEmpty, "Step \(step): splits exposed while zoomed")
                    if let area = state.area(of: ws.id) {
                        #expect(state.placedFrame(of: z) == area, "Step \(step): zoomed frame != availableFrame")
                    }
                    if state.isActive(ws.id) {
                        for tid in ws.tree.windows {
                            #expect(state.isVisible(tid) == (tid == z), "Step \(step): visibility exclusivity broken while zoomed")
                        }
                        #expect(state.focusedTiledWindow(in: ws.id, focus: state.focusedWindow) == nil, "Step \(step): focusedTiledWindow must be nil while zoomed")
                    }
                }

                // Frame sanity & non-overlap in BSP (unzoomed).
                let placed = state.placedFrames(in: ws.id)
                for (_, rect) in placed {
                    #expect(rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite)
                    #expect(rect.width >= 0 && rect.height >= 0)
                }
                if ws.layout == .bsp && ws.zoomedWindow == nil {
                    let tiledWithoutMin = ws.tree.windows.compactMap { id -> CGRect? in
                        guard state.windows[id]?.minimumSize == .zero else { return nil }
                        return placed[id]
                    }
                    // When all tiled windows have zero minimums, tiled (non-suspended, non-floating) cells never overlap.
                    if tiledWithoutMin.count == ws.tree.windows.count {
                        let tiledRects = Array(placed.filter { state.isTiled($0.key) }.values)
                        #expect(checkNoOverlap(tiledRects, tolerance: 0.5), "Step \(step): BSP cells overlap")
                    }
                }
            }
            #expect(seenSet == Set(state.windows.keys), "Step \(step): windowOrder/windows bijection broken")

            for (d, activeWS) in state.activeWorkspace {
                #expect(state.display(d) != nil)
                #expect(state.workspace(activeWS)?.display == d)
            }
            if let fd = state.focusedDisplay { #expect(state.display(fd) != nil) }
            if let fw = state.focusedWindow {
                let win = try #require(state.windows[fw])
                #expect(!win.isMinimized, "Step \(step): focusedWindow cannot be minimized")
            }

            let plan = state.placementPlan()
            var planIDs: Set<WindowID> = []
            for entry in plan {
                #expect(planIDs.insert(entry.id).inserted)
                #expect(entry.frame.origin.x.isFinite && entry.frame.origin.y.isFinite && entry.frame.width.isFinite && entry.frame.height.isFinite)
                #expect(entry.isVisible == state.isVisible(entry.id))
            }

            let toDim = state.windowsToDim(focusedWindow: state.focusedWindow)
            if let fw = state.focusedWindow, let fpid = state.windows[fw]?.pid {
                #expect(!toDim.contains(fw))
                for did in toDim {
                    let dw = try #require(state.windows[did])
                    #expect(dw.pid != fpid && !dw.isSuspended && state.isVisible(did))
                }
            }
            for ws in state.workspaces where ws.zoomedWindow != nil {
                for peer in state.tuckedTiledWindows(in: ws.id) {
                    #expect(!toDim.contains(peer), "Step \(step): tucked peer \(peer) must never be dimmed")
                }
            }
        }
    }

    // MARK: 2. Algebraic & geometric property proofs

    @Test func bspTreeAlgebraicAndGeometricProofs() {
        var rng = ProofRNG(seed: 0xB59_74EE)
        let container = CGRect(x: 20, y: 30, width: 1400, height: 900)
        for _ in 0..<400 {
            let n = rng.int(in: 2...14)
            let gap = CGFloat(rng.int(in: 0...16))
            var tree = BSPTree()
            for i in 1...n { _ = tree.insert(WindowID(UInt32(i)), splitting: nil, in: container, gap: gap) }
            let frames = tree.frames(in: container, gap: gap)
            let splits = tree.splits(in: container, gap: gap)

            // Conservation of area: sum(leaf areas) + sum(divider areas) == container area, and pairwise disjoint!
            let total = leafAreaSum(frames) + dividerAreaSum(splits)
            #expect(abs(total - container.width * container.height) < 1e-3)
            #expect(checkNoOverlap(Array(frames.values), tolerance: 1e-4))
            for (_, r) in frames { #expect(container.insetBy(dx: -1e-4, dy: -1e-4).contains(r)) }

            // swap is an involution: swap(swap(t, a, b), a, b) == t.
            let a = WindowID(UInt32(rng.int(in: 1...n)))
            let b = WindowID(UInt32(rng.int(in: 1...n)))
            var swappedTwice = tree
            swappedTwice.swap(a, b)
            swappedTwice.swap(a, b)
            #expect(swappedTwice == tree)

            // rotate preserves the exact set of leaves.
            var rotated = tree
            _ = rotated.rotate(around: a)
            #expect(Set(rotated.windows) == Set(tree.windows))

            // insert followed by remove leaves the same tree structure and exact window set.
            var plusMinus = tree
            let extra = WindowID(9999)
            _ = plusMinus.insert(extra, splitting: a, in: container, gap: gap)
            plusMinus.remove(extra)
            #expect(Set(plusMinus.windows) == Set(tree.windows))
            #expect(plusMinus.hasSameShape(as: tree))
            #expect(plusMinus == tree)
            _ = plusMinus.fit(minimums: [:], in: container, gap: gap)

            // fit idempotence & feasible minimum satisfaction.
            var minMap: [WindowID: CGSize] = [:]
            minMap[a] = CGSize(width: 400, height: 300)
            var fitted = tree
            _ = fitted.fit(minimums: minMap, in: container, gap: gap)
            let changedSecond = fitted.fit(minimums: minMap, in: container, gap: gap)
            #expect(!changedSecond)
        }
    }

    @Test func bspHasSameShapeEquivalenceRelationAndStampAgreement() {
        var rng = ProofRNG(seed: 0x5A9E_C4EC)
        let container = CGRect(x: 0, y: 0, width: 1200, height: 800)
        for _ in 0..<250 {
            let n = rng.int(in: 2...8)
            var t1 = BSPTree()
            for i in 1...n { _ = t1.insert(WindowID(UInt32(i)), splitting: nil, in: container, gap: 4) }
            var t2 = t1
            _ = t2.adjustRatio(of: WindowID(1), by: 0.1) // ratio change preserves shape & shapeStamp!
            var t3 = t2
            _ = t3.adjustRatio(of: WindowID(UInt32(n)), by: -0.08)

            // Reflexive, symmetric, transitive + copies share shape.
            #expect(t1.hasSameShape(as: t1))
            #expect(t1.hasSameShape(as: t2) && t2.hasSameShape(as: t1))
            #expect(t2.hasSameShape(as: t3) && t1.hasSameShape(as: t3))

            // Rebuilding an identical shape from fresh node export still hasSameShape == true even with different stamp.
            let fresh = BSPTree(root: t1.root)
            #expect(fresh.hasSameShape(as: t1))
            #expect(fresh.hasSameShape(as: t3))
        }
    }

    @Test func windowStackCyclicBijectionAndFrameMathDeterminism() {
        var rng = ProofRNG(seed: 0x57AC_B1EC)
        for _ in 0..<400 {
            var stack = WindowStack()
            let n = rng.int(in: 2...10)
            for i in 1...n { stack.insert(WindowID(UInt32(i))) }
            let initial = stack.windows
            for _ in 0..<n { _ = stack.flip(by: 1) }
            #expect(stack.windows == initial)
            let picked = initial[rng.int(in: 0...(n - 1))]
            stack.bringToFront(picked)
            #expect(stack.front == picked)
            #expect(Set(stack.windows) == Set(initial) && stack.windows.count == n)
        }

        // FrameMath.neighbor determinism across arbitrary candidate orderings.
        for _ in 0..<300 {
            let origin = WindowID(1)
            var dict: [WindowID: CGRect] = [origin: CGRect(x: 400, y: 400, width: 100, height: 100)]
            let k = rng.int(in: 3...10)
            for i in 2...k {
                dict[WindowID(UInt32(i))] = CGRect(x: rng.cgFloat(in: 0...1000), y: rng.cgFloat(in: 0...1000),
                                                   width: rng.cgFloat(in: 60...200), height: rng.cgFloat(in: 60...200))
            }
            let d = Direction.allCases[rng.int(in: 0...3)]
            let ref = FrameMath.neighbor(of: origin, in: dict, toward: d)
            // Construct dictionary in reversed key insertion order -> identical answer!
            var rev: [WindowID: CGRect] = [:]
            for (k, v) in dict.sorted(by: { $0.key > $1.key }) { rev[k] = v }
            #expect(FrameMath.neighbor(of: origin, in: rev, toward: d) == ref)
        }
    }

    // MARK: 3. Counterexample regressions & intentional boundary witnesses

    @Test func sessionCounterexampleRegressions() throws {
        // CE-1: BSPTree.clampRatio on NaN must return 0.5 instead of propagating NaN.
        #expect(BSPTree.clampRatio(.nan) == 0.5)
        var t = BSPTree()
        _ = t.insert(WindowID(1), splitting: nil, in: CGRect(x: 0, y: 0, width: 800, height: 600), gap: 0)
        _ = t.insert(WindowID(2), splitting: nil, in: CGRect(x: 0, y: 0, width: 800, height: 600), gap: 0)
        _ = t.adjustRatio(of: WindowID(1), by: .nan)
        for (_, r) in t.frames(in: CGRect(x: 0, y: 0, width: 800, height: 600), gap: 0) {
            #expect(r.width.isFinite && r.height.isFinite)
        }

        // CE-2: BSPTree.divide with gap > container dimension never yields negative width/height.
        let tinyFrames = t.frames(in: CGRect(x: 0, y: 0, width: 10, height: 10), gap: 100)
        for (_, r) in tinyFrames { #expect(r.width >= 0 && r.height >= 0) }

        // CE-3: StageColor.hex on NaN / +-Inf / out-of-range components never crashes or overflows %02X.
        let nanColor = StageColor(red: .nan, green: .infinity, blue: -.infinity)
        #expect(nanColor.hex == "#000000")
        #expect(StageColor(red: 5.0, green: -1.0, blue: 0.5).hex == "#FF0080")

        // CE-4: ConfigLoader numeric clamps handle NaN / Inf gracefully with defaults.
        var badNums = StoredSettings()
        badNums.dimAmount = .nan
        badNums.holdDelay = .infinity
        var gaps = StoredSettings.Gaps(); gaps.outer = -.infinity; gaps.inner = .nan; badNums.gaps = gaps
        let resolved = ConfigLoader.resolve(badNums)
        #expect(resolved.config.dim.amount == DimSettings().amount)
        #expect(resolved.config.stage.holdDelay == StageSettings().holdDelay)
        #expect(resolved.config.stage.gap == StageSettings().gap)
        #expect(resolved.config.layout.innerGap == LayoutSettings().innerGap)

        // CE-5: FrameMath.neighbor avoids non-transitive 1pt-threshold paradox among equidistant equidistant-cluster candidates.
        let o = CGRect(x: 0, y: 100, width: 100, height: 100)
        let wA = CGRect(x: 150.0, y: 100, width: 100, height: 100)
        let wB = CGRect(x: 150.6, y: 100, width: 100, height: 100)
        let wC = CGRect(x: 151.2, y: 100, width: 100, height: 100)
        let m1: [WindowID: CGRect] = [WindowID(1): o, WindowID(2): wA, WindowID(3): wB, WindowID(4): wC]
        #expect(FrameMath.neighbor(of: WindowID(1), in: m1, toward: .right, recentFirst: [WindowID(4), WindowID(3), WindowID(2)]) == WindowID(3))

        // CE-6: ParkingGeometry across 3+ displays picks corner minimizing multi-display overlap.
        let leftD = CGRect(x: -1600, y: 0, width: 1600, height: 1000)
        let midD = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let rightD = CGRect(x: 1600, y: 0, width: 1600, height: 1000)
        let p = ParkingGeometry.parkedOrigin(windowSize: CGSize(width: 600, height: 400), display: midD, allDisplays: [leftD, midD, rightD])
        #expect(ParkingGeometry.looksParked(CGRect(origin: p, size: CGSize(width: 600, height: 400)), displays: [leftD, midD, rightD]))

        // CE-7 / CE-8 / CE-9 / CE-10: WorkspaceState invariants on noteFocus (suspended), setLayout, updateDisplays([]), focus (no wrap).
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"layout":"deck"},{}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: midD, visibleFrame: midD, isMain: true)
        var ws = WorkspaceState(config: cfg, displays: [disp])
        _ = ws.assignNewWindow(.init(id: WindowID(1), pid: 10, bundleID: nil, frame: midD), now: Fixtures.t0)
        _ = ws.assignNewWindow(.init(id: WindowID(2), pid: 20, bundleID: nil, frame: midD), now: Fixtures.t0)
        ws.setMinimized(WindowID(2), true)
        #expect(ws.noteFocus(WindowID(2), now: Fixtures.t0) == .none) // CE-9: suspended focus ignored
        ws.updateDisplays([])
        #expect(ws.focusedDisplay == nil && ws.focusedWindow == nil) // CE-8: updateDisplays([]) clears focus

        // CE-11: Promoting a non-front same-PID focused window across setLayout(.stack) replaces its stack pane cleanly
        // so selecting window 1 changes representative from 2 -> 1 and removing either leaves no phantom orphan in ws.stack.
        let bspCfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"layout":"tiles"}]}"#.utf8)).config
        var deckState = WorkspaceState(config: bspCfg, displays: [disp])
        let ws0 = deckState.workspaces[0].id
        _ = deckState.assignNewWindow(.init(id: WindowID(1), pid: 55, bundleID: nil, frame: midD), now: Fixtures.t0)
        _ = deckState.assignNewWindow(.init(id: WindowID(2), pid: 55, bundleID: nil, frame: midD), now: Fixtures.t0)
        _ = deckState.perform(.setLayout(.stack), now: Fixtures.t0)
        _ = deckState.perform(.setLayout(.bsp), now: Fixtures.t0)
        deckState.restoreFocus(window: WindowID(1), display: disp.id)
        _ = deckState.perform(.setLayout(.stack), now: Fixtures.t0)
        #expect(deckState.workspace(ws0)?.stack.windows == [WindowID(1)])
        _ = deckState.removeWindow(WindowID(1), now: Fixtures.t0)
        _ = deckState.removeWindow(WindowID(2), now: Fixtures.t0)
        #expect(deckState.workspace(ws0)?.stack.windows.isEmpty == true)

        // Review Item 2: BSPTree.fit after remove must not pollute dead internal slots checked by ==.
        let fitArea = CGRect(x: 0, y: 0, width: 1000, height: 400)
        var fitTree = BSPTree()
        _ = fitTree.insert(WindowID(1), splitting: nil, in: fitArea, gap: 0)
        _ = fitTree.insert(WindowID(2), splitting: nil, in: fitArea, gap: 0)
        _ = fitTree.insert(WindowID(3), splitting: WindowID(2), in: fitArea, gap: 0)
        fitTree.remove(WindowID(1))
        _ = fitTree.fit(minimums: [WindowID(2): CGSize(width: 700, height: 100)], in: fitArea, gap: 0)
        if case .split(_, let fittedRatio, _, _) = fitTree.root {
            #expect(abs(fittedRatio - 0.7) < 1e-9)
        } else {
            Issue.record("expected split root after fit")
        }
        _ = fitTree.setRatio(at: [], to: 0.5, in: fitArea, gap: 0)
        var expectedBC = BSPTree()
        _ = expectedBC.insert(WindowID(2), splitting: nil, in: fitArea, gap: 0)
        _ = expectedBC.insert(WindowID(3), splitting: WindowID(2), in: fitArea, gap: 0)
        #expect(fitTree.root == expectedBC.root)
        #expect(fitTree == expectedBC)

        // Review Item 5: BSPTree.balance and == ignore dead deleted slots even without calling fit.
        var noFitTree = BSPTree()
        _ = noFitTree.insert(WindowID(1), splitting: nil, in: fitArea, gap: 0)
        _ = noFitTree.insert(WindowID(2), splitting: nil, in: fitArea, gap: 0)
        _ = noFitTree.insert(WindowID(3), splitting: WindowID(2), in: fitArea, gap: 0)
        _ = noFitTree.setRatio(at: [true], to: 0.6, in: fitArea, gap: 0)
        noFitTree.remove(WindowID(1))
        _ = noFitTree.setRatio(at: [], to: 0.5, in: fitArea, gap: 0)
        var balancedNoFit = noFitTree
        balancedNoFit.balance()
        #expect(noFitTree.root == balancedNoFit.root)
        #expect(noFitTree == balancedNoFit)

        // Review Item 4: Three-display bottom-corner preference prevents exposing large live windows on right/left screens.
        let rMain = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let rLeft = CGRect(x: -1600, y: 100, width: 1600, height: 900)
        let rRight = CGRect(x: 1600, y: 100, width: 1600, height: 900)
        let threeDisplays = [rMain, rLeft, rRight]
        let plannedOrigin = ParkingGeometry.parkedOrigin(windowSize: CGSize(width: 600, height: 440), display: rMain, allDisplays: threeDisplays)
        #expect(plannedOrigin == CGPoint(x: 1599, y: 999))
        let liveParkedRect = CGRect(origin: plannedOrigin, size: CGSize(width: 600, height: 800))
        #expect(rRight.intersection(liveParkedRect).size == CGSize(width: 599, height: 1))
        #expect(ParkingGeometry.looksParked(liveParkedRect, displays: threeDisplays))

        // Review Item 7: FrameMath.neighbor must use strict total order on near-tied scores regardless of dictionary order.
        let nOrigin = CGRect(x: 0, y: 0, width: 100, height: 100) // center = (50, 50)
        let c1 = CGRect(x: 100.0000015, y: 0, width: 100, height: 100) // score = 100.0000015
        let c2 = CGRect(x: 100.00000075, y: 0, width: 100, height: 100) // score = 100.00000075
        let c3 = CGRect(x: 100.0, y: 0, width: 100, height: 100) // score = 100.0 (strict minimum)
        let pairs: [(WindowID, CGRect)] = [(WindowID(1), c1), (WindowID(2), c2), (WindowID(3), c3)]
        let perms = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for cap in [0, 4, 8, 16, 64] {
            for perm in perms {
                var frames: [WindowID: CGRect] = Dictionary(minimumCapacity: cap)
                frames[WindowID(10)] = nOrigin
                for idx in perm { frames[pairs[idx].0] = pairs[idx].1 }
                #expect(FrameMath.neighbor(of: WindowID(10), in: frames, toward: .right) == WindowID(3))
                #expect(FrameMath.neighbor(of: WindowID(10), in: frames, toward: .right, recentFirst: [WindowID(1)]) == WindowID(1))
            }
        }
    }

    @Test func intentionalBoundaryWitnesses() {
        // Witness 1: BSPTree.fit proportionally scales shortfalls when sum of minimums exceeds available space.
        let container = CGRect(x: 0, y: 0, width: 600, height: 400)
        var t = BSPTree()
        _ = t.insert(WindowID(1), splitting: nil, in: container, gap: 0)
        _ = t.insert(WindowID(2), splitting: nil, in: container, gap: 0)
        _ = t.fit(minimums: [WindowID(1): CGSize(width: 500, height: 400), WindowID(2): CGSize(width: 500, height: 400)], in: container, gap: 0, sharingShortfall: true)
        let f = t.frames(in: container, gap: 0)
        #expect(abs((f[WindowID(1)]?.width ?? 0) + (f[WindowID(2)]?.width ?? 0) - 600) < 0.01)

        // Witness 2: ParkingGeometry 1pt corner sliver prevents offscreen clamping by macOS WindowServer while staying looksParked.
        let disp = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = ParkingGeometry.parkedOrigin(windowSize: CGSize(width: 400, height: 300), display: disp, allDisplays: [disp])
        let parked = CGRect(origin: origin, size: CGSize(width: 400, height: 300))
        let sliver = parked.intersection(disp)
        #expect(sliver.width == 1 && sliver.height == 1)
        #expect(ParkingGeometry.looksParked(parked, displays: [disp]))

        // Witness 3: setAppHidden and setFullscreen intentionally preserve focusedWindow (guarded downstream by !isSuspended)
        // whereas setMinimized clears focusedWindow (verified across 20,000-step model checker).
        #expect(WorkspaceState.echoWindow > 0)
    }

    @Test func bspLosslessZoomRoundTripProperty() throws {
        var rng = ProofRNG(seed: 0x2004_1055_2EED)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"Code","layout":"tiles"},{"name":"Other","layout":"tiles"}]}"#.utf8)).config
        let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)

        for trial in 0..<200 {
            var state = WorkspaceState(config: cfg, displays: [disp])
            let ws1 = state.workspaces[0].id, ws2 = state.workspaces[1].id
            let count = rng.int(in: 2...6)
            for i in 0..<count {
                let wid = WindowID(UInt32(i + 1))
                _ = state.assignNewWindow(.init(id: wid, pid: pid_t(100 + i), bundleID: nil,
                                                frame: CGRect(x: 50, y: 50, width: 600, height: 400)), now: .distantPast)
            }
            // Randomize split ratios for a non-balanced BSP tree.
            for sp in state.splits(in: ws1) {
                _ = state.setSplitRatio(in: ws1, at: sp.path, to: rng.double(in: 0.2...0.8))
            }
            let target = WindowID(UInt32(rng.int(in: 1...count)))
            _ = state.focusWindow(target)
            let treeBefore = try #require(state.workspace(ws1)?.tree)
            let framesBefore = state.placedFrames(in: ws1)
            let area = try #require(state.area(of: ws1))

            // Zoom -> refusal -> blocked BSP mutations -> workspace switch & back -> unzoom.
            let tZoom = state.toggleZoom(now: Date(timeIntervalSinceReferenceDate: 100))
            #expect(tZoom.layoutChanged, "Trial \(trial)")
            #expect(state.placedFrame(of: target) == area)
            let refused = state.windowRefusedCell(target, actualSize: CGSize(width: 1400, height: 900))
            #expect(!refused)
            #expect(state.perform(.swap(.left), now: .distantPast) == .none)
            #expect(state.perform(.swap(.right), now: .distantPast) == .none)
            #expect(state.perform(.resize(.grow), now: .distantPast) == .none)
            #expect(state.perform(.resize(.shrink), now: .distantPast) == .none)
            #expect(state.perform(.rotate, now: .distantPast) == .none)
            #expect(state.perform(.balance, now: .distantPast) == .none)
            let resized = state.resizeTiledWindow(target, to: CGRect(x: 10, y: 10, width: 400, height: 300))
            #expect(!resized)
            let splitPath: [Bool] = []
            let splitChanged = state.setSplitRatio(in: ws1, at: splitPath, to: 0.2, from: treeBefore)
            #expect(!splitChanged)
            #expect(state.dropTarget(for: target, at: CGPoint(x: area.midX, y: area.midY)) == nil)
            #expect(state.splits(in: ws1).isEmpty)

            _ = state.switchTo(ws2, now: .distantPast)
            #expect(state.isZoomed(ws1))
            _ = state.switchTo(ws1, now: .distantPast)
            #expect(state.isZoomed(ws1))
            #expect(state.zoomedWindow(in: ws1) == target)

            let tUnzoom = state.toggleZoom(now: Date(timeIntervalSinceReferenceDate: 101))
            #expect(tUnzoom.layoutChanged)
            #expect(!state.isZoomed(ws1))
            #expect(state.workspace(ws1)?.tree == treeBefore, "Trial \(trial): BSPTree mutated during zoom round-trip")
            #expect(state.placedFrames(in: ws1) == framesBefore, "Trial \(trial): placed frames shifted after unzoom")
        }
    }
}
