import CoreGraphics
import Foundation

public struct WorkspaceState: Sendable {
    public static let echoWindow: TimeInterval = 0.6, resizeStep = 0.05
    static let fallbackArea = CGRect(x: 0, y: 0, width: 1600, height: 1000)

    public private(set) var workspaces: [Workspace]
    private var workspaceIndex: [WorkspaceID: Int] = [:], availableFrames: [DisplayID: CGRect] = [:], activeWorkspaceSet: Set<WorkspaceID> = []
    public private(set) var displays: [DisplayInfo] = [], previousWorkspace: [DisplayID: WorkspaceID] = [:], windows: [WindowID: ManagedWindow] = [:]
    public private(set) var activeWorkspace: [DisplayID: WorkspaceID] = [:] { didSet { activeWorkspaceSet = Set(activeWorkspace.values) } }
    public private(set) var focusedWindow: WindowID?, focusedDisplay: DisplayID?
    public let appRules: [String: AppRoute], floatRules: [FloatRule], stage: StageSettings, layout: LayoutSettings, dim: DimSettings
    private var programmaticUntil: Date = .distantPast, echoUntil: [WindowID: Date] = [:], zoomEchoUntil: [WindowID: Date] = [:], minimumCount = 0
    private var focusSequence: UInt64 = 0, lastFocusedRank: [WindowID: UInt64] = [:]

    public init(config: ResolvedConfig, displays: [DisplayInfo]) {
        workspaces = config.workspaces.map { var ws = Workspace(id: $0.id, index: $0.index, name: $0.name, color: $0.color); ws.layout = $0.layout ?? config.layout.defaultMode; return ws }
        appRules = config.appRules; floatRules = config.floatRules; stage = config.stage; layout = config.layout; dim = config.dim
        workspaceIndex = Dictionary(uniqueKeysWithValues: workspaces.enumerated().map { ($1.id, $0) }); updateDisplays(displays)
    }

    public func workspace(_ id: WorkspaceID) -> Workspace? { workspaceIndex[id].map { workspaces[$0] } }
    public func workspaces(on display: DisplayID) -> [Workspace] { workspaces.filter { $0.display == display } }
    public func display(_ id: DisplayID) -> DisplayInfo? { displays.first { $0.id == id } }
    public var mainDisplay: DisplayID? { (displays.first(where: \.isMain) ?? displays.first)?.id }
    public var operationDisplay: DisplayID? { focusedDisplay.flatMap(display)?.id ?? mainDisplay }
    public func isActive(_ workspace: WorkspaceID) -> Bool { activeWorkspaceSet.contains(workspace) }

    public func isVisible(_ window: WindowID) -> Bool {
        guard let m = windows[window], !m.isSuspended, isActive(m.workspace), let ws = workspace(m.workspace) else { return false }
        let isPane = m.isFloating || (ws.layout.isTiling ? ws.tiles(m.id) : representative(for: m.pid, in: ws) == m.id)
        guard isPane && !(ws.layout == .stack && ws.stack.contains(window) && ws.stack.front != window) else { return false }
        return !(ws.layout == .bsp && ws.zoomedWindow != nil && ws.tree.contains(window) && ws.zoomedWindow != window)
    }

    public func isZoomed(_ workspaceID: WorkspaceID) -> Bool { workspace(workspaceID)?.zoomedWindow != nil }
    public func zoomedWindow(in workspaceID: WorkspaceID) -> WindowID? { workspace(workspaceID)?.zoomedWindow }
    public func tuckedTiledWindows(in workspaceID: WorkspaceID) -> [WindowID] {
        guard let ws = workspace(workspaceID), ws.layout == .bsp, let z = ws.zoomedWindow else { return [] }
        return ws.windowOrder.filter { $0 != z && ws.tree.contains($0) && windows[$0]?.isSuspended == false }
    }
    public func canToggleZoom(in workspaceID: WorkspaceID? = nil, allowFallback: Bool = false) -> Bool {
        guard let id = workspaceID ?? operationWorkspace, let ws = workspace(id),
              ws.layout == .bsp, ws.tree.windows.count >= 2 else { return false }
        if ws.zoomedWindow != nil || allowFallback || focusedWindow == nil { return true }
        return focusedInTree?.workspace == id
    }

    public func deck(of workspace: WorkspaceID) -> [WindowID] { (self.workspace(workspace)?.layout == .stack ? self.workspace(workspace)?.stack.windows : nil) ?? [] }
    public func deckBand(of workspace: WorkspaceID) -> CGRect? {
        guard let ws = self.workspace(workspace), ws.layout == .stack, let a = area(of: workspace) else { return nil }; return ws.stack.band(in: a)
    }
    public func availableFrame(for display: DisplayID) -> CGRect? { availableFrames[display] }
    public func shelfFrame(for display: DisplayID) -> CGRect? { self.display(display).map { StageGeometry.shelfFrame(visibleFrame: $0.visibleFrame, settings: stage) } }
    public func area(of workspace: WorkspaceID) -> CGRect? { self.workspace(workspace)?.display.flatMap(availableFrame) }

    public func placedFrame(of id: WindowID) -> CGRect? {
        guard let w = windows[id], let i = workspaceIndex[w.workspace], let d = workspaces[i].display, let a = availableFrames[d] else { return windows[id]?.frame }
        let g = CGFloat(layout.innerGap)
        switch workspaces[i].layout {
        case .bsp:
            if workspaces[i].zoomedWindow == id { return a }
            return workspaces[i].tree.frame(of: id, in: a, gap: g) ?? w.frame
        case .stack: return workspaces[i].stack.frame(of: id, in: a, gap: g) ?? w.frame
        case .float: return w.frame
        }
    }

    public func placedFrames(in workspace: WorkspaceID) -> [WindowID: CGRect] {
        guard let ws = self.workspace(workspace) else { return [:] }
        var frames = tiledFrames(in: workspace)
        if ws.layout == .bsp, let z = ws.zoomedWindow, let a = area(of: workspace), frames[z] != nil { frames[z] = a }
        for id in ws.windowOrder where frames[id] == nil { frames[id] = windows[id]?.frame }; return frames
    }

    public func previewOrder(of workspace: WorkspaceID) -> [WindowID] {
        guard let ws = self.workspace(workspace) else { return [] }
        let reps = ws.layout == .float ? paneRepresentatives(in: ws) : [:], stackSet = ws.layout == .stack ? Set(ws.stack.windows) : []
        var suspended: [WindowID] = [], tiled: [WindowID] = [], floating: [WindowID] = []
        for id in ws.windowOrder.reversed() {
            guard let w = windows[id] else { continue }
            if w.isSuspended { suspended.append(id) } else if w.isFloating { floating.append(id) }
            else if ws.layout == .bsp { if ws.tree.contains(id) { tiled.append(id) } }
            else if ws.layout == .stack { if stackSet.contains(id) { tiled.append(id) } }
            else if reps[w.pid] == id { floating.append(id) }
        }
        return suspended + tiled + floating
    }

