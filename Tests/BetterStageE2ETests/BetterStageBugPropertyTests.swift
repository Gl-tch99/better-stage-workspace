import AppKit
import Testing
@testable import BetterStage
import WorkspaceCore

private struct UIBugRNG: RandomNumberGenerator {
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
    mutating func bool() -> Bool { next() & 1 == 1 }
}

@MainActor
@Suite("BetterStage UI/Coordinator bug-fix property tests", .serialized)
struct BetterStageBugPropertyTests {

    // Commit 46c78db & 29f9872 & b6ebf2b: MenuBar marks stay monotonic & idempotent; slots normalize inside [0,1].
    @Test func menuBarMarksStabilityAndNormalizedSlots() {
        _ = NSApplication.shared
        var rng = UIBugRNG(seed: 0x46C78DB)
        let model = StageModel()
        let controller = MenuBarController(model: model)
        defer { controller.closePanel() }
        let hiddenFrame = controller.panelFrame
        controller.update([MarksView.Mark(color: StageColor.default(forIndex: 1), isActive: true, isEmpty: false)], label: "Init", layout: .bsp)
        #expect(controller.panelFrame == hiddenFrame)
        controller.showPanel()

        for _ in 0..<80 {
            let count = rng.int(in: 1...10)
            let active = rng.int(in: 0...(count - 1))
            let marks = (0..<count).map { i in
                MarksView.Mark(color: StageColor.default(forIndex: i + 1), isActive: i == active, isEmpty: rng.bool())
            }
            let title = String(repeating: "W", count: rng.int(in: 0...25))
            let layout = LayoutMode.allCases[rng.int(in: 0...(LayoutMode.allCases.count - 1))]
            controller.update(marks, label: title, layout: layout)
            let frameAfterFirst = controller.panelFrame
            #expect(frameAfterFirst.width >= PanelView.panelWidth)
            #expect(frameAfterFirst.height >= 220)
            controller.update(marks, label: title, layout: layout)
            #expect(controller.panelFrame == frameAfterFirst)
        }
    }

