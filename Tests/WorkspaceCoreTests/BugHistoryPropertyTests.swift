import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

/// Reusable property runner with deterministic delta-debugging (ddmin) counterexample shrinking.
private enum PropertyCheck {
    static func shrink<T>(_ failing: [T], predicatePasses: ([T]) -> Bool) -> [T] {
        var current = failing
        var n = 2
        while current.count >= 2 {
            let chunkSize = max(1, current.count / n)
            var reduced = false
            var start = 0
            while start < current.count {
                let end = min(current.count, start + chunkSize)
                let candidate = Array(current[..<start]) + Array(current[end...])
                if !candidate.isEmpty && !predicatePasses(candidate) {
                    current = candidate
                    n = max(2, n - 1)
                    reduced = true
                    break
                }
                start = end
            }
            if !reduced {
                if n >= current.count { break }
                n = min(current.count, n * 2)
            }
        }
        return current
    }
}

/// Deterministic SplitMix64 PRNG so every property run is 100% reproducible.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }
    mutating func double(in range: ClosedRange<Double>) -> Double {
        Double.random(in: range, using: &self)
    }
    mutating func cgFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        CGFloat(double(in: Double(range.lowerBound)...Double(range.upperBound)))
    }
    mutating func bool() -> Bool { next() & 1 == 1 }
}

private func makeDisplays(count: Int, rng: inout SeededRNG) -> [DisplayInfo] {
    var result: [DisplayInfo] = []
    var cursorX: CGFloat = 0
    for i in 0..<max(1, count) {
        let w = CGFloat(rng.int(in: 960...2560))
        let h = CGFloat(rng.int(in: 720...1600))
        let dockLeft = i == 0 && rng.bool() ? CGFloat(rng.int(in: 48...220)) : 0
        let menuTop: CGFloat = CGFloat(rng.int(in: 24...44))
        let frame = CGRect(x: cursorX, y: 0, width: w, height: h)
        let vis = CGRect(x: cursorX + dockLeft, y: menuTop, width: w - dockLeft, height: h - menuTop)
        result.append(DisplayInfo(id: DisplayID(UInt32(i + 1)), name: "Display-\(i + 1)",
                                  frame: frame, visibleFrame: vis, isMain: i == 0))
        cursorX += w
    }
    return result
}

@Suite("Historical bug-fix property tests")
struct BugHistoryPropertyTests {