    public func windowsToDim() -> Set<WindowID> { windowsToDim(focusedWindow: focusedWindow) }
    public func visibleTiledWindows(in workspaceID: WorkspaceID) -> [WindowID] {
        guard let ws = workspace(workspaceID), ws.layout == .bsp else { return [] }
        return ws.tree.windows.filter { windows[$0]?.isSuspended == false && isVisible($0) }
    }
    /// Returns the focused window ID when it is a visible tiled window in a multi-tile `.bsp` workspace.
    public func focusedTiledWindow(in workspaceID: WorkspaceID, focus: WindowID?) -> WindowID? {
        guard let focus, let ws = workspace(workspaceID), ws.layout == .bsp,
              ws.tree.contains(focus), windows[focus]?.isSuspended == false, isVisible(focus) else { return nil }
        var count = 0
        for id in ws.tree.windows where windows[id]?.isSuspended == false && isVisible(id) {
            count += 1
            if count >= 2 { return focus }
        }
        return nil
    }
    public func windowsToDim(focusedWindow activeFocus: WindowID?) -> Set<WindowID> {
        guard dim.enabled, let focused = activeFocus, let fw = windows[focused], isVisible(focused),
              let activeDisp = workspace(fw.workspace)?.display else { return [] }
        var result: Set<WindowID> = []
        for (display, active) in activeWorkspace {
            guard let ws = workspace(active) else { continue }
            let reps = ws.layout == .float ? paneRepresentatives(in: ws) : [:]
            var shown: [(id: WindowID, pid: Int32)] = []
            for id in ws.windowOrder {
                guard let w = windows[id], !w.isSuspended else { continue }
                if w.isFloating || (ws.layout == .bsp ? (ws.tree.contains(id) && (ws.zoomedWindow == nil || ws.zoomedWindow == id)) : ws.layout == .stack ? ws.stack.front == id : reps[w.pid] == id) { shown.append((id, w.pid)) }
            }
            guard shown.count > 1, let keep = display == activeDisp ? fw.pid : shown.first?.pid, shown.contains(where: { $0.pid == keep }) else { continue }
            for e in shown where e.pid != keep { result.insert(e.id) }
        }
        return result
    }

    public struct PlacementEntry: Equatable, Sendable {
        public let id: WindowID, pid: Int32, workspace: WorkspaceID, display: DisplayID?, frame: CGRect, isVisible: Bool, isTiled: Bool
    }

    public func placementPlan(excluding excluded: WindowID? = nil) -> [PlacementEntry] {
        let gap = CGFloat(layout.innerGap); var plan: [PlacementEntry] = []; plan.reserveCapacity(windows.count)
        for ws in workspaces where !ws.windowOrder.isEmpty {
            let active = activeWorkspaceSet.contains(ws.id); var frames: [WindowID: CGRect] = [:], tiledSet: Set<WindowID>?
            if let d = ws.display, let a = availableFrames[d] {
                if ws.layout == .bsp {
                    frames = ws.tree.frames(in: a, gap: gap)
                    if let z = ws.zoomedWindow, frames[z] != nil { frames[z] = a }
                } else if ws.layout == .stack { frames = ws.stack.frames(in: a, gap: gap) }
            } else if ws.layout == .bsp { tiledSet = Set(ws.tree.windows) } else if ws.layout == .stack { tiledSet = Set(ws.stack.windows) }
            let reps = active && ws.layout == .float ? paneRepresentatives(in: ws) : [:]
            for id in ws.windowOrder where id != excluded {
                guard let w = windows[id], !w.isSuspended else { continue }
                let tiled = ws.layout.isTiling && (tiledSet?.contains(id) ?? (frames[id] != nil))
                let pane = w.isFloating || (ws.layout.isTiling ? tiled : reps[w.pid] == id)
                let behind = (ws.layout == .stack && tiled && ws.stack.front != id)
                    || (ws.layout == .bsp && tiled && ws.zoomedWindow != nil && ws.zoomedWindow != id)
                plan.append(PlacementEntry(id: id, pid: w.pid, workspace: ws.id, display: ws.display,
                                           frame: frames[id] ?? w.frame, isVisible: active && pane && !behind, isTiled: tiled))
            }
        }
        return plan
    }

    public func isTiled(_ id: WindowID) -> Bool { windows[id].flatMap { workspace($0.workspace)?.tiles(id) } ?? false }
    public func floatingWindows(in id: WorkspaceID) -> [WindowID] {
        guard let ws = workspace(id), ws.layout.isTiling else { return [] }
        return ws.windowOrder.filter { windows[$0]?.isFloating == true && windows[$0]?.isSuspended == false }
    }
    private func tiledFrames(in id: WorkspaceID) -> [WindowID: CGRect] {
        guard let ws = workspace(id), let a = area(of: id) else { return [:] }; let g = CGFloat(layout.innerGap)
        return ws.layout == .bsp ? ws.tree.frames(in: a, gap: g) : ws.layout == .stack ? ws.stack.frames(in: a, gap: g) : [:]
    }
    private var operationWorkspace: WorkspaceID? { operationDisplay.flatMap { activeWorkspace[$0] } }
    private var focusedInTree: (window: WindowID, workspace: WorkspaceID)? {
        guard let id = focusedWindow, let w = windows[id], isActive(w.workspace), let ws = workspace(w.workspace), ws.layout == .bsp, ws.tree.contains(id) else { return nil }
        return (id, w.workspace)
    }
    private func shouldFloat(_ d: WindowDescriptor) -> Bool { !d.isResizable || floatRules.contains { $0.matches(bundleID: d.bundleID, title: d.title) } }
    public func displayContaining(_ rect: CGRect) -> DisplayID? { DisplayInfo.display(containing: rect, in: displays) }

    public mutating func perform(_ command: Command, now: Date) -> Transition {
        switch command {
        case .switchTo(let id): return switchTo(id, now: now)
        case .switchNext: return switchRelative(by: 1, now: now)
        case .switchPrevious: return switchRelative(by: -1, now: now)
        case .backAndForth:
            guard let d = operationDisplay, let prev = previousWorkspace[d], workspace(prev)?.display == d else { return .none }
            return switchTo(prev, now: now)
        case .moveWindow(let id): return moveFocusedWindow(to: id, now: now)
        case .moveWindowAndFollow(let id): return moveFocusedWindowAndFollow(to: id, now: now)
        case .nextDeckApp: return flipDeck(by: 1)
        case .previousDeckApp: return flipDeck(by: -1)
        case .focus(let d): return focus(d)
        case .swap(let d): return swapFocused(d)
        case .resize(let s): return adjustFocusedSplit(by: s == .grow ? Self.resizeStep : -Self.resizeStep)
        case .balance: return balance()
        case .rotate: return rotateFocused()
        case .toggleLayout: return toggleLayout()
        case .setLayout(let m): return setLayout(m)
        case .toggleFloat: return toggleFloat()
        case .toggleZoom: return toggleZoom(now: now)
        }
    }

    public mutating func toggleZoom(target: WindowID? = nil, allowFallback: Bool = false, now: Date = .distantPast) -> Transition {
        guard let wsID: WorkspaceID = target.flatMap({ windows[$0]?.workspace }) ?? operationWorkspace,
              let ws = workspace(wsID), ws.layout == .bsp, ws.tree.windows.count >= 2,
              let d = ws.display, activeWorkspace[d] == wsID else { return .none }
        if let z = ws.zoomedWindow, target == nil || target == z {
            _ = clearZoom(in: wsID)
            if now != .distantPast { programmaticUntil = now.addingTimeInterval(Self.echoWindow) }
            var t = focusWindow(z); t.layoutChanged = true; return t
        }
        let chosen: WindowID
        if let target {
            guard ws.tree.contains(target), let w = windows[target], !w.isSuspended, !w.isFloating else { return .none }
            chosen = target
        } else if let f = focusedInTree, f.workspace == wsID {
            chosen = f.window
        } else if allowFallback || focusedWindow == nil {
            guard let first = ws.windowOrder.first(where: { ws.tree.contains($0) && windows[$0]?.isSuspended == false && windows[$0]?.isFloating == false }) else { return .none }
            chosen = first
        } else {
            return .none
        }
        clearZoomEcho(in: wsID)
        modify(wsID) { $0.zoomedWindow = chosen }
        if now != .distantPast {
            let until = now.addingTimeInterval(Self.echoWindow)
            programmaticUntil = until
            for peer in ws.tree.windows where peer != chosen { zoomEchoUntil[peer] = until }
        }
        echoUntil[chosen] = nil; zoomEchoUntil[chosen] = nil
        if let chosenWin = windows[chosen], let updatedWS = workspace(wsID) {
            _ = selectWindow(chosenWin, in: updatedWS, on: d)
        }
        return Transition(layoutChanged: true, focusWindow: chosen, focusDisplay: d)
    }