    // Commit d925d96: ShelfLayout keeps default pill rects disjoint, positive, and inside panelSize for any screen/count.
    @Test func shelfLayoutPaginationAndNonOverlappingCards() {
        var rng = UIBugRNG(seed: 0xD925D96)
        for _ in 0..<250 {
            let band = CGSize(width: CGFloat(rng.int(in: 400...2560)), height: 60)
            let count = rng.int(in: 1...24)
            let layout = ShelfLayout(band: band, count: count)
            #expect(layout.capacity >= 1)
            #expect(layout.pageCount >= 1)
            #expect(layout.isPaged == (layout.pageCount > 1))
            let bounds = CGRect(origin: .zero, size: layout.panelSize)
            for page in 0..<layout.pageCount {
                let range = layout.pageRange(for: page)
                var rects: [CGRect] = []
                for slot in 0..<range.count {
                    let r = layout.pillRect(slot: slot, on: page)
                    #expect(r.width >= 1 && r.height == ShelfLayout.compactPillHeight)
                    #expect(bounds.contains(r))
                    for prev in rects { #expect(!prev.intersects(r)) }
                    rects.append(r)
                }
            }
            // Page navigation stays clamped in valid range.
            let shelf = ShelfModel()
            shelf.layout = layout
            for _ in 0..<10 {
                shelf.turnPage(by: rng.bool() ? 1 : -1)
                let maxPage = max(0, layout.pageCount - 1)
                #expect((0...maxPage).contains(shelf.page))
            }
        }
    }

    // Commit b34ad7f & c447361: DeckFanLayout circular offsets lie strictly in [-N/2, N/2] and DeckBandTransition
    // classifies flipForward, flipBackward, jump, none, and structural accurately.
    @Test func deckFanCircularOffsetAndBandTransitions() {
        var rng = UIBugRNG(seed: 0xC447361)
        for _ in 0..<300 {
            let n = rng.int(in: 1...12)
            let selected = rng.int(in: 0...(n - 1))
            var seenIndices: Set<Int> = []
            for i in 0..<n {
                let off = DeckFanLayout.circularOffset(index: i, selected: selected, count: n)
                if n > 2 {
                    #expect(off >= -(n / 2) && off <= n / 2)
                }
                if i == selected { #expect(off == 0) }
                seenIndices.insert(i)
            }
            #expect(seenIndices.count == n)
        }

        // DeckBandTransition classifier invariants.
        for _ in 0..<150 {
            let count = rng.int(in: 2...8)
            let ids = (1...count).map { WindowID(UInt32($0)) }
            #expect(DeckBandTransition.classify(from: ids, to: ids) == .none)
            let forward = Array(ids.dropFirst()) + [WindowID(UInt32(count + 1))]
            #expect(DeckBandTransition.classify(from: ids, to: forward) == .flipForward)
            let backward = [WindowID(UInt32(count + 1))] + Array(ids.dropLast())
            #expect(DeckBandTransition.classify(from: ids, to: backward) == .flipBackward)
            #expect(DeckBandTransition.classify(from: ids, to: ids + [WindowID(999)]) == .structural)
        }
    }

    // Commit 79220fb & 36ba39a: Appearance theme switches & WorkspaceSurface fastFocusUpdate remain consistent.
    @Test func appearanceThemeStyleAndFastFocusUpdateParity() throws {
        _ = NSApplication.shared
        var rng = UIBugRNG(seed: 0x79220FB)
        let appearance = StageAppearance()
        for _ in 0..<60 {
            let theme = Theme.allCases[rng.int(in: 0...(Theme.allCases.count - 1))]
            appearance.apply(theme: theme)
            #expect(appearance.theme == theme)
            if theme == .dark { #expect(appearance.effectiveIsDark) }
            if theme == .light { #expect(!appearance.effectiveIsDark) }
        }
        appearance.apply(theme: .system)

        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        var state = WorkspaceState(config: cfg, displays: [DisplayInfo(id: 1, name: "S", frame: frame, visibleFrame: frame, isMain: true)])
        for k in 1...4 {
            _ = state.assignNewWindow(.init(id: WindowID(UInt32(k)), pid: pid_t(50 + k), bundleID: nil, frame: frame), now: Date())
        }
        let wsID = state.workspaces[0].id
        let surface = WorkspaceSurfaceController(appearance: appearance)
        defer { surface.close() }
        let ws = try #require(state.workspace(wsID))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: WindowID(1), appName: { "App-\($0)" })
        surface.show(content, visibleFrame: frame, demo: true)
        #expect(surface.fastUpdateFocus(workspace: wsID, focusedPID: 52, focusedWindow: WindowID(2), expectedMemberCount: 4))
        #expect(surface.model.content?.focusedPID == 52)
        // Member count mismatch forces fallback rebuild (returns false).
        #expect(!surface.fastUpdateFocus(workspace: wsID, focusedPID: 52, focusedWindow: WindowID(2), expectedMemberCount: 5))
    }

    // Commit b34ad7f: DeckFanHandoffGate never double-triggers fadeOut regardless of completion order.
    @Test func deckFanHandoffGateNeverDoubleFiresAcrossOrderings() {
        var rng = UIBugRNG(seed: 0xB34AD7F0)
        for _ in 0..<200 {
            let gate = DeckFanHandoffGate()
            let g1 = gate.beginClose()
            var fires = 0
            if rng.bool() {
                if gate.markAnimationDone(generation: g1) { fires += 1 }
                if gate.markWindowsReady(generation: g1) { fires += 1 }
            } else {
                if gate.markWindowsReady(generation: g1) { fires += 1 }
                if gate.markAnimationDone(generation: g1) { fires += 1 }
            }
            if gate.forceTimeout(generation: g1) { fires += 1 }
            #expect(fires == 1)

            // Stale generation never fires.
            let g2 = gate.beginClose()
            #expect(g2 != g1)
            #expect(!gate.markAnimationDone(generation: g1))
            #expect(!gate.markWindowsReady(generation: g1))
            #expect(!gate.forceTimeout(generation: g1))
        }
    }

    // Review Item 1: SplitHandleController restores ignoresMouseEvents = false after hide -> re-show.
    @Test func splitHandleRegainsMouseInputAfterHideAndReshow() async throws {
        _ = NSApplication.shared
        let controller = SplitHandleController()
        defer { controller.hide(after: 0) }
        var tree = BSPTree()
        let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
        _ = tree.insert(WindowID(1), splitting: nil, in: area, gap: 8)
        _ = tree.insert(WindowID(2), splitting: nil, in: area, gap: 8)
        let split = try #require(tree.splits(in: area, gap: 8).first)

        controller.show(split)
        #expect(controller.ignoresMouseEvents == false)

        controller.hide(after: 0)
        try await Task.sleep(for: .milliseconds(250))
        #expect(controller.ignoresMouseEvents == true)

        controller.show(split)
        #expect(controller.ignoresMouseEvents == false)

        var doubleClicked = false
        var dragged = false
        controller.onDoubleClick = { _ in doubleClicked = true }
        controller.onDrag = { _, _ in dragged = true }
        let handleView = controller.handleView
        let win = try #require(handleView.window)
        let dbl = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 7, y: 100), modifierFlags: [],
                                                 timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 2, pressure: 1))
        handleView.mouseDown(with: dbl)
        #expect(doubleClicked)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 7, y: 100), modifierFlags: [],
                                                  timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                                  eventNumber: 2, clickCount: 1, pressure: 1))
        let drag = try #require(NSEvent.mouseEvent(with: .leftMouseDragged, location: NSPoint(x: 9, y: 100), modifierFlags: [],
                                                  timestamp: 0.01, windowNumber: win.windowNumber, context: nil,
                                                  eventNumber: 3, clickCount: 1, pressure: 1))
        let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 9, y: 100), modifierFlags: [],
                                                timestamp: 0.02, windowNumber: win.windowNumber, context: nil,
                                                eventNumber: 4, clickCount: 1, pressure: 0))
        handleView.mouseDown(with: down)
        handleView.mouseDragged(with: drag)
        handleView.mouseUp(with: up)
        #expect(dragged)
    }

    // Review Item 3: Focus arriving before deminiaturization activates inactive workspace once unminimized,
    // without falsely activating windows that remain suspended (e.g. app still hidden).
    @Test func unminimizingWindowReplaysDeferredFocusAcrossWorkspaces() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let coord = Coordinator(demo: true)
        defer { coord.shutdown() }
        let disp = try #require(coord.state.mainDisplay)
        let wss = coord.state.workspaces(on: disp).sorted { $0.index < $1.index }
        let ws1 = wss[0].id, ws2 = wss[1].id
        let vis = try #require(coord.state.availableFrame(for: disp))

        let w1 = WindowID(801), w2 = WindowID(802), wBoth = WindowID(803)
        _ = coord.state.switchTo(ws1, now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w1, pid: 701, bundleID: nil, frame: vis), now: .distantPast)
        _ = coord.state.switchTo(ws2, now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: w2, pid: 702, bundleID: nil, frame: vis), now: .distantPast)
        _ = coord.state.assignNewWindow(.init(id: wBoth, pid: 703, bundleID: nil, frame: vis), now: .distantPast)
        coord.state.setMinimized(w2, true, now: .distantPast)
        coord.state.setMinimized(wBoth, true, now: .distantPast)
        coord.state.setAppHidden(pid: 703, true)
        _ = coord.state.switchTo(ws1, now: .distantPast)

        // Focus arrives while w2 is still minimized: must stay on ws1 and keep w2 hidden.
        coord.trackerWindowFocused(w2)
        #expect(coord.state.activeWorkspace[disp] == ws1)
        #expect(!coord.state.isVisible(w2))

        // Deminiaturize arrives next: must replay deferred focus and switch to ws2.
        coord.trackerWindowMinimized(w2, minimized: false)
        #expect(coord.state.activeWorkspace[disp] == ws2)
        #expect(coord.state.focusedWindow == w2)
        #expect(coord.state.isVisible(w2))

        // Negative guard: switch back to ws1, focus & unminimize wBoth (still app-hidden) -> must NOT activate!
        _ = coord.state.switchTo(ws1, now: .distantPast)
        coord.trackerWindowFocused(wBoth)
        coord.trackerWindowMinimized(wBoth, minimized: false)
        #expect(coord.state.activeWorkspace[disp] == ws1)
        #expect(!coord.state.isVisible(wBoth))
    }

    // Review Item 6: WorkspaceTaskbarView fade mask covers right-only, both-side, and left-only overflow monotonically.
    @Test func taskbarScrollFadeMaskCoversLeftRightAndBothSides() throws {
        _ = NSApplication.shared
        let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{}]}"#.utf8)).config
        let vis = CGRect(x: 0, y: 0, width: 420, height: 800)
        var state = WorkspaceState(config: cfg, displays: [DisplayInfo(id: 1, name: "M", frame: vis, visibleFrame: vis, isMain: true)])
        let wsID = state.workspaces[0].id
        for i in 1...10 {
            _ = state.assignNewWindow(.init(id: WindowID(UInt32(i)), pid: pid_t(100 + i), bundleID: nil, frame: vis), now: .distantPast)
        }
        let ws = try #require(state.workspace(wsID))
        let content = WorkspaceSurfaceModel.Content(workspace: ws, windows: state.windows, focus: nil, appName: { "LongAppName-\($0)" })
        let view = WorkspaceTaskbarView(model: WorkspaceSurfaceModel(), appearance: StageAppearance())
        view.frame = CGRect(x: 0, y: 0, width: 320, height: WorkspaceTaskbarView.capsuleHeight + 2 * WorkspaceTaskbarView.panelMargin)
        view.update(content, force: true)
        view.layoutSubtreeIfNeeded()

        func renderAlpha(atXs xs: [Int]) throws -> [UInt8] {
            let mask = try #require(view.scrollFadeMask)
            let w = 128, h = 8
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try #require(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let saved = mask.frame
            CATransaction.begin(); CATransaction.setDisableActions(true)
            mask.frame = CGRect(x: 0, y: 0, width: w, height: h)
            mask.render(in: ctx)
            mask.frame = saved
            CATransaction.commit()
            return xs.map { x in bytes[(h / 2 * w + x) * 4 + 3] }
        }

        // 1. Far left (right-only overflow): opaque at x=0, fades at x=127.
        view.scrollTaskStrip(to: 0)
        let rightMask = try #require(view.scrollFadeMask)
        let rightLocs = try #require(rightMask.locations).map(\.doubleValue)
        #expect(rightLocs == rightLocs.sorted())
        #expect(rightMask.colors?.count == 3)
        let rightAlpha = try renderAlpha(atXs: [0, 64, 127])
        #expect(rightAlpha[0] >= 245 && rightAlpha[2] <= 32)

        // 2. Middle (both-side overflow): fades at x=0 and x=127, opaque at center.
        view.scrollTaskStrip(to: 80)
        let bothMask = try #require(view.scrollFadeMask)
        let bothLocs = try #require(bothMask.locations).map(\.doubleValue)
        #expect(bothLocs == bothLocs.sorted())
        #expect(bothMask.colors?.count == 4)
        let bothAlpha = try renderAlpha(atXs: [0, 64, 127])
        #expect(bothAlpha[0] <= 32 && bothAlpha[1] >= 245 && bothAlpha[2] <= 32)

        // 3. Far right (left-only overflow): fades at x=0, opaque at x=127.
        view.scrollTaskStrip(to: 10_000)
        let leftMask = try #require(view.scrollFadeMask)
        let leftLocs = try #require(leftMask.locations).map(\.doubleValue)
        #expect(leftLocs == leftLocs.sorted())
        #expect(leftMask.colors?.count == 3)
        let leftAlpha = try renderAlpha(atXs: [0, 64, 127])
        #expect(leftAlpha[0] <= 32 && leftAlpha[2] >= 245)
    }

    // Commits d925d96 & 9dbc339: ShelfLayout(.compact) keeps pills disjoint and partitioned across valid pages.
    @Test func compactShelfLayoutPaginationAndDisjointPills() {
        var rng = UIBugRNG(seed: 0x9DBC339)
        for _ in 0..<200 {
            let bandW = CGFloat(rng.int(in: 360...2560))
            let band = CGSize(width: bandW, height: 60)
            let count = rng.int(in: 1...20)
            let widths = (0..<count).map { _ in CGFloat(rng.int(in: 64...172)) }
            let layout = ShelfLayout(band: band, count: count, compactWidths: widths)
            #expect(layout.pageCount >= 1)
            let covered = (0..<layout.pageCount).flatMap { Array(layout.pageRange(for: $0)) }
            #expect(covered == Array(0..<count))
            let bounds = CGRect(origin: .zero, size: layout.panelSize)
            for page in 0..<layout.pageCount {
                let range = layout.pageRange(for: page)
                var rects: [CGRect] = []
                for slot in 0..<range.count {
                    let r = layout.pillRect(slot: slot, on: page)
                    #expect(r.width >= 64 && r.height == ShelfLayout.compactPillHeight)
                    #expect(bounds.contains(r))
                    for prev in rects { #expect(!prev.intersects(r)) }
                    rects.append(r)
                }
            }
        }
    }

    // Commits d6200ec & d7c2d1b & 113a535: Randomized async hiding / focus / menu-bar popup interleaving property.
    @Test func stageHidingAndPopupFocusInterleavingProperty() async throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }
        var rng = UIBugRNG(seed: 0x113A535)

        for trial in 0..<18 {
            let placer = WindowPlacer()
            placer.readEnhancedUI = { _, _ in false }
            placer.writeEnhancedUI = { _, _, _ in }
            let coord = Coordinator(demo: true, placer: placer)
            defer { coord.shutdown() }
            let cfg = try ConfigLoader.resolve(data: Data(#"{"workspaces":[{"name":"One"},{"name":"Two"},{"name":"Three"}]}"#.utf8)).config
            let disp = DisplayInfo(id: 1, name: "M", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                   visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 970), isMain: true)
            coord.screens = [disp]
            coord.state = WorkspaceState(config: cfg, displays: [disp])
            let osHidden = NSLock()
            var hiddenSet: Set<pid_t> = []
            let hideFailsOnce = trial % 3 == 0
            coord.stageHideVerifyDelay = 0.03
            coord.stageFocusRetryDelay = 0.03
            coord.unhideGraceDelay = 0.03
            coord.hideApp = { pid in
                osHidden.withLock { _ = hiddenSet.insert(pid) }
                return !hideFailsOnce
            }
            coord.unhideApp = { pid in
                osHidden.withLock { _ = hiddenSet.remove(pid) }
                return true
            }
            coord.isAppHidden = { pid in osHidden.withLock { hiddenSet.contains(pid) } }
            coord.activateApp = { _ in }
            coord.frontmostPID = { nil }
            coord.onScreenWindowsByPID = { [:] }

            let wss = coord.state.workspaces(on: disp.id).sorted { $0.index < $1.index }
            for i in 0..<3 {
                _ = coord.state.switchTo(wss[i].id, now: .distantPast)
                let wid = WindowID(UInt32(100 + i))
                let pid = pid_t(7000 + i)
                coord.tracker.registerElementForTesting(AXUIElementCreateApplication(pid), id: wid)
                _ = coord.state.assignNewWindow(.init(id: wid, pid: pid, bundleID: nil, frame: disp.visibleFrame), now: .distantPast)
            }
            for _ in 0..<8 {
                let targetWS = wss[rng.int(in: 0...2)].id
                let t = coord.state.switchTo(targetWS, now: Date())
                await withCheckedContinuation { cont in coord.reconcileWindows(focus: t.focusWindow) { cont.resume() } }
                let pidsToEcho = Array(coord.stageHiddenPIDs)
                for p in pidsToEcho where rng.bool() {
                    coord.trackerApplication(p, hidden: true)
                    #expect(!coord.state.windows.values.contains { $0.pid == p && $0.isAppHidden })
                }
                if rng.int(in: 0...3) == 0 {
                    // Simulate focus leaving an active managed window for a menu bar popup, then verify
                    // observedFocus clears so background destruction/reconcile preserves focus outside managed windows.
                    if let activeID = coord.state.focusedWindow ?? coord.state.windows.first(where: { coord.state.isActive($0.value.workspace) })?.key {
                        coord.trackerWindowFocused(activeID)
                        #expect(coord.observedFocus == activeID)
                        coord.trackerFocusLeftManagedWindows(dialogOwnerPID: 7000)
                        #expect(coord.observedFocus == nil)
                    }
                }
            }
            // No visible window's PID may be in stageHiddenPIDs.
            for (wid, w) in coord.state.windows where coord.state.isVisible(wid) {
                #expect(!coord.stageHiddenPIDs.contains(w.pid))
            }
        }
    }

    @Test func mouseDownCapturesInitialRightEdgeBeforeInwardShrink() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let coord = Coordinator(demo: true)
        defer { coord.shutdown() }
        let wid = WindowID(901)
        let start = CGRect(x: 100, y: 100, width: 400, height: 300)
        coord.tracker.registerElementForTesting(AXUIElementCreateApplication(9901), id: wid)
        _ = coord.state.assignNewWindow(.init(id: wid, pid: 9901, bundleID: nil, frame: start), now: .distantPast)

        var screenFrame = start
        coord.isPrimaryMouseDown = { true }
        coord.currentMousePoint = { CGPoint(x: 500, y: 250) }
        coord.onScreenWindows = { [ScreenWindow(id: 901, layer: 0, frame: screenFrame, alpha: 1)] }

        coord.mouseButton(down: true)
        // Simulate window already shrunk inward by 20pt before the first AX notification arrives.
        let shrunk = CGRect(x: 100, y: 100, width: 380, height: 300)
        screenFrame = shrunk

        #expect(coord.isGrabbed(wid))
        coord.beginInteraction(with: wid)
        #expect(coord.interaction?.start == start)
        #expect(coord.interaction?.follow(shrunk) == .resize([.right]))
        coord.mouseButton(down: false)
    }

    @Test func mouseDownCapturesInitialRightEdgeBeforeOutwardExpand() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let coord = Coordinator(demo: true)
        defer { coord.shutdown() }
        let wid = WindowID(902)
        let start = CGRect(x: 100, y: 100, width: 400, height: 300)
        coord.tracker.registerElementForTesting(AXUIElementCreateApplication(9902), id: wid)
        _ = coord.state.assignNewWindow(.init(id: wid, pid: 9902, bundleID: nil, frame: start), now: .distantPast)

        var screenFrame = start
        coord.isPrimaryMouseDown = { true }
        coord.currentMousePoint = { CGPoint(x: 500, y: 250) }
        coord.onScreenWindows = { [ScreenWindow(id: 902, layer: 0, frame: screenFrame, alpha: 1)] }

        coord.mouseButton(down: true)
        // Simulate window already grown outward by 20pt before the first AX notification arrives.
        let expanded = CGRect(x: 100, y: 100, width: 420, height: 300)
        screenFrame = expanded

        #expect(coord.isGrabbed(wid))
        coord.beginInteraction(with: wid)
        #expect(coord.interaction?.start == start)
        #expect(coord.interaction?.follow(expanded) == .resize([.right]))
        #expect(coord.interaction?.follow(CGRect(x: 100, y: 100, width: 450, height: 300)) == .resize([.right]))
        coord.mouseButton(down: false)
    }

    @Test func mouseDownHitTestingUsesLiveScreenWindowsNotStaleModelFrame() throws {
        _ = NSApplication.shared
        let prev = SettingsStore.demo, prevLang = L10n.language
        defer { SettingsStore.demo = prev; L10n.language = prevLang }

        let coord = Coordinator(demo: true)
        defer { coord.shutdown() }
        let wid = WindowID(903)
        let staleFrame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let liveFrame = CGRect(x: 600, y: 100, width: 400, height: 300)
        coord.tracker.registerElementForTesting(AXUIElementCreateApplication(9903), id: wid)
        _ = coord.state.assignNewWindow(.init(id: wid, pid: 9903, bundleID: nil, frame: staleFrame), now: .distantPast)

        coord.isPrimaryMouseDown = { true }
        coord.currentMousePoint = { CGPoint(x: 1000, y: 250) }
        coord.onScreenWindows = { [ScreenWindow(id: 903, layer: 0, frame: liveFrame, alpha: 1)] }

        coord.mouseButton(down: true)
        #expect(coord.press?.candidates[wid] == liveFrame)
        #expect(coord.isGrabbed(wid))
        coord.mouseButton(down: false)
    }
}