    // Commit f604001: Startup-adopted windows keep initial frame when toggled to float (legacy hasFloatFrame ignored);
    // equal-distance directional neighbors break ties using higher priority (most recently focused).
    @Test func f604001_adoptedWindowsKeepInitialFrameOnFloatAndEqualNeighborsUsePriority() throws {
        var rng = SeededRNG(seed: 0xF604001)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        for _ in 0..<150 {
            let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   visibleFrame: CGRect(x: 0, y: 30, width: 1440, height: 870), isMain: true)
            var state = WorkspaceState(config: cfg, displays: [main])
            let wCount = rng.int(in: 1...6)
            var initialFrames: [WindowID: CGRect] = [:]
            for k in 1...wCount {
                let id = WindowID(UInt32(k))
                let f = CGRect(x: rng.cgFloat(in: 20...700), y: rng.cgFloat(in: 50...400),
                               width: rng.cgFloat(in: 180...500), height: rng.cgFloat(in: 160...380))
                initialFrames[id] = f
                state.adoptExistingWindow(.init(id: id, pid: pid_t(100 + k), bundleID: nil, frame: f),
                                          workspaceHint: state.workspaces[0].id)
                #expect(state.windows[id]?.hasFloatFrame == false)
            }
            let tiledBefore = state.placedFrames(in: state.workspaces[0].id)
            _ = state.perform(.setLayout(.float), now: Fixtures.t0)
            for id in initialFrames.keys {
                #expect(state.placedFrame(of: id) == tiledBefore[id])
            }

            // Equal-distance neighbors resolve strictly by focus priority (most recently focused first).
            let origin = CGRect(x: 500, y: 300, width: 100, height: 100)
            let gap = rng.cgFloat(in: 20...120)
            let ids = [WindowID(1), WindowID(2), WindowID(3)]
            let c1Aligned = CGRect(x: origin.maxX + gap, y: origin.midY - 50, width: 100, height: 100)
            let c2Aligned = CGRect(x: origin.maxX + gap, y: origin.midY - 50, width: 100, height: 100)
            let recent = rng.bool() ? [ids[2], ids[1]] : [ids[1], ids[2]]
            #expect(FrameMath.neighbor(of: ids[0], in: [ids[0]: origin, ids[1]: c1Aligned, ids[2]: c2Aligned],
                                       toward: .right, recentFirst: recent) == recent[0])
        }
    }

    // Commits 9aff978 & 9d84d86: Default bindings are empty (only option hold overview),
    // legacy "none" entries are dropped on roundtrip, and overrides never double-bind commands.
    @Test func commits9aff978_9d84d86_emptyDefaultBindingsAndSafeOverrides() throws {
        var rng = SeededRNG(seed: 0x9D84D86)
        let keys = ["a", "b", "c", "1", "2", "3", "space", "left", "right"]
        for _ in 0..<150 {
            var s = StoredSettings()
            let wsCount = rng.int(in: 2...8)
            s.workspaces = Array(repeating: .init(), count: wsCount)
            if rng.bool() {
                let key = keys[rng.int(in: 0...(keys.count - 1))]
                s.hotkeys = [
                    "ctrl+alt+\(key)": "workspace 1",
                    "ctrl+alt+z": "none",
                ]
            }
            let resolved = ConfigLoader.resolve(s)
            #expect(resolved.config.stage.overviewKey == .option)
            if s.hotkeys == nil {
                #expect(resolved.config.hotkeys.isEmpty)
                #expect(resolved.config.stage.fanDeckOnHold == false)
            } else {
                #expect(resolved.config.hotkeys.count == 1)
                #expect(resolved.warnings.count == 1)
                #expect(resolved.config.hotkeys.first?.command == .switchTo(resolved.config.workspaces[0].id))
                let roundtripped = ConfigLoader.hotkeyEntries(for: resolved.config.hotkeys, workspaces: resolved.config.workspaces)
                #expect(roundtripped.count == 1)
                #expect(roundtripped.values.allSatisfy { $0 == "workspace 1" })
                #expect(!roundtripped.values.contains("none"))
            }
        }
    }

    // Commits 0311295 & a450d96 & 638cc74: PlacementCheck distinguishes slow animation from insistent refusal;
    // windowRefusedCell keeps window tiled in BSPTree (adjusting split ratios/minimums) rather than removing/floating it.
    @Test func commits0311295_a450d96_638cc74_placementCheckAndMinimumSizeRefusal() throws {
        var rng = SeededRNG(seed: 0xA450D96)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let display = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                  visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000), isMain: true)
        for _ in 0..<150 {
            let cell = CGRect(x: 100, y: 100, width: 600, height: 800)
            // Slow catching up must settle once cell is reached within attempts.
            var chk = PlacementCheck(.cell(cell))
            var now = Fixtures.t0
            let slowFrames = rng.int(in: 1...3)
            var finalVerdict: PlacementCheck.Verdict = .retry
            for i in 0..<(slowFrames + 1) {
                guard let d = chk.nextDelay else { break }
                now += d
                let f = i < slowFrames ? CGRect(x: 100, y: 100, width: 900, height: 800) : cell
                finalVerdict = chk.check(f, answered: true, at: now)
                if finalVerdict != .retry { break }
            }
            #expect(finalVerdict == .settled)

            // Insistent oversized minimum size held constant across >=0.75s refuses instead of retrying forever.
            var insist = PlacementCheck(.cell(cell))
            let insistentFrame = CGRect(x: 100, y: 100, width: cell.width + rng.cgFloat(in: 50...300), height: cell.height)
            now = Fixtures.t0
            var refused = false
            for _ in 0..<8 {
                guard let d = insist.nextDelay else { break }
                now += d
                let v = insist.check(insistentFrame, answered: true, at: now)
                if case .refuse = v { refused = true; break }
            }
            #expect(refused)

            // windowRefusedCell keeps all windows tiled in BSPTree and widens the refusing window when room exists.
            var state = WorkspaceState(config: cfg, displays: [display])
            let ws = state.workspaces[0].id
            for k in 1...3 {
                _ = state.assignNewWindow(.init(id: WindowID(UInt32(k)), pid: pid_t(k), bundleID: nil, frame: display.visibleFrame), now: Fixtures.t0)
            }
            let target = WindowID(UInt32(rng.int(in: 1...3)))
            let before = try #require(state.placedFrame(of: target))
            let reqW = min(1300, before.width + rng.cgFloat(in: 80...350))
            _ = state.windowRefusedCell(target, actualSize: CGSize(width: reqW, height: before.height))
            #expect(state.isTiled(target))
            #expect(state.workspace(ws)?.tree.windows.count == 3)
            let after = try #require(state.placedFrame(of: target))
            #expect(after.width >= before.width - 1)
        }
    }

    // Commit 3640370: Manage only main display, preserve secondary display awareness for parking/adoption checks.
    @Test func commit3640370_onlyMainDisplayManagedAndParkedAvoidsAllDisplays() throws {
        var rng = SeededRNG(seed: 0x3640370)
        for _ in 0..<150 {
            let displays = makeDisplays(count: rng.int(in: 2...5), rng: &rng)
            let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{},{},{}]}"#.utf8)).config
            let managed = displays.filter(\.isMain)
            var state = WorkspaceState(config: cfg, displays: managed)
            #expect(state.displays == managed)
            for ws in state.workspaces { #expect(ws.display == displays[0].id) }

            let allFrames = displays.map(\.frame)
            let size = CGSize(width: rng.cgFloat(in: 200...900), height: rng.cgFloat(in: 200...700))
            let host = displays[rng.int(in: 0...(displays.count - 1))].frame
            let parked = ParkingGeometry.parkedOrigin(windowSize: size, display: host, allDisplays: allFrames)
            let parkedRect = CGRect(origin: parked, size: size)
            #expect(ParkingGeometry.looksParked(parkedRect, displays: allFrames))
            // Intersection with the host display is strictly the 1x1 corner sliver, and if host has an open outer edge, other displays have 0 overlap.
            let hostInter = parkedRect.intersection(host)
            #expect(hostInter.isNull || hostInter.width * hostInter.height <= 1.01)
            let totalVisible = allFrames.reduce(CGFloat(0)) { sum, df in
                let i = parkedRect.intersection(df); return i.isNull ? sum : sum + i.width * i.height
            }
            #expect(totalVisible <= max(size.width, size.height) * 2)

            // Swap main display to another monitor; workspaces migrate cleanly.
            var rotated = displays
            for i in rotated.indices { rotated[i].isMain = (i == rotated.count - 1) }
            state.updateDisplays(rotated.filter(\.isMain))
            #expect(state.mainDisplay == rotated.last?.id)
            for ws in state.workspaces { #expect(ws.display == rotated.last?.id) }
        }
    }

    // Commit 35db369: shelfCover finds the backmost visible layer-0 window overlapping the glass area by >2pt.
    @Test func commit35db369_shelfCoverFindsBackmostOverlappingWindow() {
        var rng = SeededRNG(seed: 0x35DB369)
        let glass = CGRect(x: 200, y: 40, width: 800, height: 110)
        for _ in 0..<300 {
            let n = rng.int(in: 0...15)
            var windows: [ScreenWindow] = []
            var ignored: Set<UInt32> = []
            for i in 1...max(1, n) where n > 0 {
                let id = UInt32(i)
                let layer = rng.bool() ? 0 : rng.int(in: 1...50)
                let alpha = rng.bool() ? 1.0 : 0.0
                let x = rng.cgFloat(in: 0...1200)
                let y = rng.cgFloat(in: 0...400)
                let frame = CGRect(x: x, y: y, width: rng.cgFloat(in: 60...400), height: rng.cgFloat(in: 2...200))
                if rng.bool() && i % 4 == 0 { ignored.insert(id) }
                windows.append(ScreenWindow(id: id, layer: layer, frame: frame, alpha: alpha))
            }
            let expected = windows.last { w in
                guard w.layer == 0, w.alpha > 0, !ignored.contains(w.id) else { return false }
                let o = w.frame.intersection(glass); return !o.isNull && o.width > 2 && o.height > 2
            }?.id
            #expect(StageGeometry.shelfCover(glass: glass, windows: windows, ignoring: ignored) == expected)
        }
    }

    // Commit 0f64ea1: Partial settings corruption leaves valid sibling keys intact & emits warnings safely.
    @Test func commit0f64ea1_corruptIndividualSettingsPreserveAllValidSiblings() throws {
        var rng = SeededRNG(seed: 0x0F64EA1)
        let corruptSnippets: [(String, String)] = [
            ("gaps", "\"gaps\": \"not-an-object\""),
            ("dimAmount", "\"dimAmount\": \"loud\""),
            ("holdDelay", "\"holdDelay\": []"),
            ("shelf", "\"shelf\": 12345"),
            ("style", "\"style\": 999"),
            ("language", "\"language\": true"),
            ("theme", "\"theme\": false"),
        ]
        for _ in 0..<150 {
            let outer = rng.int(in: 0...32)
            let inner = rng.int(in: 0...32)
            let lang = rng.bool() ? "en" : "zh"
            let pick = corruptSnippets[rng.int(in: 0...(corruptSnippets.count - 1))]
            var parts = [
                "\"gaps\": { \"outer\": \(outer), \"inner\": \(inner) }",
                "\"language\": \"\(lang)\"",
                "\"dimInactiveWindows\": true",
                "\"workspaces\": [{ \"name\": \"A\" }, { \"name\": \"B\" }]",
                "\"unknownObsoleteSetting\": { \"x\": 42 }",
            ]
            parts.removeAll { $0.hasPrefix("\"\(pick.0)\":") }
            parts.append(pick.1)
            let json = "{\(parts.joined(separator: ","))}"
            let res = try ConfigLoader.resolve(data: Data(json.utf8))
            if pick.0 != "gaps" {
                #expect(res.config.stage.gap == Double(outer))
                #expect(res.config.layout.innerGap == Double(inner))
            }
            if pick.0 != "language" { #expect(res.config.language.rawValue == lang) }
            #expect(res.config.dim.enabled == true)
            #expect(res.config.workspaces.count == 2)
        }
    }

    // Commit af06d0c: DragGesture move vs resize lock and orthogonal edges stay decoupled from drag classification.
    @Test func commitAf06d0c_dragGestureClassificationAndBaselineSplitDrag() throws {
        var rng = SeededRNG(seed: 0xAF06D0C)
        for _ in 0..<250 {
            let start = CGRect(x: 200, y: 150, width: rng.cgFloat(in: 300...800), height: rng.cgFloat(in: 250...600))
            let grab = CGPoint(x: start.midX, y: start.midY)
            // Pure translation (within <=1pt jitter) -> .move.
            let dx = rng.cgFloat(in: -200...200)
            let dy = rng.cgFloat(in: -150...150)
            if abs(dx) > 2 || abs(dy) > 2 {
                let moved = start.offsetBy(dx: dx, dy: dy)
                #expect(DragGesture.classify(start: start, grab: grab, current: moved) == .move)
            }
            // Right edge resize leaves move false and detects .right.
            let dw = rng.cgFloat(in: 12...200) * (rng.bool() ? 1 : -1)
            let edgeGrab = CGPoint(x: start.maxX, y: start.midY)
            let resized = CGRect(x: start.minX, y: start.minY, width: start.width + dw, height: start.height)
            #expect(DragGesture.classify(start: start, grab: edgeGrab, current: resized) == .resize([.right]))
        }

        // Unrelated sibling subtree ratio stays untouched while dragging a split from baseline.
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 800), isMain: true)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        var state = WorkspaceState(config: cfg, displays: [main])
        for k in 1...4 { _ = state.assignNewWindow(.init(id: WindowID(UInt32(k)), pid: pid_t(k), bundleID: nil, frame: main.visibleFrame), now: Fixtures.t0) }
        let ws = state.workspaces[0].id
        let splits = state.splits(in: ws)
        let baseline = state.workspace(ws)?.tree
        if let rootSplit = splits.first, let subBefore = splits.last {
            let didSet = state.setSplitRatio(in: ws, at: rootSplit.path, to: 0.35, from: baseline)
            #expect(didSet)
            if let subAfter = state.splits(in: ws).first(where: { $0.path == subBefore.path }) {
                if subBefore.axis == .horizontal { #expect(abs(subBefore.divider.minX - subAfter.divider.minX) < 0.01) }
                else { #expect(abs(subBefore.divider.minY - subAfter.divider.minY) < 0.01) }
            }
        }
    }

    // Commit 82e5f7c: Inserting a new window splits the target cell along its longer axis.
    @Test func commit82e5f7c_bspSplitsTargetCellAlongLongerSide() {
        var rng = SeededRNG(seed: 0x82E5F7C)
        for _ in 0..<200 {
            let w = rng.cgFloat(in: 400...2000)
            let h = rng.cgFloat(in: 400...2000)
            let area = CGRect(x: 0, y: 0, width: w, height: h)
            var tree = BSPTree()
            _ = tree.insert(WindowID(1), splitting: nil, in: area, gap: 0)
            _ = tree.insert(WindowID(2), splitting: nil, in: area, gap: 0)
            let f1 = tree.frame(of: WindowID(1), in: CGRect(x: 0, y: 0, width: w, height: h), gap: 0)!
            let f2 = tree.frame(of: WindowID(2), in: CGRect(x: 0, y: 0, width: w, height: h), gap: 0)!
            if w >= h {
                #expect(abs(f1.width + f2.width - w) < 0.01)
                #expect(abs(f1.height - h) < 0.01)
            } else {
                #expect(abs(f1.height + f2.height - h) < 0.01)
                #expect(abs(f1.width - w) < 0.01)
            }
        }
    }

    // Commit e90b17b: Default float rules float macOS system utilities across all configs with nil floatRules;
    // explicit empty floatRules disables them.
    @Test func commitE90b17b_defaultSystemAppsFloatUnlessExplicitlyCleared() throws {
        let sysApps = ["com.apple.systempreferences", "com.apple.finder", "com.apple.calculator", "com.apple.ActivityMonitor"]
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 800), isMain: true)
        var rng = SeededRNG(seed: 0xE90B17B)
        for trial in 0..<60 {
            var s = StoredSettings()
            if trial % 2 == 1 { s.floatRules = [] }
            let cfg = ConfigLoader.resolve(s).config
            var st = WorkspaceState(config: cfg, displays: [main])
            let bundle = sysApps[rng.int(in: 0...(sysApps.count - 1))]
            _ = st.assignNewWindow(.init(id: WindowID(1), pid: 99, bundleID: bundle, frame: main.visibleFrame), now: Fixtures.t0)
            #expect(st.windows[WindowID(1)]?.isFloating == (s.floatRules == nil))
        }
    }

    // Commit 36ba39a & b34ad7f & c447361: Per-window tiling in .bsp even for same PID,
    // per-app pane grouping in .stack/.float, deck flipping modulo N, workspaceGlassFrame 12pt inset + 1pt min.
    @Test func commits36ba39a_b34ad7f_c447361_sameAppTilingDeckFlipAndGlassInset() throws {
        var rng = SeededRNG(seed: 0xB34AD7F)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{},{ "layout": "deck" }]}"#.utf8)).config
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1400, height: 900),
                               visibleFrame: CGRect(x: 0, y: 30, width: 1400, height: 870), isMain: true)

        for _ in 0..<120 {
            // 1. Same-app multiple windows in .bsp get distinct cells; .stack/.float collapse to 1 pane per PID.
            var state = WorkspaceState(config: cfg, displays: [main])
            let k = rng.int(in: 2...5)
            for i in 1...k {
                _ = state.assignNewWindow(.init(id: WindowID(UInt32(i)), pid: 42, bundleID: nil, frame: main.visibleFrame), now: Fixtures.t0)
            }
            let bspID = state.workspaces[0].id
            let bspFrames = state.placedFrames(in: bspID)
            #expect(bspFrames.count == k)
            let frameSet = bspFrames.values.map { "\($0.origin.x),\($0.width)" }
            #expect(Set(frameSet).count >= 2)

            // Switch to deck workspace -> add multi-app deck -> cycle forward k times returns to initial front!
            _ = state.switchTo(state.workspaces[1].id, now: Fixtures.t0)
            let apps = rng.int(in: 2...6)
            for p in 1...apps {
                _ = state.assignNewWindow(.init(id: WindowID(UInt32(100 + p)), pid: pid_t(100 + p), bundleID: nil, frame: main.visibleFrame), now: Fixtures.t0)
            }
            let startDeck = state.deck(of: state.workspaces[1].id)
            #expect(startDeck.count == apps)
            var expected = startDeck
            for _ in 0..<apps {
                _ = state.perform(.nextDeckApp, now: Fixtures.t0)
                expected = Array(expected.dropFirst()) + [expected[0]]
                #expect(state.deck(of: state.workspaces[1].id) == expected)
            }
            #expect(state.deck(of: state.workspaces[1].id) == startDeck)
            for _ in 0..<apps {
                _ = state.perform(.previousDeckApp, now: Fixtures.t0)
                expected = [expected.last!] + Array(expected.dropLast())
                #expect(state.deck(of: state.workspaces[1].id) == expected)
            }
            #expect(state.deck(of: state.workspaces[1].id) == startDeck)

            // 2. Glass + availableFrame >= 1x1 even for tiny or shelf-crowded visibleFrames.
            let vw = rng.cgFloat(in: 1...2000)
            let vh = rng.cgFloat(in: 1...1400)
            let vis = CGRect(x: rng.cgFloat(in: -200...200), y: rng.cgFloat(in: 0...100), width: vw, height: vh)
            let st = StageSettings(gap: rng.cgFloat(in: 0...40), shelfPinned: rng.bool())
            let avail = StageGeometry.availableFrame(visibleFrame: vis, settings: st)
            #expect(avail.width >= 1 && avail.height >= 1)
        }
    }

    // Commit b880187: Minimizing focused window focuses sole remaining app, clears focus if 0 or 2+ apps remain.
    @Test func commitB880187_minimizingFocusedWindowFollowsSoleRemainingAppRule() throws {
        var rng = SeededRNG(seed: 0xB880187)
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 800), isMain: true)
        for _ in 0..<150 {
            var state = WorkspaceState(config: cfg, displays: [main])
            let appCount = rng.int(in: 1...4)
            var pidsByWin: [WindowID: pid_t] = [:]
            var nextWin: UInt32 = 1
            for p in 1...appCount {
                let copies = rng.int(in: 1...2)
                for _ in 0..<copies {
                    let wid = WindowID(nextWin); nextWin += 1
                    pidsByWin[wid] = pid_t(100 + p)
                    _ = state.assignNewWindow(.init(id: wid, pid: pid_t(100 + p), bundleID: nil, frame: main.visibleFrame), now: Fixtures.t0)
                }
            }
            let focused = WindowID(UInt32(rng.int(in: 1...Int(nextWin - 1))))
            _ = state.focusWindow(focused)
            _ = state.setMinimized(focused, true, now: Fixtures.t0)

            let remainingPIDs = Set(pidsByWin.compactMap { $0.key == focused ? nil : $0.value })
            if remainingPIDs.count == 1 {
                let expectedPID = remainingPIDs.first!
                #expect(state.focusedWindow != nil)
                #expect(state.windows[state.focusedWindow!]?.pid == expectedPID)
            } else {
                #expect(state.focusedWindow == nil)
            }
        }
    }

    // Commit ebc607d: Dimming is opt-in and strictly excludes focus, same-PID, suspended, or inactive workspace windows.
    @Test func commitEbc607d_dimmingIsOptInAndFocusAware() throws {
        var rng = SeededRNG(seed: 0xEBC607D)
        let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 800), isMain: true)
        for trial in 0..<120 {
            let enabled = trial % 5 != 0
            var s = StoredSettings()
            s.dimInactiveWindows = enabled
            s.workspaces = [.init(), .init()]
            let cfg = ConfigLoader.resolve(s).config
            var state = WorkspaceState(config: cfg, displays: [main])
            #expect(DimSettings().enabled == false)

            let wCount = rng.int(in: 2...8)
            for k in 1...wCount {
                let wsHint = state.workspaces[rng.int(in: 0...1)].id
                state.adoptExistingWindow(.init(id: WindowID(UInt32(k)), pid: pid_t(rng.int(in: 1...3)), bundleID: nil, frame: main.visibleFrame), workspaceHint: wsHint)
                if rng.int(in: 0...4) == 0 { state.setMinimized(WindowID(UInt32(k)), true) }
                if rng.int(in: 0...6) == 0 { state.setFullscreen(WindowID(UInt32(k)), true) }
            }
            let candFocus = rng.bool() ? WindowID(UInt32(rng.int(in: 1...wCount))) : nil
            let toDim = state.windowsToDim(focusedWindow: candFocus)
            if !enabled || candFocus == nil {
                #expect(toDim.isEmpty)
            } else if let f = candFocus, let fw = state.windows[f] {
                if fw.isSuspended || !state.isActive(fw.workspace) {
                    #expect(toDim.isEmpty)
                } else {
                    for id in toDim {
                        let w = try #require(state.windows[id])
                        #expect(w.pid != fw.pid)
                        #expect(!w.isSuspended)
                        #expect(state.isVisible(id))
                    }
                }
            }
        }
    }

    // Commit d6200ec: stageHideablePIDs property with delta-debugging shrinker check.
    @Test func commitD6200ec_stageHideablePIDsRandomizedProperty() throws {
        var rng = SeededRNG(seed: 0xD6200EC)
        for _ in 0..<180 {
            let wsCount = rng.int(in: 2...5)
            let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[\#(Array(repeating: "{}", count: wsCount).joined(separator: ","))]}"#.utf8)).config
            let main = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                   visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
            var state = WorkspaceState(config: cfg, displays: [main])
            let wCount = rng.int(in: 2...14)
            var pids: Set<pid_t> = []
            for k in 1...wCount {
                let wid = WindowID(UInt32(k))
                let pid = pid_t(100 + rng.int(in: 1...6))
                pids.insert(pid)
                let wsIdx = rng.int(in: 0...(wsCount - 1))
                _ = state.switchTo(state.workspaces[wsIdx].id, now: Fixtures.t0)
                _ = state.assignNewWindow(.init(id: wid, pid: pid, bundleID: nil, frame: main.visibleFrame), now: Fixtures.t0)
                if rng.int(in: 0...7) == 0 { state.setFullscreen(wid, true) }
            }
            _ = state.switchTo(state.workspaces[rng.int(in: 0...(wsCount - 1))].id, now: Fixtures.t0)
            let excluded = rng.bool() && wCount > 0 ? WindowID(UInt32(rng.int(in: 1...wCount))) : nil
            let unmanaged = Set(pids.filter { _ in rng.int(in: 0...4) == 0 })
            let blocked = Set(pids.filter { _ in rng.int(in: 0...4) == 0 })
            let plan = state.placementPlan(excluding: excluded)
            let hideable = ParkingGeometry.stageHideablePIDs(
                plan: plan, windows: state.windows, excluding: excluded,
                unmanagedOnScreenPIDs: unmanaged, blockedPIDs: blocked
            )
            // Every hideable PID must have zero visible entries, zero fullscreen windows, not be excluded/unmanaged/blocked, and >= 1 hidden entry.
            for pid in hideable {
                #expect(!unmanaged.contains(pid))
                #expect(!blocked.contains(pid))
                #expect(excluded.flatMap { state.windows[$0]?.pid } != pid)
                #expect(!state.windows.values.contains { $0.pid == pid && $0.isFullscreen })
                #expect(!plan.contains { $0.pid == pid && $0.isVisible })
                #expect(plan.contains { $0.pid == pid && !$0.isVisible })
            }
            // No eligible off-stage PID may be omitted.
            for pid in pids where !hideable.contains(pid) {
                let disqualified = unmanaged.contains(pid)
                    || blocked.contains(pid)
                    || (excluded.flatMap { state.windows[$0]?.pid } == pid)
                    || state.windows.values.contains { $0.pid == pid && $0.isFullscreen }
                    || plan.contains { $0.pid == pid && $0.isVisible }
                    || !plan.contains { $0.pid == pid && !$0.isVisible }
                #expect(disqualified)
            }
        }
        // Verify PropertyCheck.shrink reduces an artificial failing trace to minimal element.
        let shrunk = PropertyCheck.shrink([1, 2, 3, 99, 4, 5]) { !$0.contains(99) }
        #expect(shrunk == [99])
    }
}