    public mutating func clearFocusEcho(for pid: Int32) {
        for (id, w) in windows where w.pid == pid { echoUntil[id] = nil; zoomEchoUntil[id] = nil }
    }
    public mutating func clearAllZooms() {
        for i in workspaces.indices { workspaces[i].zoomedWindow = nil }
        zoomEchoUntil.removeAll()
    }

    public mutating func switchTo(_ id: WorkspaceID, now: Date) -> Transition { switchTo(id, focusing: nil, now: now) }
    public mutating func switchToWindow(_ id: WindowID, now: Date) -> Transition {
        guard let w = windows[id], !w.isSuspended else { return .none }
        return switchTo(w.workspace, focusing: id, now: now)
    }

    public func preferredActivationWindow(
        for pid: Int32,
        preferActiveWorkspace: Bool = true,
        includeMinimized: Bool = true,
        includeHidden: Bool = false
    ) -> WindowID? {
        func best(in candidates: [WindowID], prioritizeFocused: Bool) -> WindowID? {
            candidates.min { lhs, rhs in
                if prioritizeFocused {
                    let lf = lhs == focusedWindow, rf = rhs == focusedWindow
                    if lf != rf { return lf }
                }
                let lr = lastFocusedRank[lhs] ?? 0, rr = lastFocusedRank[rhs] ?? 0
                if lr != rr { return lr > rr }
                guard let lw = windows[lhs], let rw = windows[rhs],
                      let lws = workspace(lw.workspace), let rws = workspace(rw.workspace) else {
                    return lhs < rhs
                }
                let li = lws.windowOrder.firstIndex(of: lhs) ?? .max
                let ri = rws.windowOrder.firstIndex(of: rhs) ?? .max
                if li != ri { return li < ri }
                if lws.index != rws.index { return lws.index < rws.index }
                return lhs < rhs
            }
        }

        let appWindows = windows.values.filter { $0.pid == pid && !$0.isFullscreen }
        guard !appWindows.isEmpty else { return nil }

        let nonSuspended = appWindows.filter { !$0.isSuspended }
        if preferActiveWorkspace {
            let activeNonSuspended = nonSuspended.filter { isActive($0.workspace) }.map(\.id)
            if let hit = best(in: activeNonSuspended, prioritizeFocused: true) { return hit }
        }
        if let hit = best(in: nonSuspended.map(\.id), prioritizeFocused: false) { return hit }

        if includeHidden {
            let hiddenOnly = appWindows.filter { $0.isAppHidden && !$0.isMinimized }
            if preferActiveWorkspace, let hit = best(in: hiddenOnly.filter { isActive($0.workspace) }.map(\.id), prioritizeFocused: false) {
                return hit
            }
            if let hit = best(in: hiddenOnly.map(\.id), prioritizeFocused: false) { return hit }
        }

        if includeMinimized {
            let minimizedOnly = appWindows.filter { $0.isMinimized }
            if preferActiveWorkspace, let hit = best(in: minimizedOnly.filter { isActive($0.workspace) }.map(\.id), prioritizeFocused: false) {
                return hit
            }
            if let hit = best(in: minimizedOnly.map(\.id), prioritizeFocused: false) { return hit }
        }

        return nil
    }

    private mutating func switchTo(_ id: WorkspaceID, focusing preferred: WindowID?, now: Date) -> Transition {
        guard let ws = workspace(id), let d = ws.display else { return .none }
        let changed = activeWorkspace[d] != id
        if changed { previousWorkspace[d] = activeWorkspace[d]; activeWorkspace[d] = id; programmaticUntil = now.addingTimeInterval(Self.echoWindow) }
        focusedDisplay = d
        let target = preferred.flatMap { windows[$0]?.isSuspended == false ? $0 : nil } ?? ws.windowOrder.first { wid in
            windows[wid]?.isSuspended == false && !(ws.layout == .bsp && ws.zoomedWindow != nil && ws.tree.contains(wid) && ws.zoomedWindow != wid)
        }
        guard let target else { focusedWindow = nil; return Transition(layoutChanged: changed, focusDisplay: d) }
        var t = focusWindow(target); t.layoutChanged = t.layoutChanged || changed; return t
    }

    private mutating func switchRelative(by offset: Int, now: Date) -> Transition {
        guard let d = operationDisplay, let cur = activeWorkspace[d] else { return .none }
        let list = workspaces(on: d); guard list.count > 1, let i = list.firstIndex(where: { $0.id == cur }) else { return .none }
        return switchTo(list[(i + offset + list.count) % list.count].id, now: now)
    }

    public mutating func moveFocusedWindow(to target: WorkspaceID, now: Date) -> Transition { focusedWindow.map { moveWindow($0, to: target, now: now) } ?? .none }
    public mutating func moveWindow(_ id: WindowID, to target: WorkspaceID, now: Date) -> Transition {
        moveWindow(id, to: target, now: now, focusSourceFallback: true)
    }



    public mutating func restoreWindowPlacement(
        _ id: WindowID,
        to target: WorkspaceID,
        floating: Bool,
        frame: CGRect,
        now: Date
    ) -> Transition {
        guard let original = windows[id],
              workspace(target)?.display != nil else {
            return .none
        }

        var transition = Transition.none

        // Move the window to its saved workspace.
        if original.workspace != target {
            transition = moveWindow(id, to: target, now: now)
        }

        guard let window = windows[id],
              let ws = workspace(window.workspace) else {
            return transition
        }

        if window.isFloating != floating {
            let previousRepresentative = representative(for: window.pid, in: ws)

            if floating {
                // Remove from both tiling structures.
                _ = removeFromTree(id, in: ws.id)
                modify(ws.id) {
                    $0.stack.remove(id)
                }

                windows[id]?.isFloating = true
                windows[id]?.hasFloatFrame = true
                _ = sanitizeZoom(in: ws.id)
            } else {
                windows[id]?.isFloating = false

                if ws.layout.isTiling {
                    insertTiled(
                        id,
                        in: ws.id,
                        nextTo: bspSplitTarget(in: ws.id, excluding: id)
                    )
                    _ = clearZoom(in: ws.id)
                }
            }

            _ = updateAppPane(
                for: window.pid,
                in: ws.id,
                replacing: previousRepresentative
            )
        }

        // Restore the saved frame.
        _ = updateFrame(id, to: frame)

        return Transition(layoutChanged: true)
    }



    private mutating func moveWindow(_ id: WindowID, to target: WorkspaceID, now: Date, focusSourceFallback: Bool) -> Transition {
        guard let win = windows[id], win.workspace != target, let td = workspace(target)?.display else { return .none }
        let src = win.workspace, sd = workspace(src)?.display; detach(win); windows[id]?.workspace = target
        if let sd, sd != td, let from = availableFrame(for: sd), let to = availableFrame(for: td) { windows[id]?.frame = FrameMath.remap(win.frame, from: from, to: to) }
        joinPane(id, in: target, atFront: true); zoomEchoUntil[id] = nil; echoUntil[id] = now.addingTimeInterval(Self.echoWindow)
        guard focusedWindow == id else { return Transition(layoutChanged: true) }
        focusedWindow = nil
        guard focusSourceFallback else { return Transition(layoutChanged: true, focusDisplay: sd) }
        let next = isActive(src) ? nextFocus(in: src) : nil; if let next { _ = focusWindow(next) }
        return Transition(layoutChanged: true, focusWindow: next, focusDisplay: sd)
    }

    public mutating func moveFocusedWindowAndFollow(to target: WorkspaceID, now: Date) -> Transition {
        guard let id = focusedWindow, moveWindow(id, to: target, now: now, focusSourceFallback: false) != .none else { return .none }
        var t = switchTo(target, focusing: id, now: now); t.layoutChanged = true; return t
    }

    public mutating func assignNewWindow(_ d: WindowDescriptor, now: Date) -> Transition {
        guard windows[d.id] == nil else { return .none }
        let route = d.bundleID.flatMap { appRules[$0] }.flatMap { workspace($0.workspace) != nil ? $0 : nil }
        guard let target = route?.workspace ?? operationWorkspace else { return .none }
        let wasZoomed = isZoomed(target)
        insert(d, into: target, atFront: true, floating: shouldFloat(d))
        guard !isActive(target) else { return Transition(layoutChanged: isTiled(d.id) || (wasZoomed && !isZoomed(target))) }
        if route?.follow == true { return switchTo(target, focusing: d.id, now: now) }
        echoUntil[d.id] = now.addingTimeInterval(Self.echoWindow)
        let fallbackFocus = operationWorkspace.flatMap(workspace).flatMap { ows in
            ows.windowOrder.first { windows[$0]?.isSuspended == false && !isTuckedByZoom($0, in: ows) }
        }
        return Transition(layoutChanged: true, focusWindow: fallbackFocus)
    }

    public mutating func adoptExistingWindow(_ d: WindowDescriptor, workspaceHint: WorkspaceID?, floating: Bool? = nil, hasFloatFrame: Bool? = nil) {
        guard windows[d.id] == nil, let target = workspaceHint.flatMap({ workspace($0)?.id }) ?? (displayContaining(d.frame) ?? mainDisplay).flatMap({ activeWorkspace[$0] }) else { return }
        insert(d, into: target, atFront: false, floating: floating ?? shouldFloat(d), hasFloatFrame: hasFloatFrame)
    }

    public mutating func removeWindow(_ id: WindowID, now: Date) -> Transition {
        guard let win = windows[id] else { return .none }
        let changed = detach(win); if win.minimumSize != .zero { minimumCount -= 1 }
        windows[id] = nil; echoUntil[id] = nil; zoomEchoUntil[id] = nil; lastFocusedRank[id] = nil; programmaticUntil = now.addingTimeInterval(Self.echoWindow)
        guard focusedWindow == id else { return Transition(layoutChanged: changed) }
        focusedWindow = nil; guard let next = isActive(win.workspace) ? nextFocus(in: win.workspace) : nil else { return Transition(layoutChanged: changed) }
        var t = focusWindow(next); t.layoutChanged = t.layoutChanged || changed; return t
    }

    public mutating func releaseWindow(_ id: WindowID) {
        guard let win = windows[id] else { return }; detach(win); if win.minimumSize != .zero { minimumCount -= 1 }
        windows[id] = nil; echoUntil[id] = nil; zoomEchoUntil[id] = nil; lastFocusedRank[id] = nil; if focusedWindow == id { focusedWindow = nil }
    }

    public mutating func focusWindow(_ id: WindowID) -> Transition {
        guard let w = windows[id], !w.isSuspended, let ws = workspace(w.workspace), let d = ws.display, activeWorkspace[d] == ws.id else { return .none }
        echoUntil[id] = nil; zoomEchoUntil[id] = nil; return Transition(layoutChanged: selectWindow(w, in: ws, on: d), focusWindow: id, focusDisplay: d)
    }

    public func isFocusEcho(_ id: WindowID, now: Date) -> Bool {
        if let until = echoUntil[id], now < until { return true }
        if let until = zoomEchoUntil[id], now < until { return true }
        guard now < programmaticUntil, let w = windows[id] else { return false }
        return !isActive(w.workspace)
    }

    public mutating func noteFocus(_ id: WindowID, now: Date) -> Transition {
        guard let w = windows[id], !w.isSuspended, let ws = workspace(w.workspace), let d = ws.display,
              !isFocusEcho(id, now: now) else { return .none }
        echoUntil[id] = nil; zoomEchoUntil[id] = nil
        let active = activeWorkspace[d] == ws.id
        let revealed = selectWindow(w, in: ws, on: d); guard !active else { return Transition(layoutChanged: revealed, focusDisplay: d) }
        previousWorkspace[d] = activeWorkspace[d]; activeWorkspace[d] = ws.id
        return Transition(layoutChanged: true, focusWindow: id, focusDisplay: d)
    }

    public mutating func noteFocusedDisplay(_ display: DisplayID) -> Transition { if self.display(display) != nil { focusedDisplay = display }; return .none }
    public mutating func restoreFocusHistory(from previous: WorkspaceState) {
        var maxRank: UInt64 = 0
        lastFocusedRank.removeAll(keepingCapacity: true)
        for (id, rank) in previous.lastFocusedRank where windows[id] != nil {
            lastFocusedRank[id] = rank
            if rank > maxRank { maxRank = rank }
        }
        focusSequence = maxRank
    }

    public mutating func restoreFocus(window: WindowID?, display: DisplayID?) {
        if let display, self.display(display) != nil { focusedDisplay = display }
        if let window, let m = windows[window], isVisible(window), let d = workspace(m.workspace)?.display {
            focusedWindow = window; focusedDisplay = d
            if lastFocusedRank[window] != focusSequence || focusSequence == 0 { touchFocusRank(window) }
        } else { focusedWindow = nil }
    }

    @discardableResult
    public mutating func setMinimized(_ id: WindowID, _ minimized: Bool, now: Date = .distantPast) -> Transition {
        guard let win = windows[id], win.isMinimized != minimized else { return .none }
        let wasSusp = win.isSuspended, wasFocused = focusedWindow == id, wasZoomed = isZoomed(win.workspace); setSuspension(id, \.isMinimized, to: minimized)
        let changed = wasSusp != (windows[id]?.isSuspended == true) || wasZoomed != isZoomed(win.workspace); guard minimized, !wasSusp, wasFocused else { return Transition(layoutChanged: changed) }
        focusedWindow = nil; guard isActive(win.workspace), let sole = soleRemainingAppFocus(in: win.workspace) else { return Transition(layoutChanged: changed) }
        if now != .distantPast { programmaticUntil = now.addingTimeInterval(Self.echoWindow) }
        var t = focusWindow(sole); t.layoutChanged = t.layoutChanged || changed; return t
    }

    public mutating func setAppHidden(pid: Int32, _ hidden: Bool) {
        for ws in workspaces {
            let members = ws.windowOrder.filter { windows[$0]?.pid == pid }; guard !members.isEmpty else { continue }
            let prev = representative(for: pid, in: ws); for id in members { windows[id]?.isAppHidden = hidden }
            if hidden { for id in members { _ = removeFromTree(id, in: ws.id) }; _ = sanitizeZoom(in: ws.id) }
            else if ws.layout == .bsp {
                var target = bspSplitTarget(in: ws.id, excluding: nil), insertedAny = false
                for id in members where windows[id]?.isFloating == false && windows[id]?.isSuspended == false {
                    if workspace(ws.id)?.tree.contains(id) == false { insertedAny = true }
                    insertTiled(id, in: ws.id, nextTo: target); target = id
                }
                if insertedAny { _ = clearZoom(in: ws.id) }
            }
            updateAppPane(for: pid, in: ws.id, replacing: prev)
        }
    }

    public mutating func setFullscreen(_ id: WindowID, _ fullscreen: Bool) { setSuspension(id, \.isFullscreen, to: fullscreen) }
    private mutating func setSuspension(_ id: WindowID, _ flag: WritableKeyPath<ManagedWindow, Bool>, to val: Bool) {
        guard let win = windows[id], win[keyPath: flag] != val, let ws = workspace(win.workspace) else { return }
        let prev = representative(for: win.pid, in: ws); windows[id]?[keyPath: flag] = val
        if windows[id]?.isSuspended == true { _ = removeFromTree(id, in: ws.id); _ = sanitizeZoom(in: ws.id) }
        else if ws.layout == .bsp, windows[id]?.isFloating == false { insertTiled(id, in: ws.id, nextTo: bspSplitTarget(in: ws.id, excluding: id)); _ = clearZoom(in: ws.id) }
        updateAppPane(for: win.pid, in: ws.id, replacing: prev)
    }

    @discardableResult
    public mutating func updateFrame(_ id: WindowID, to frame: CGRect, constrain: Bool = true) -> CGRect? {
        guard let w = windows[id], let ws = workspace(w.workspace), let d = ws.display, let info = display(d), let avail = availableFrame(for: d) else { return nil }
        let acc = constrain ? FrameMath.fit(frame, visible: info.visibleFrame, available: avail, previous: w.frame) : frame
        if w.isFloating || ws.layout == .bsp { windows[id]?.frame = acc; windows[id]?.hasFloatFrame = true } else { setFreeFrame(acc, for: w.pid, in: ws) }
        return acc == frame ? nil : acc
    }

    public mutating func toggleLayout() -> Transition {
        guard let ws = operationWorkspace.flatMap(workspace) else { return .none }
        let all = LayoutMode.allCases; return setLayout(all[(all.firstIndex(of: ws.layout)! + 1) % all.count])
    }

    public mutating func setLayout(_ mode: LayoutMode) -> Transition {
        guard let id = operationWorkspace, let ws = workspace(id), ws.layout != mode else { return .none }
        let placed = placedFrames(in: id); if mode == .float { prepareFreeFrames(in: ws, using: tiledFrames(in: id)) }
        if let f = focusedWindow, let w = windows[f], w.workspace == id, !w.isSuspended, !w.isFloating {
            let prev = representative(for: w.pid, in: ws); insertInOrder(f, in: id, atFront: true); updateAppPane(for: w.pid, in: id, replacing: prev)
        }
        _ = clearZoom(in: id)
        modify(id) { $0.layout = mode }; rebuildTiling(of: id, order: placed)
        if let f = focusedWindow, windows[f]?.workspace == id { reveal(f) }; return Transition(layoutChanged: true)
    }

    public mutating func toggleFloat() -> Transition {
        guard let id = focusedWindow, let win = windows[id], !win.isSuspended, isActive(win.workspace), let ws = workspace(win.workspace), ws.layout.isTiling else { return .none }
        let prev = representative(for: win.pid, in: ws)
        if win.isFloating {
            if ws.layout != .bsp { inheritFreeFrame(of: win, in: ws) }
            windows[id]?.isFloating = false; insertInOrder(id, in: ws.id, atFront: true)
            if ws.layout == .bsp { insertTiled(id, in: ws.id, nextTo: bspSplitTarget(in: ws.id, excluding: id)); _ = clearZoom(in: ws.id) }
            updateAppPane(for: win.pid, in: ws.id, replacing: prev); reveal(id)
        } else {
            guard let cell = tiledFrames(in: ws.id)[id], let area = area(of: ws.id) else { return .none }
            let sz = CGSize(width: max(cell.width * 0.8, area.width * 0.4), height: max(cell.height * 0.8, area.height * 0.45))
            windows[id]?.isFloating = true; windows[id]?.hasFloatFrame = true
            windows[id]?.frame = FrameMath.clamp(CGRect(x: cell.midX - sz.width / 2, y: cell.midY - sz.height / 2, width: sz.width, height: sz.height), to: area)
            _ = removeFromTree(id, in: ws.id); _ = sanitizeZoom(in: ws.id); updateAppPane(for: win.pid, in: ws.id, replacing: prev)
        }
        return Transition(layoutChanged: true)
    }

    @discardableResult public mutating func windowRefusedCell(_ id: WindowID, actualSize: CGSize) -> Bool {
        guard let w = windows[id], workspace(w.workspace)?.zoomedWindow != id, let cell = tiledFrames(in: w.workspace)[id] else { return false }
        let tol = PlacementCheck.tolerance; var m = w.minimumSize
        if actualSize.width > cell.width + tol { m.width = max(m.width, actualSize.width) }
        if actualSize.height > cell.height + tol { m.height = max(m.height, actualSize.height) }
        setMinimumSize(id, to: m); return fitMinimums(in: w.workspace)
    }

    public mutating func focus(_ direction: Direction) -> Transition {
        guard let wsID = operationWorkspace, let ws = workspace(wsID) else { return .none }
        if ws.layout == .stack, let cur = focusedWindow, ws.stack.contains(cur) {
            return (direction == .up || direction == .down) ? flipDeck(by: direction == .up ? 1 : -1) : .none
        }
        let frames: [WindowID: CGRect]
        if ws.layout == .bsp && ws.zoomedWindow != nil {
            var combined = tiledFrames(in: wsID).filter { windows[$0.key]?.isSuspended == false }
            for id in ws.windowOrder where combined[id] == nil {
                if let w = windows[id], !w.isSuspended, isVisible(id) { combined[id] = w.frame }
            }
            frames = combined
        } else {
            frames = placedFrames(in: wsID).filter { windows[$0.key]?.isSuspended == false && isVisible($0.key) }
        }
        let target: WindowID? = if let cur = focusedWindow, frames[cur] != nil {
            FrameMath.neighbor(of: cur, in: frames, toward: direction, recentFirst: ws.windowOrder)
        } else { ws.windowOrder.first { frames[$0] != nil } }
        return target.map { focusWindow($0) } ?? .none
    }

    private mutating func flipDeck(by step: Int) -> Transition {
        guard let id = operationWorkspace, workspace(id)?.layout == .stack else { return .none }
        var target: WindowID?; modify(id) { target = $0.stack.flip(by: step) }; guard let target else { return .none }
        var t = focusWindow(target); t.layoutChanged = true; return t
    }

    public mutating func bringToFront(_ id: WindowID) -> Transition {
        guard let w = windows[id], let ws = workspace(w.workspace), ws.layout == .stack, ws.stack.contains(id), isActive(ws.id) else { return .none }
        var t = focusWindow(id); t.layoutChanged = true; return t
    }

    private mutating func swapFocused(_ direction: Direction) -> Transition {
        guard let (id, wsID) = focusedInTree, workspace(wsID)?.zoomedWindow == nil,
              let other = FrameMath.neighbor(of: id, in: tiledFrames(in: wsID), toward: direction, recentFirst: workspace(wsID)?.windowOrder ?? []) else { return .none }
        modify(wsID) { $0.tree.swap(id, other) }; return Transition(layoutChanged: true)
    }
    private mutating func adjustFocusedSplit(by delta: Double) -> Transition {
        guard let (id, wsID) = focusedInTree, workspace(wsID)?.zoomedWindow == nil else { return .none }
        var c = false; modify(wsID) { c = $0.tree.adjustRatio(of: id, by: delta) }; return c ? Transition(layoutChanged: true) : .none
    }
    private mutating func rotateFocused() -> Transition {
        guard let (id, wsID) = focusedInTree, workspace(wsID)?.zoomedWindow == nil else { return .none }
        var c = false; modify(wsID) { c = $0.tree.rotate(around: id) }; return c ? Transition(layoutChanged: true) : .none
    }
    private mutating func balance() -> Transition {
        guard let id = operationWorkspace, let ws = workspace(id), ws.layout == .bsp, ws.zoomedWindow == nil, !ws.tree.isEmpty else { return .none }
        modify(id) { $0.tree.balance() }; return Transition(layoutChanged: true)
    }

    public enum TiledDrop: Equatable, Sendable { case swapped(with: WindowID), inserted(beside: WindowID, side: Direction), docked(Direction), snappedBack }

    public func dropTarget(for id: WindowID, at point: CGPoint) -> (window: WindowID?, frame: CGRect, zone: DropZone)? {
        guard let w = windows[id], isTiled(id), let ws = workspace(w.workspace), ws.zoomedWindow == nil else { return nil }
        if ws.layout == .bsp, ws.tree.windows.count > 1, let a = area(of: ws.id), let side = DropZone.dock(at: point, in: a) {
            var tree = ws.tree; tree.remove(id); tree.insert(id, along: side)
            if let landing = tree.frame(of: id, in: a, gap: CGFloat(layout.innerGap)) { return (nil, landing, .dock(side)) }
        }
        var best: (id: WindowID, frame: CGRect)?
        for (other, frame) in tiledFrames(in: w.workspace) where other != id && isVisible(other) && frame.contains(point) {
            if best == nil || other < best!.id { best = (other, frame) }
        }
        guard let best else { return nil }; return (best.id, best.frame, ws.layout == .bsp ? DropZone.at(point, in: best.frame) : .swap)
    }

    public mutating func dropTiledWindow(_ id: WindowID, at point: CGPoint) -> TiledDrop {
        guard let t = dropTarget(for: id, at: point), let w = windows[id] else { return .snappedBack }
        let drop: TiledDrop
        switch (t.zone, t.window) {
        case (.swap, let o?): modify(w.workspace) { $0.tree.swap(id, o); $0.stack.swap(id, o) }; drop = .swapped(with: o)
        case (.side(let s), let o?): modify(w.workspace) { $0.tree.remove(id); $0.tree.insert(id, beside: o, on: s) }; drop = .inserted(beside: o, side: s)
        case (.dock(let s), _): modify(w.workspace) { $0.tree.remove(id); $0.tree.insert(id, along: s) }; drop = .docked(s)
        default: return .snappedBack
        }
        fitMinimums(in: w.workspace); return drop
    }

    public func splits(in workspace: WorkspaceID) -> [BSPSplit] {
        guard let ws = self.workspace(workspace), ws.layout == .bsp, ws.zoomedWindow == nil, let a = area(of: workspace) else { return [] }; return ws.tree.splits(in: a, gap: CGFloat(layout.innerGap))
    }
    public func split(in workspace: WorkspaceID, at path: [Bool]) -> BSPSplit? {
        guard let ws = self.workspace(workspace), ws.layout == .bsp, ws.zoomedWindow == nil, let a = area(of: workspace) else { return nil }; return ws.tree.split(at: path, in: a, gap: CGFloat(layout.innerGap))
    }
    @discardableResult public mutating func setSplitRatio(in workspace: WorkspaceID, at path: [Bool], to ratio: Double, from baseline: BSPTree? = nil) -> Bool {
        guard let ws = self.workspace(workspace), ws.layout == .bsp, ws.zoomedWindow == nil, let a = area(of: workspace) else { return false }
        let g = CGFloat(layout.innerGap); return changingTree(of: workspace, from: baseline) { $0.setRatio(at: path, to: ratio, in: a, gap: g) }
    }
    public mutating func resizeTiledWindow(_ id: WindowID, to frame: CGRect) -> Bool {
        guard let w = windows[id], let c = tiledFrames(in: w.workspace)[id] else { return false }
        return resizeTiledWindow(id, to: frame, edges: FrameMath.movedEdges(from: c, to: frame, tolerance: 1))
    }
    public mutating func resizeTiledWindow(_ id: WindowID, to frame: CGRect, edges: Set<Direction>, from baseline: BSPTree? = nil) -> Bool {
        guard let w = windows[id], isTiled(id), let ws = workspace(w.workspace), ws.layout == .bsp, ws.zoomedWindow == nil, let a = area(of: w.workspace) else { return false }
        let m = w.minimumSize; setMinimumSize(id, to: CGSize(width: min(m.width, frame.width), height: min(m.height, frame.height)))
        let g = CGFloat(layout.innerGap); return changingTree(of: w.workspace, from: baseline) { $0.resize(id, edges: edges, to: frame, in: a, gap: g) }
    }
    private mutating func changingTree(of workspace: WorkspaceID, from baseline: BSPTree?, _ change: (inout BSPTree) -> Void) -> Bool {
        guard let i = workspaceIndex[workspace] else { return false }; let before = workspaces[i].tree
        if let baseline, baseline.hasSameShape(as: workspaces[i].tree) { workspaces[i].tree = baseline }
        change(&workspaces[i].tree); _ = fitMinimums(in: workspace, sharingShortfall: false); return workspaces[i].tree != before
    }

    public mutating func restoreLayout(of id: WorkspaceID, mode: LayoutMode, tree: BSPTree, stack: WindowStack = WindowStack(), zoomedWindow: WindowID? = nil) {
        guard let ws = workspace(id) else { return }
        let eligible = Set(eligibleTilingWindows(in: ws))
        var reps = Dictionary(uniqueKeysWithValues: paneWindows(in: ws).compactMap { w in windows[w].map { ($0.pid, w) } }), restored: Set<Int32> = []
        for sid in (mode == .stack ? stack.windows + tree.windows : tree.windows + stack.windows) {
            guard let w = windows[sid], w.workspace == id, !w.isFloating, !w.isSuspended, restored.insert(w.pid).inserted else { continue }; reps[w.pid] = sid
        }
        if !restored.isEmpty {
            let snap = windows
            modify(id) { workspace in
                for pid in restored {
                    guard let chosen = reps[pid], let ci = workspace.windowOrder.firstIndex(of: chosen),
                          let fi = workspace.windowOrder.firstIndex(where: { snap[$0].map { $0.pid == pid && !$0.isFloating && !$0.isSuspended } ?? false }),
                          ci != fi else { continue }
                    workspace.windowOrder.remove(at: ci); workspace.windowOrder.insert(chosen, at: fi)
                }
            }
        }
        var stackSlots = savedSlots(stack.windows, in: id, representatives: reps)
        let prevZoom = ws.zoomedWindow
        modify(id) { $0.layout = mode; $0.tree = tree; $0.tree.prune(keeping: eligible); $0.stack = stack; $0.stack.remapWindows { stackSlots.removeValue(forKey: $0) }; $0.zoomedWindow = zoomedWindow }
        if zoomedWindow == nil || zoomedWindow != prevZoom { clearZoomEcho(in: id) }
        if mode == .float, let updated = workspace(id) { prepareFreeFrames(in: updated) }
        rebuildTiling(of: id)
        _ = sanitizeZoom(in: id)
    }

    private func savedSlots(_ ids: [WindowID], in workspace: WorkspaceID, representatives: [Int32: WindowID]) -> [WindowID: WindowID] {
        let saved = Set(ids); var rem = representatives, slots: [WindowID: WindowID] = [:]
        for id in ids {
            guard let w = windows[id], w.workspace == workspace, !w.isFloating, let sel = rem[w.pid], id == sel || !saved.contains(sel) else { continue }
            slots[id] = rem.removeValue(forKey: w.pid)
        }
        return slots
    }

    public mutating func updateDisplays(_ newDisplays: [DisplayInfo]) {
        let oldAvail = availableFrames; displays = newDisplays
        availableFrames = Dictionary(uniqueKeysWithValues: newDisplays.map { ($0.id, StageGeometry.availableFrame(visibleFrame: $0.visibleFrame, settings: stage)) })
        let present = Set(newDisplays.map(\.id))
        guard let main = mainDisplay else { activeWorkspace = [:]; previousWorkspace = [:]; focusedDisplay = nil; focusedWindow = nil; return }
        for d in activeWorkspace.keys where !present.contains(d) { activeWorkspace[d] = nil; previousWorkspace[d] = nil }
        if let focusedDisplay, !present.contains(focusedDisplay) { self.focusedDisplay = nil }
        for ws in workspaces {
            let target = ws.display.flatMap { present.contains($0) ? $0 : nil } ?? main
            if ws.display != target { relocate(ws.id, to: target, previousArea: ws.display.flatMap { oldAvail[$0] }) }
        }
        for d in displays.sorted(by: { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }).map(\.id) where workspaces(on: d).isEmpty {
            if let donor = workspaces.reversed().first(where: { !isActive($0.id) && $0.display.map { workspaces(on: $0).count > 1 } == true }) {
                relocate(donor.id, to: d, previousArea: donor.display.flatMap { oldAvail[$0] ?? availableFrame(for: $0) })
            } else {
                var ws = Workspace(id: WorkspaceID((workspaces.map(\.id.rawValue).max() ?? 0) + 1), index: workspaces.count + 1, name: nil)
                ws.display = d; ws.layout = layout.defaultMode; workspaces.append(ws); workspaceIndex[ws.id] = workspaces.count - 1
            }
        }
        for d in present where activeWorkspace[d].flatMap({ workspace($0)?.display }) != d { activeWorkspace[d] = workspaces(on: d).first?.id }
        for (d, prev) in previousWorkspace where workspace(prev)?.display != d { previousWorkspace[d] = nil }
    }

    private mutating func relocate(_ id: WorkspaceID, to display: DisplayID, previousArea: CGRect? = nil) {
        guard let i = workspaceIndex[id] else { return }; let from = previousArea ?? workspaces[i].display.flatMap { availableFrame(for: $0) }
        workspaces[i].display = display; guard let to = availableFrame(for: display) else { return }
        for wid in workspaces[i].windowOrder { if let f = windows[wid]?.frame { windows[wid]?.frame = from.map { FrameMath.remap(f, from: $0, to: to) } ?? FrameMath.clamp(f, to: to) } }
    }

    private mutating func insert(_ d: WindowDescriptor, into target: WorkspaceID, atFront: Bool, floating: Bool, hasFloatFrame: Bool? = nil) {
        var frame = d.frame
        if let disp = workspace(target)?.display, let a = availableFrame(for: disp) {
            if let src = displayContaining(frame), let info = display(src), let sa = availableFrame(for: src) {
                frame = FrameMath.fit(frame, visible: info.visibleFrame, available: sa)
                frame = src == disp ? FrameMath.clamp(frame, to: a) : FrameMath.remap(frame, from: sa, to: a)
            } else { frame = FrameMath.clamp(frame, to: a) }
        }
        var m = ManagedWindow(id: d.id, pid: d.pid, bundleID: d.bundleID, workspace: target, frame: frame); m.isFloating = floating
        m.hasFloatFrame = hasFloatFrame ?? (floating || workspace(target)?.layout == .float); windows[d.id] = m
        joinPane(d.id, in: target, atFront: atFront, seedFreeFrame: hasFloatFrame != false)
    }

    private mutating func joinPane(_ id: WindowID, in wsID: WorkspaceID, atFront: Bool, seedFreeFrame: Bool = true) {
        guard let w = windows[id], let ws = workspace(wsID) else { return }; let prev = representative(for: w.pid, in: ws)
        if ws.layout == .bsp {
            let st = bspSplitTarget(in: wsID, excluding: id); insertInOrder(id, in: wsID, atFront: atFront)
            if !w.isFloating && !w.isSuspended { insertTiled(id, in: wsID, nextTo: st); _ = clearZoom(in: wsID) }
            updateAppPane(for: w.pid, in: wsID, replacing: prev, seedFreeFrame: false)
        } else {
            let joined = !w.isFloating && inheritFreeFrame(of: w, in: ws)
            insertInOrder(id, in: wsID, atFront: atFront && !joined); updateAppPane(for: w.pid, in: wsID, replacing: prev, seedFreeFrame: seedFreeFrame)
        }
    }

    @discardableResult private mutating func detach(_ w: ManagedWindow) -> Bool {
        guard let ws = workspace(w.workspace) else { return false }; let prev = representative(for: w.pid, in: ws)
        modify(ws.id) { $0.windowOrder.removeAll { $0 == w.id } }
        let treeChg = removeFromTree(w.id, in: ws.id), zoomChg = sanitizeZoom(in: ws.id), appChg = updateAppPane(for: w.pid, in: ws.id, replacing: prev)
        return ws.layout == .bsp ? (treeChg || zoomChg) : appChg
    }

    @discardableResult private mutating func inheritFreeFrame(of w: ManagedWindow, in ws: Workspace) -> Bool {
        guard let sib = ws.windowOrder.first(where: { $0 != w.id && windows[$0]?.pid == w.pid && windows[$0]?.isFloating == false }).flatMap({ windows[$0] }) else { return false }
        windows[w.id]?.hasFloatFrame = sib.hasFloatFrame; if sib.hasFloatFrame { windows[w.id]?.frame = sib.frame }; return true
    }

    private mutating func setFreeFrame(_ frame: CGRect, for pid: Int32, in ws: Workspace) {
        for id in ws.windowOrder where windows[id]?.pid == pid && windows[id]?.isFloating == false { windows[id]?.frame = frame; windows[id]?.hasFloatFrame = true }
    }
    private mutating func prepareFreeFrames(in ws: Workspace, using tiled: [WindowID: CGRect] = [:]) {
        for id in paneWindows(in: ws) { if let w = windows[id], !w.hasFloatFrame { setFreeFrame(tiled[id] ?? w.frame, for: w.pid, in: ws) } }
    }
    private mutating func modify(_ id: WorkspaceID, _ body: (inout Workspace) -> Void) { if let i = workspaceIndex[id] { body(&workspaces[i]) } }
    private mutating func setMinimumSize(_ id: WindowID, to size: CGSize) {
        let had = windows[id]?.minimumSize != .zero, has = size != .zero; if had != has { minimumCount += has ? 1 : -1 }; windows[id]?.minimumSize = size
    }
    private func paneRepresentatives(in ws: Workspace) -> [Int32: WindowID] {
        var reps: [Int32: WindowID] = [:]
        for id in ws.windowOrder { if let w = windows[id], !w.isFloating, !w.isSuspended, reps[w.pid] == nil { reps[w.pid] = id } }; return reps
    }
    private func representative(for pid: Int32, in ws: Workspace) -> WindowID? {
        ws.windowOrder.first { windows[$0].map { $0.pid == pid && !$0.isFloating && !$0.isSuspended } ?? false }
    }
    private func eligibleTilingWindows(in ws: Workspace) -> [WindowID] { ws.windowOrder.filter { windows[$0].map { !$0.isFloating && !$0.isSuspended } ?? false } }
    private func paneWindows(in ws: Workspace) -> [WindowID] {
        var seen: Set<Int32> = []
        return ws.windowOrder.filter { windows[$0].map { !$0.isFloating && !$0.isSuspended && seen.insert($0.pid).inserted } ?? false }
    }
    private func bspSplitTarget(in wsID: WorkspaceID, excluding id: WindowID?) -> WindowID? {
        if let f = focusedInTree, f.workspace == wsID { return f.window }
        return workspace(wsID)?.windowOrder.first { $0 != id && workspace(wsID)?.tree.contains($0) == true }
    }
    @discardableResult private mutating func removeFromTree(_ id: WindowID, in wsID: WorkspaceID) -> Bool {
        guard workspace(wsID)?.tree.contains(id) == true else { return false }; modify(wsID) { $0.tree.remove(id) }; return true
    }
    @discardableResult private mutating func updateAppPane(for pid: Int32, in wsID: WorkspaceID, replacing prev: WindowID?, seedFreeFrame: Bool = true) -> Bool {
        guard let ws = workspace(wsID) else { return false }; let next = representative(for: pid, in: ws); guard next != prev else { return false }
        if let prev { modify(wsID) { if let next { $0.stack.replace(prev, with: next) } else { $0.stack.remove(prev) } } }
        else if let next, ws.layout == .stack { modify(wsID) { $0.stack.insert(next) } }
        if seedFreeFrame, ws.layout == .float, let next, let w = windows[next], !w.hasFloatFrame { setFreeFrame(w.frame, for: pid, in: ws) }
        return true
    }
    private mutating func insertTiled(_ id: WindowID, in wsID: WorkspaceID, nextTo target: WindowID?) {
        let a = area(of: wsID) ?? Self.fallbackArea, g = CGFloat(layout.innerGap)
        modify(wsID) { if $0.layout == .bsp { $0.tree.insert(id, splitting: target, in: a, gap: g) } else if $0.layout == .stack { $0.stack.insert(id) } }
    }
    @discardableResult private mutating func fitMinimums(in wsID: WorkspaceID, sharingShortfall: Bool = true) -> Bool {
        guard minimumCount > 0, let i = workspaceIndex[wsID], workspaces[i].layout == .bsp, let d = workspaces[i].display, let a = availableFrames[d] else { return false }
        var mins: [WindowID: CGSize] = [:]
        for id in workspaces[i].windowOrder { if let s = windows[id]?.minimumSize, s != .zero, workspaces[i].tree.contains(id) { mins[id] = s } }
        return mins.isEmpty ? false : workspaces[i].tree.fit(minimums: mins, in: a, gap: CGFloat(layout.innerGap), sharingShortfall: sharingShortfall)
    }
    private mutating func rebuildTiling(of id: WorkspaceID, order: [WindowID: CGRect] = [:]) {
        guard let ws = workspace(id), ws.layout.isTiling else { return }
        var missing = (ws.layout == .bsp ? eligibleTilingWindows(in: ws) : paneWindows(in: ws)).filter { !ws.tiles($0) }.sorted { a, b in
            let fa = order[a] ?? windows[a]?.frame ?? .zero, fb = order[b] ?? windows[b]?.frame ?? .zero
            return (fa.minX, fa.minY, a.rawValue) < (fb.minX, fb.minY, b.rawValue)
        }
        if ws.layout == .stack { missing.reverse() }; var prev: WindowID?
        for w in missing { insertTiled(w, in: id, nextTo: prev); prev = w }
    }
    private mutating func touchFocusRank(_ id: WindowID) {
        focusSequence &+= 1
        lastFocusedRank[id] = focusSequence
    }
    private mutating func clearZoomEcho(in wsID: WorkspaceID) {
        guard !zoomEchoUntil.isEmpty, let i = workspaceIndex[wsID] else { return }
        for id in workspaces[i].windowOrder { zoomEchoUntil[id] = nil }
    }
    @discardableResult private mutating func sanitizeZoom(in wsID: WorkspaceID) -> Bool {
        guard let i = workspaceIndex[wsID], let z = workspaces[i].zoomedWindow else { return false }
        let ws = workspaces[i]
        let valid = ws.layout == .bsp && ws.tree.windows.count >= 2 && ws.tree.contains(z)
            && windows[z].map { $0.workspace == wsID && !$0.isSuspended && !$0.isFloating } == true
        return valid ? false : clearZoom(in: wsID)
    }
    @discardableResult private mutating func clearZoom(in wsID: WorkspaceID) -> Bool {
        guard let i = workspaceIndex[wsID], workspaces[i].zoomedWindow != nil else { return false }
        workspaces[i].zoomedWindow = nil; clearZoomEcho(in: wsID); return true
    }
    private mutating func selectWindow(_ win: ManagedWindow, in ws: Workspace, on display: DisplayID) -> Bool {
        let prev = representative(for: win.pid, in: ws); focusedWindow = win.id; focusedDisplay = display; touchFocusRank(win.id); insertInOrder(win.id, in: ws.id, atFront: true)
        let unzoomed = (ws.layout == .bsp && ws.zoomedWindow != nil && ws.tree.contains(win.id) && ws.zoomedWindow != win.id) ? clearZoom(in: ws.id) : false
        let replaced = updateAppPane(for: win.pid, in: ws.id, replacing: prev), revealed = reveal(win.id)
        return (ws.layout != .bsp && replaced) || revealed || unzoomed
    }
    @discardableResult private mutating func reveal(_ id: WindowID) -> Bool {
        guard let w = windows[id], workspace(w.workspace)?.layout == .stack else { return false }
        var m = false; modify(w.workspace) { m = $0.stack.bringToFront(id) }; return m
    }
    private func isTuckedByZoom(_ id: WindowID, in ws: Workspace) -> Bool {
        ws.layout == .bsp && ws.zoomedWindow != nil && ws.tree.contains(id) && ws.zoomedWindow != id
    }
    private func nextFocus(in id: WorkspaceID) -> WindowID? {
        guard let ws = workspace(id) else { return nil }
        return (ws.layout == .stack ? ws.stack.front : nil) ?? ws.windowOrder.first { windows[$0]?.isSuspended == false && !isTuckedByZoom($0, in: ws) }
    }
    private func soleRemainingAppFocus(in id: WorkspaceID) -> WindowID? {
        guard let ws = workspace(id) else { return nil }; var solePID: Int32?
        for wid in ws.windowOrder { guard let w = windows[wid], !w.isSuspended, !isTuckedByZoom(wid, in: ws) else { continue }; if let e = solePID { if e != w.pid { return nil } } else { solePID = w.pid } }
        return solePID != nil ? nextFocus(in: id) : nil
    }
    private mutating func insertInOrder(_ w: WindowID, in id: WorkspaceID, atFront: Bool) {
        modify(id) { $0.windowOrder.removeAll { $0 == w }; if atFront { $0.windowOrder.insert(w, at: 0) } else { $0.windowOrder.append(w) } }
    }
}
