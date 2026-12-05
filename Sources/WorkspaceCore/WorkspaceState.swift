import CoreGraphics
import Foundation

/// The complete workspace model: a global set of workspaces assigned to displays, an
/// independent active workspace per display, per-window membership and each workspace's layout.
/// The app hands it only the main display; windows elsewhere are never managed.
///
/// All methods are pure state transitions. The platform layer reads `isVisible(_:)` and
/// `placedFrame(of:)` to show or park windows and acts on the returned `Transition` for focus changes.
/// In BSP (`tiles`) layout every eligible window gets its own tiled cell, including multiple
/// windows of the same process. In deck (`stack`) and free (`float`) layouts each workspace gives
/// an ordinary app one pane per running process; explicit floating windows always stay independent.
public struct WorkspaceState: Sendable {
    /// How long focus notifications that contradict our own action are treated as echoes.
    public static let echoWindow: TimeInterval = 0.6
    /// Share of a split moved by one `resize` command.
    public static let resizeStep = 0.05
    /// Used for tree decisions of a workspace that has no display yet.
    static let fallbackArea = CGRect(x: 0, y: 0, width: 1600, height: 1000)

    public private(set) var workspaces: [Workspace]
    private var workspaceIndex: [WorkspaceID: Int] = [:]
    public private(set) var displays: [DisplayInfo]
    public private(set) var activeWorkspace: [DisplayID: WorkspaceID] = [:]
    public private(set) var previousWorkspace: [DisplayID: WorkspaceID] = [:]
    public private(set) var windows: [WindowID: ManagedWindow] = [:]
    public private(set) var focusedWindow: WindowID?
    public private(set) var focusedDisplay: DisplayID?
    public let appRules: [String: AppRoute]
    public let floatRules: [FloatRule]
    public let stage: StageSettings
    public let layout: LayoutSettings
    public let dim: DimSettings

    /// Until this moment, focus on windows outside the active workspaces is ignored.
    private var programmaticUntil: Date = .distantPast
    /// Windows we just moved away whose own focus echo must not pull the user along.
    private var echoUntil: [WindowID: Date] = [:]

    public init(config: ResolvedConfig, displays: [DisplayInfo]) {
        workspaces = config.workspaces.map {
            var ws = Workspace(id: $0.id, index: $0.index, name: $0.name, color: $0.color)
            ws.layout = $0.layout ?? config.layout.defaultMode
            return ws
        }
        appRules = config.appRules
        floatRules = config.floatRules
        stage = config.stage
        layout = config.layout
        dim = config.dim
        self.displays = []
        rebuildWorkspaceIndex()
        updateDisplays(displays)
    }

    private mutating func rebuildWorkspaceIndex() {
        workspaceIndex = Dictionary(uniqueKeysWithValues: workspaces.enumerated().map { ($1.id, $0) })
    }

    // MARK: Queries

    public func workspace(_ id: WorkspaceID) -> Workspace? {
        workspaceIndex[id].map { workspaces[$0] }
    }

    public func workspaces(on display: DisplayID) -> [Workspace] {
        workspaces.filter { $0.display == display }
    }

    public func display(_ id: DisplayID) -> DisplayInfo? {
        displays.first { $0.id == id }
    }

    public var mainDisplay: DisplayID? {
        (displays.first(where: \.isMain) ?? displays.first)?.id
    }

    /// The display that commands without an explicit workspace act on.
    public var operationDisplay: DisplayID? {
        if let focusedDisplay, display(focusedDisplay) != nil { return focusedDisplay }
        return mainDisplay
    }

    public func isActive(_ workspace: WorkspaceID) -> Bool {
        activeWorkspace.values.contains(workspace)
    }

    /// On screen in an active workspace: a floating window, or an ordinary pane shown by its layout.
    public func isVisible(_ window: WindowID) -> Bool {
        guard let managed = windows[window], !managed.isSuspended, isActive(managed.workspace),
              let ws = workspace(managed.workspace) else { return false }
        return isPaneWindow(managed, in: ws) && !isBehindFront(window)
    }

    private func isPaneWindow(_ window: ManagedWindow, in ws: Workspace) -> Bool {
        if window.isFloating { return true }
        if ws.layout.isTiling { return ws.tiles(window.id) }
        return representative(for: window.pid, in: ws) == window.id
    }

    /// A card of a deck-layout workspace other than its front one. It is parked like the windows
    /// of inactive workspaces.
    public func isBehindFront(_ id: WindowID) -> Bool {
        guard let window = windows[id], let ws = workspace(window.workspace), ws.layout == .stack else { return false }
        return ws.stack.contains(id) && ws.stack.front != id
    }

    /// The cards of a deck-layout workspace, front first; empty in other layouts.
    public func deck(of workspace: WorkspaceID) -> [WindowID] {
        guard let ws = self.workspace(workspace), ws.layout == .stack else { return [] }
        return ws.stack.windows
    }

    /// The band above the front card of a deck where the cards behind it peek out; nil in other
    /// layouts and with a single card.
    public func deckBand(of workspace: WorkspaceID) -> CGRect? {
        guard let ws = self.workspace(workspace), ws.layout == .stack, let area = area(of: workspace) else { return nil }
        return ws.stack.band(in: area)
    }

    public func displayOf(workspace id: WorkspaceID) -> DisplayInfo? {
        workspace(id)?.display.flatMap(display)
    }

    public func availableFrame(for display: DisplayID) -> CGRect? {
        self.display(display).map { StageGeometry.availableFrame(visibleFrame: $0.visibleFrame, settings: stage) }
    }

    public func shelfFrame(for display: DisplayID) -> CGRect? {
        self.display(display).map { StageGeometry.shelfFrame(visibleFrame: $0.visibleFrame, settings: stage) }
    }

    /// Window area of the display the workspace is assigned to.
    public func area(of workspace: WorkspaceID) -> CGRect? {
        self.workspace(workspace)?.display.flatMap(availableFrame)
    }

    /// Where the window appears while its workspace is active: its tree cell, or its free frame.
    public func placedFrame(of id: WindowID) -> CGRect? {
        guard let window = windows[id] else { return nil }
        return tiledFrames(in: window.workspace)[id] ?? window.frame
    }

    public func placedFrames(in workspace: WorkspaceID) -> [WindowID: CGRect] {
        guard let ws = self.workspace(workspace) else { return [:] }
        var frames = tiledFrames(in: workspace)
        for id in ws.windowOrder where frames[id] == nil { frames[id] = windows[id]?.frame }
        return frames
    }

    /// Back-to-front stacking for previews. Suspended (minimized, hidden or full-screen) windows go
    /// behind everything: they have no cell and show only a last frame or icon, which must not cover
    /// Shown windows and deck cards come next, each group oldest focus first and floating windows last.
    public func previewOrder(of workspace: WorkspaceID) -> [WindowID] {
        guard let ws = self.workspace(workspace) else { return [] }
        let reps = ws.layout == .float ? paneRepresentatives(in: ws) : [:]
        let tiledIDs: Set<WindowID> = switch ws.layout {
        case .bsp: Set(ws.tree.windows)
        case .stack: Set(ws.stack.windows)
        case .float: []
        }
        var suspended: [WindowID] = []
        var tiled: [WindowID] = []
        var floating: [WindowID] = []
        for id in ws.windowOrder.reversed() {
            guard let window = windows[id] else { continue }
            if window.isSuspended {
                suspended.append(id)
            } else if window.isFloating {
                floating.append(id)
            } else if ws.layout.isTiling {
                if tiledIDs.contains(id) { tiled.append(id) }
            } else if reps[window.pid] == id {
                floating.append(id)
            }
        }
        return suspended + tiled + floating
    }

    /// Windows to dim: on each display, those of apps other than the one in front there — the
    /// focused window's app on the display with keyboard focus, the most recently focused window's
    /// app elsewhere. Nothing is dimmed while no visible managed window has focus.
    public func windowsToDim() -> Set<WindowID> {
        windowsToDim(focusedWindow: focusedWindow)
    }

    public func windowsToDim(focusedWindow activeFocus: WindowID?) -> Set<WindowID> {
        guard dim.enabled, let focused = activeFocus, let focusedWin = windows[focused],
              isVisible(focused), let activeFocusedDisplay = workspace(focusedWin.workspace)?.display else { return [] }
        var result: Set<WindowID> = []
        for (display, active) in activeWorkspace {
            guard let ws = workspace(active) else { continue }
            let reps = ws.layout == .float ? paneRepresentatives(in: ws) : [:]
            let bspSet = ws.layout == .bsp ? Set(ws.tree.windows) : []
            var shown: [(id: WindowID, pid: Int32)] = []
            for id in ws.windowOrder {
                guard let window = windows[id], !window.isSuspended else { continue }
                let visible: Bool
                if window.isFloating {
                    visible = true
                } else {
                    switch ws.layout {
                    case .bsp: visible = bspSet.contains(id)
                    case .stack: visible = ws.stack.front == id
                    case .float: visible = reps[window.pid] == id
                    }
                }
                if visible { shown.append((id, window.pid)) }
            }
            guard shown.count > 1 else { continue }
            let keep = display == activeFocusedDisplay ? focusedWin.pid : shown.first?.pid
            // Never dim every visible window on a display if the keep target is absent.
            guard let keep, shown.contains(where: { $0.pid == keep }) else { continue }
            for entry in shown where entry.pid != keep { result.insert(entry.id) }
        }
        return result
    }

    public struct PlacementEntry: Equatable, Sendable {
        public let id: WindowID
        public let pid: Int32
        public let workspace: WorkspaceID
        public let display: DisplayID?
        public let frame: CGRect
        public let isVisible: Bool
        public let isTiled: Bool
    }

    /// Single-pass placement plan for every non-suspended window (optionally excluding a dragged window).
    public func placementPlan(excluding excluded: WindowID? = nil) -> [PlacementEntry] {
        var areaByDisplay: [DisplayID: CGRect] = [:]
        for d in displays {
            areaByDisplay[d.id] = StageGeometry.availableFrame(visibleFrame: d.visibleFrame, settings: stage)
        }
        let activeSet = Set(activeWorkspace.values)
        let gap = CGFloat(layout.innerGap)

        struct WSContext {
            let ws: Workspace
            let active: Bool
            let frames: [WindowID: CGRect]
            let tiledSet: Set<WindowID>
            let reps: [Int32: WindowID]
        }

        var contexts: [WorkspaceID: WSContext] = [:]
        contexts.reserveCapacity(workspaces.count)
        for ws in workspaces {
            let active = activeSet.contains(ws.id)
            let frames: [WindowID: CGRect]
            let tiledSet: Set<WindowID>
            if let d = ws.display, let area = areaByDisplay[d] {
                switch ws.layout {
                case .bsp:
                    frames = ws.tree.frames(in: area, gap: gap)
                    tiledSet = Set(ws.tree.windows)
                case .stack:
                    frames = ws.stack.frames(in: area, gap: gap)
                    tiledSet = Set(ws.stack.windows)
                case .float:
                    frames = [:]
                    tiledSet = []
                }
            } else {
                frames = [:]
                switch ws.layout {
                case .bsp: tiledSet = Set(ws.tree.windows)
                case .stack: tiledSet = Set(ws.stack.windows)
                case .float: tiledSet = []
                }
            }
            let reps = active && ws.layout == .float ? paneRepresentatives(in: ws) : [:]
            contexts[ws.id] = WSContext(ws: ws, active: active, frames: frames, tiledSet: tiledSet, reps: reps)
        }

        var plan: [PlacementEntry] = []
        plan.reserveCapacity(windows.count)
        for (id, window) in windows where !window.isSuspended && id != excluded {
            guard let ctx = contexts[window.workspace] else { continue }
            let tiled = ctx.ws.layout.isTiling && ctx.tiledSet.contains(id)
            let pane = window.isFloating || (ctx.ws.layout.isTiling ? tiled : ctx.reps[window.pid] == id)
            let behind = ctx.ws.layout == .stack && tiled && ctx.ws.stack.front != id
            let visible = ctx.active && pane && !behind
            let frame = ctx.frames[id] ?? window.frame
            plan.append(PlacementEntry(id: id, pid: window.pid, workspace: ctx.ws.id, display: ctx.ws.display,
                                       frame: frame, isVisible: visible, isTiled: tiled))
        }
        return plan
    }

    /// True for windows placed by their workspace's BSP tree or stack.
    public func isTiled(_ id: WindowID) -> Bool {
        guard let window = windows[id], let ws = workspace(window.workspace) else { return false }
        return ws.tiles(id)
    }

    /// Windows floating above a tiling layout, most recently focused first: they take no cell, so
    /// new windows do not split them. Empty in free layout, where no window tiles.
    public func floatingWindows(in id: WorkspaceID) -> [WindowID] {
        guard let ws = workspace(id), ws.layout.isTiling else { return [] }
        return ws.windowOrder.filter { windows[$0]?.isFloating == true && windows[$0]?.isSuspended == false }
    }

    private func tiledFrames(in id: WorkspaceID) -> [WindowID: CGRect] {
        guard let ws = workspace(id), let area = area(of: id) else { return [:] }
        let gap = CGFloat(layout.innerGap)
        switch ws.layout {
        case .bsp: return ws.tree.frames(in: area, gap: gap)
        case .stack: return ws.stack.frames(in: area, gap: gap)
        case .float: return [:]
        }
    }

    private var operationWorkspace: WorkspaceID? {
        operationDisplay.flatMap { activeWorkspace[$0] }
    }

    /// The focused window, when it is tiled in an active workspace.
    private var focusedTiled: (window: WindowID, workspace: WorkspaceID)? {
        guard let id = focusedWindow, let window = windows[id], isActive(window.workspace), isTiled(id) else { return nil }
        return (id, window.workspace)
    }

    private func shouldFloat(_ descriptor: WindowDescriptor) -> Bool {
        !descriptor.isResizable || floatRules.contains { $0.matches(bundleID: descriptor.bundleID, title: descriptor.title) }
    }

    /// Display whose area contains most of the rectangle.
    public func displayContaining(_ rect: CGRect) -> DisplayID? {
        DisplayInfo.display(containing: rect, in: displays)
    }

    // MARK: Commands

    public mutating func perform(_ command: Command, now: Date) -> Transition {
        switch command {
        case .switchTo(let id): return switchTo(id, now: now)
        case .switchNext: return switchRelative(by: 1, now: now)
        case .switchPrevious: return switchRelative(by: -1, now: now)
        case .backAndForth:
            guard let d = operationDisplay, let previous = previousWorkspace[d],
                  workspace(previous)?.display == d else { return .none }
            return switchTo(previous, now: now)
        case .moveWindow(let id): return moveFocusedWindow(to: id, now: now)
        case .moveWindowAndFollow(let id): return moveFocusedWindowAndFollow(to: id, now: now)
        case .nextDeckApp: return flipDeck(by: 1)
        case .previousDeckApp: return flipDeck(by: -1)
        case .focus(let direction): return focus(direction)
        case .swap(let direction): return swapFocused(direction)
        case .resize(let step): return adjustFocusedSplit(by: step == .grow ? Self.resizeStep : -Self.resizeStep)
        case .balance: return balance()
        case .rotate: return rotateFocused()
        case .toggleLayout: return toggleLayout()
        case .setLayout(let mode): return setLayout(mode)
        case .toggleFloat: return toggleFloat()
        }
    }

    /// Activates the workspace on the display it belongs to and moves keyboard focus there.
    /// Never moves the workspace to another display.
    public mutating func switchTo(_ id: WorkspaceID, now: Date) -> Transition {
        switchTo(id, focusing: nil, now: now)
    }

    private mutating func switchTo(_ id: WorkspaceID, focusing preferred: WindowID?, now: Date) -> Transition {
        guard let ws = workspace(id), let d = ws.display else { return .none }
        let changed = activeWorkspace[d] != id
        if changed {
            previousWorkspace[d] = activeWorkspace[d]
            activeWorkspace[d] = id
            programmaticUntil = now.addingTimeInterval(Self.echoWindow)
        }
        focusedDisplay = d
        let target = preferred.flatMap { windows[$0]?.isSuspended == false ? $0 : nil }
            ?? ws.windowOrder.first { windows[$0]?.isSuspended == false }
        guard let target else {
            focusedWindow = nil
            return Transition(layoutChanged: changed, focusDisplay: d)
        }
        var transition = focusWindow(target)
        transition.layoutChanged = transition.layoutChanged || changed
        return transition
    }

    private mutating func switchRelative(by offset: Int, now: Date) -> Transition {
        guard let d = operationDisplay, let current = activeWorkspace[d] else { return .none }
        let list = workspaces(on: d)
        guard list.count > 1, let i = list.firstIndex(where: { $0.id == current }) else { return .none }
        let next = list[(i + offset + list.count) % list.count]
        return switchTo(next.id, now: now)
    }

    /// Sends the focused window to another workspace. The user stays where they are and no
    /// display changes its active workspace.
    public mutating func moveFocusedWindow(to target: WorkspaceID, now: Date) -> Transition {
        guard let id = focusedWindow else { return .none }
        return moveWindow(id, to: target, now: now)
    }

    /// Sends a window to another workspace, as when it is dropped on that workspace's preview.
    /// The user stays where they are; focus passes on only if the window had it.
    public mutating func moveWindow(_ id: WindowID, to target: WorkspaceID, now: Date) -> Transition {
        guard let window = windows[id], window.workspace != target,
              let targetWorkspace = workspace(target), let targetDisplay = targetWorkspace.display else { return .none }
        let source = window.workspace
        let sourceDisplay = workspace(source)?.display

        detach(window)
        windows[id]?.workspace = target
        if let sourceDisplay, sourceDisplay != targetDisplay,
           let from = availableFrame(for: sourceDisplay), let to = availableFrame(for: targetDisplay) {
            windows[id]?.frame = FrameMath.remap(window.frame, from: from, to: to)
        }
        joinPane(id, in: target, atFront: true)
        echoUntil[id] = now.addingTimeInterval(Self.echoWindow)

        guard focusedWindow == id else { return Transition(layoutChanged: true) }
        focusedWindow = nil
        let next = isActive(source) ? nextFocus(in: source) : nil
        if let next { _ = focusWindow(next) }
        return Transition(layoutChanged: true, focusWindow: next, focusDisplay: sourceDisplay)
    }

    /// Sends the focused window to another workspace, then switches there and focuses it.
    public mutating func moveFocusedWindowAndFollow(to target: WorkspaceID, now: Date) -> Transition {
        guard let id = focusedWindow, moveFocusedWindow(to: target, now: now) != .none else { return .none }
        var transition = switchTo(target, focusing: id, now: now)
        transition.layoutChanged = true
        return transition
    }

    // MARK: Window lifecycle

    /// Initial membership of a newly created window: app rule first, otherwise the active
    /// workspace of the display with keyboard focus. Known windows keep their membership.
    public mutating func assignNewWindow(_ descriptor: WindowDescriptor, now: Date) -> Transition {
        guard windows[descriptor.id] == nil else { return .none }
        let route = descriptor.bundleID.flatMap { appRules[$0] }.flatMap { workspace($0.workspace) != nil ? $0 : nil }
        guard let target = route?.workspace ?? operationWorkspace else { return .none }
        insert(descriptor, into: target, atFront: true, floating: shouldFloat(descriptor))

        guard !isActive(target) else { return Transition(layoutChanged: isTiled(descriptor.id)) }
        if route?.follow == true {
            return switchTo(target, focusing: descriptor.id, now: now)
        }
        // Routed away: keep the user here and hand focus back to the current workspace.
        echoUntil[descriptor.id] = now.addingTimeInterval(Self.echoWindow)
        let back = operationDisplay.flatMap { activeWorkspace[$0] }.flatMap { workspace($0) }?
            .windowOrder.first { windows[$0]?.isSuspended == false }
        return Transition(layoutChanged: true, focusWindow: back)
    }

    /// Windows discovered at startup are not "new": no app rule is applied. Their frame is only a
    /// free-layout position when they float or their workspace uses free layout; a tiled window's
    /// frame is a leftover of some earlier layout, so leaving BSP keeps it in its cell.
    public mutating func adoptExistingWindow(_ descriptor: WindowDescriptor, workspaceHint: WorkspaceID?,
                                             floating: Bool? = nil, hasFloatFrame: Bool? = nil) {
        guard windows[descriptor.id] == nil else { return }
        let fromHint = workspaceHint.flatMap { workspace($0) }?.id
        let d = displayContaining(descriptor.frame) ?? mainDisplay
        guard let target = fromHint ?? d.flatMap({ activeWorkspace[$0] }) else { return }
        insert(descriptor, into: target, atFront: false, floating: floating ?? shouldFloat(descriptor),
               hasFloatFrame: hasFloatFrame)
    }

    public mutating func removeWindow(_ id: WindowID, now: Date) -> Transition {
        guard let window = windows[id] else { return .none }
        let changed = detach(window)
        windows[id] = nil
        echoUntil[id] = nil
        // The app usually focuses one of its remaining windows, possibly a parked one.
        programmaticUntil = now.addingTimeInterval(Self.echoWindow)
        guard focusedWindow == id else { return Transition(layoutChanged: changed) }
        focusedWindow = nil
        guard let next = isActive(window.workspace) ? nextFocus(in: window.workspace) : nil else {
            return Transition(layoutChanged: changed)
        }
        var transition = focusWindow(next)
        transition.layoutChanged = transition.layoutChanged || changed
        return transition
    }

    /// The window left the managed display. It is forgotten without moving focus: the user is
    /// still working with it over there.
    public mutating func releaseWindow(_ id: WindowID) {
        guard let window = windows[id] else { return }
        detach(window)
        windows[id] = nil
        echoUntil[id] = nil
        if focusedWindow == id { focusedWindow = nil }
    }

    /// Selects a window of an active workspace and brings its pane into view. A parked ordinary
    /// sibling takes over its app's pane, and a selected deck card comes to the front.
    public mutating func focusWindow(_ id: WindowID) -> Transition {
        guard let window = windows[id], !window.isSuspended, let ws = workspace(window.workspace),
              let d = ws.display, activeWorkspace[d] == ws.id else { return .none }
        echoUntil[id] = nil
        let changed = selectWindow(window, in: ws, on: d)
        return Transition(layoutChanged: changed, focusWindow: id, focusDisplay: d)
    }

    /// Focus notification from the system (click, Dock, ⌘Tab, app-internal changes).
    /// Activating a window in an inactive workspace switches to that workspace on its display.
    public mutating func noteFocus(_ id: WindowID, now: Date) -> Transition {
        guard let window = windows[id], let ws = workspace(window.workspace), let d = ws.display else { return .none }
        if let until = echoUntil[id] {
            if now < until { return .none }
            echoUntil[id] = nil
        }
        let active = activeWorkspace[d] == ws.id
        if !active, now < programmaticUntil { return .none }

        let revealed = selectWindow(window, in: ws, on: d)
        guard !active else { return Transition(layoutChanged: revealed, focusDisplay: d) }
        previousWorkspace[d] = activeWorkspace[d]
        activeWorkspace[d] = ws.id
        return Transition(layoutChanged: true, focusWindow: id, focusDisplay: d)
    }

    /// Focus moved to something without a managed window (desktop, menu, our strip).
    public mutating func noteFocusedDisplay(_ display: DisplayID) -> Transition {
        guard self.display(display) != nil else { return .none }
        focusedDisplay = display
        return .none
    }

    /// Restores `focusedDisplay` and `focusedWindow` after rebuilding state (e.g. when settings change).
    /// Only restores `focusedWindow` when the window still exists and is visible in an active workspace.
    public mutating func restoreFocus(window: WindowID?, display: DisplayID?) {
        if let display, self.display(display) != nil {
            focusedDisplay = display
        }
        if let window, let managed = windows[window], isVisible(window),
           let wsDisplay = workspace(managed.workspace)?.display {
            focusedWindow = window
            focusedDisplay = wsDisplay
        } else {
            focusedWindow = nil
        }
    }

    /// Minimized windows give up their pane while they are suspended. When the focused window is
    /// minimized in an active workspace and only one non-suspended app remains there, focus moves
    /// to that app.
    @discardableResult
    public mutating func setMinimized(_ id: WindowID, _ minimized: Bool, now: Date = .distantPast) -> Transition {
        guard let window = windows[id], window.isMinimized != minimized else { return .none }
        let wasSuspended = window.isSuspended
        let wasFocused = focusedWindow == id
        setSuspension(id, \.isMinimized, to: minimized)
        let nowSuspended = windows[id]?.isSuspended == true
        let changed = wasSuspended != nowSuspended
        guard minimized, !wasSuspended, wasFocused else {
            return Transition(layoutChanged: changed)
        }
        focusedWindow = nil
        guard isActive(window.workspace), let soleTarget = soleRemainingAppFocus(in: window.workspace) else {
            return Transition(layoutChanged: changed)
        }
        if now != .distantPast {
            programmaticUntil = now.addingTimeInterval(Self.echoWindow)
        }
        var transition = focusWindow(soleTarget)
        transition.layoutChanged = transition.layoutChanged || changed
        return transition
    }

    /// Updates the whole app before resolving its panes, so hiding and showing use focus order.
    public mutating func setAppHidden(pid: Int32, _ hidden: Bool) {
        for ws in workspaces {
            let members = ws.windowOrder.filter { windows[$0]?.pid == pid }
            guard !members.isEmpty else { continue }
            let previous = representative(for: pid, in: ws)
            for id in members { windows[id]?.isAppHidden = hidden }
            if hidden {
                for id in members { _ = removeFromTree(id, in: ws.id) }
            } else if ws.layout == .bsp {
                var splitTarget = focusedInTree?.workspace == ws.id
                    ? focusedInTree?.window
                    : self.workspace(ws.id)?.windowOrder.first { self.workspace(ws.id)?.tree.contains($0) == true }
                for id in members {
                    guard let win = windows[id], !win.isFloating, !win.isSuspended else { continue }
                    insertIntoTree(id, in: ws.id, nextTo: splitTarget)
                    splitTarget = id
                }
            }
            updateAppPane(for: pid, in: ws.id, replacing: previous)
        }
    }

    /// Native full screen takes a window to a Space of its own; it gives up its pane meanwhile.
    public mutating func setFullscreen(_ id: WindowID, _ fullscreen: Bool) {
        setSuspension(id, \.isFullscreen, to: fullscreen)
    }

    private mutating func setSuspension(_ id: WindowID, _ flag: WritableKeyPath<ManagedWindow, Bool>, to value: Bool) {
        guard let window = windows[id], window[keyPath: flag] != value, let ws = workspace(window.workspace) else { return }
        let previous = representative(for: window.pid, in: ws)
        windows[id]?[keyPath: flag] = value
        if windows[id]?.isSuspended == true {
            _ = removeFromTree(id, in: ws.id)
        } else if ws.layout == .bsp, windows[id]?.isFloating == false {
            let splitTarget = focusedInTree?.workspace == ws.id
                ? focusedInTree?.window
                : ws.windowOrder.first(where: { $0 != id && ws.tree.contains($0) })
            insertIntoTree(id, in: ws.id, nextTo: splitTarget)
        }
        updateAppPane(for: window.pid, in: ws.id, replacing: previous)
    }

    /// Records a user move/resize of a visible window. Returns the corrected frame when the window
    /// reached into the strip or was zoomed/tiled against the whole screen (see `FrameMath.fit`).
    /// `constrain: false` stores the frame as is, for apps that refuse the corrected size.
    @discardableResult
    public mutating func updateFrame(_ id: WindowID, to frame: CGRect, constrain: Bool = true) -> CGRect? {
        guard let window = windows[id], let ws = workspace(window.workspace), let d = ws.display,
              let info = display(d), let available = availableFrame(for: d) else { return nil }
        let accepted = constrain
            ? FrameMath.fit(frame, visible: info.visibleFrame, available: available, previous: window.frame)
            : frame
        if window.isFloating || ws.layout == .bsp {
            windows[id]?.frame = accepted
            windows[id]?.hasFloatFrame = true
        } else {
            setFreeFrame(accepted, for: window.pid, in: ws)
        }
        return accepted == frame ? nil : accepted
    }

    // MARK: Layout

    /// Moves the operation display's active workspace on to the next layout: BSP, stack, free
    /// layout, then BSP again.
    public mutating func toggleLayout() -> Transition {
        guard let ws = operationWorkspace.flatMap(workspace) else { return .none }
        let all = LayoutMode.allCases
        let next = all[(all.firstIndex(of: ws.layout)! + 1) % all.count]
        return setLayout(next)
    }

    /// Switches the operation display's active workspace to a layout. Windows that never had a
    /// free position keep their tiled one in free layout; a tiling layout reuses its tree or stack
    /// and adds the other windows in on-screen order, left to right.
    public mutating func setLayout(_ mode: LayoutMode) -> Transition {
        guard let id = operationWorkspace, let ws = workspace(id), ws.layout != mode else { return .none }
        let placed = placedFrames(in: id)
        if mode == .float { prepareFreeFrames(in: ws, using: tiledFrames(in: id)) }
        modify(id) { $0.layout = mode }
        rebuildTiling(of: id, order: placed)
        if let focused = focusedWindow, windows[focused]?.workspace == id { reveal(focused) }
        return Transition(layoutChanged: true)
    }

    /// Floats the focused window above the tiled ones, centred on its cell, or tiles it again.
    public mutating func toggleFloat() -> Transition {
        guard let id = focusedWindow, let window = windows[id], !window.isSuspended, isActive(window.workspace),
              let ws = workspace(window.workspace), ws.layout.isTiling else { return .none }
        if window.isFloating {
            let previous = representative(for: window.pid, in: ws)
            if ws.layout != .bsp { inheritFreeFrame(of: window, in: ws) }
            windows[id]?.isFloating = false
            insertInOrder(id, in: ws.id, atFront: true)
            if ws.layout == .bsp {
                let splitTarget = focusedInTree?.workspace == ws.id
                    ? focusedInTree?.window
                    : ws.windowOrder.first(where: { $0 != id && ws.tree.contains($0) })
                insertIntoTree(id, in: ws.id, nextTo: splitTarget)
            }
            updateAppPane(for: window.pid, in: ws.id, replacing: previous)
            reveal(id)
        } else {
            guard let cell = tiledFrames(in: ws.id)[id], let area = area(of: ws.id) else { return .none }
            let size = CGSize(width: max(cell.width * 0.8, area.width * 0.4), height: max(cell.height * 0.8, area.height * 0.45))
            float(id, centeredOn: cell, size: size, in: area)
        }
        return Transition(layoutChanged: true)
    }

    /// The app keeps the window larger than its cell (minimum size). The window stays in the
    /// layout: what did not fit becomes its minimum size and in BSP layout its cell grows toward
    /// it. Returns whether any cell changed; where none could, the window overlaps its neighbours.
    @discardableResult
    public mutating func windowRefusedCell(_ id: WindowID, actualSize: CGSize) -> Bool {
        guard let window = windows[id], let cell = tiledFrames(in: window.workspace)[id] else { return false }
        let tolerance = PlacementCheck.tolerance
        var minimum = window.minimumSize
        if actualSize.width > cell.width + tolerance { minimum.width = max(minimum.width, actualSize.width) }
        if actualSize.height > cell.height + tolerance { minimum.height = max(minimum.height, actualSize.height) }
        windows[id]?.minimumSize = minimum
        return fitMinimums(in: window.workspace)
    }

    private mutating func float(_ id: WindowID, centeredOn cell: CGRect, size: CGSize, in area: CGRect) {
        guard let window = windows[id] else { return }
        let ws = workspace(window.workspace)
        let previous = ws.flatMap { representative(for: window.pid, in: $0) }
        windows[id]?.isFloating = true
        windows[id]?.hasFloatFrame = true
        windows[id]?.frame = FrameMath.clamp(CGRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2,
                                                    width: size.width, height: size.height), to: area)
        _ = removeFromTree(id, in: window.workspace)
        updateAppPane(for: window.pid, in: window.workspace, replacing: previous)
    }

    /// Moves keyboard focus to the nearest window in a direction, in any layout. In stack layout
    /// up and down flip the deck instead: up brings the nearest card behind to the front, down
    /// brings the last card back.
    public mutating func focus(_ direction: Direction) -> Transition {
        guard let wsID = operationWorkspace, let ws = workspace(wsID) else { return .none }
        if ws.layout == .stack, let current = focusedWindow, ws.stack.contains(current) {
            guard direction == .up || direction == .down else { return .none }
            return flipDeck(by: direction == .up ? 1 : -1)
        }
        let frames = placedFrames(in: wsID).filter { windows[$0.key]?.isSuspended == false && isVisible($0.key) }
        let target: WindowID?
        if let current = focusedWindow, frames[current] != nil {
            target = FrameMath.neighbor(of: current, in: frames, toward: direction, recentFirst: ws.windowOrder)
        } else {
            target = ws.windowOrder.first { frames[$0] != nil }
        }
        guard let target else { return .none }
        return focusWindow(target)
    }

    private mutating func flipDeck(by step: Int) -> Transition {
        guard let id = operationWorkspace, workspace(id)?.layout == .stack else { return .none }
        var target: WindowID?
        modify(id) { target = $0.stack.flip(by: step) }
        guard let target else { return .none }
        var transition = focusWindow(target)
        transition.layoutChanged = true
        return transition
    }

    /// Brings a card of a stack-layout workspace to the front and focuses it, as when its edge is
    /// clicked in the band above the front card.
    public mutating func bringToFront(_ id: WindowID) -> Transition {
        guard let window = windows[id], let ws = workspace(window.workspace), ws.layout == .stack,
              ws.stack.contains(id), isActive(ws.id) else { return .none }
        var transition = focusWindow(id)
        transition.layoutChanged = true
        return transition
    }

    /// The focused window, when it is tiled in an active BSP workspace.
    private var focusedInTree: (window: WindowID, workspace: WorkspaceID)? {
        guard let (id, wsID) = focusedTiled, workspace(wsID)?.layout == .bsp else { return nil }
        return (id, wsID)
    }

    private mutating func swapFocused(_ direction: Direction) -> Transition {
        guard let (id, wsID) = focusedInTree,
              let other = FrameMath.neighbor(of: id, in: tiledFrames(in: wsID), toward: direction,
                                             recentFirst: workspace(wsID)?.windowOrder ?? []) else { return .none }
        modify(wsID) { $0.tree.swap(id, other) }
        return Transition(layoutChanged: true)
    }

    private mutating func adjustFocusedSplit(by delta: Double) -> Transition {
        guard let (id, wsID) = focusedInTree else { return .none }
        var changed = false
        modify(wsID) { changed = $0.tree.adjustRatio(of: id, by: delta) }
        return changed ? Transition(layoutChanged: true) : .none
    }

    private mutating func rotateFocused() -> Transition {
        guard let (id, wsID) = focusedInTree else { return .none }
        var changed = false
        modify(wsID) { changed = $0.tree.rotate(around: id) }
        return changed ? Transition(layoutChanged: true) : .none
    }

    private mutating func balance() -> Transition {
        guard let id = operationWorkspace, let ws = workspace(id), ws.layout == .bsp, !ws.tree.isEmpty else { return .none }
        modify(id) { $0.tree.balance() }
        return Transition(layoutChanged: true)
    }

    public enum TiledDrop: Equatable, Sendable {
        case swapped(with: WindowID)
        /// Took the given side of the other window's cell, which was split for it.
        case inserted(beside: WindowID, side: Direction)
        /// Took the given side of the whole window area.
        case docked(Direction)
        case snappedBack
    }

    /// What a drop of the dragged tiled window at the point would do. Along an edge of the window
    /// area it takes that whole side, and `frame` is where it would land; over another tiled
    /// window it swaps with it or splits its cell, and `frame` is that window's cell. Only tiles
    /// layout splits cells and docks; a deck only swaps.
    public func dropTarget(for id: WindowID, at point: CGPoint) -> (window: WindowID?, frame: CGRect, zone: DropZone)? {
        guard let window = windows[id], isTiled(id), let ws = workspace(window.workspace) else { return nil }
        if ws.layout == .bsp, ws.tree.windows.count > 1, let area = area(of: ws.id),
           let side = DropZone.dock(at: point, in: area) {
            var tree = ws.tree
            tree.remove(id)
            tree.insert(id, along: side)
            if let landing = tree.frames(in: area, gap: CGFloat(layout.innerGap))[id] { return (nil, landing, .dock(side)) }
        }
        let frames = tiledFrames(in: window.workspace)
        // Cards behind the front one are parked, whatever their frame.
        guard let other = frames.keys.sorted().first(where: { $0 != id && isVisible($0) && frames[$0]!.contains(point) }),
              let frame = frames[other] else { return nil }
        let zone = ws.layout == .bsp ? DropZone.at(point, in: frame) : .swap
        return (other, frame, zone)
    }

    /// The user released a dragged tiled window with the pointer at `point`. The cells it leaves
    /// make room for the minimum sizes known.
    public mutating func dropTiledWindow(_ id: WindowID, at point: CGPoint) -> TiledDrop {
        guard let target = dropTarget(for: id, at: point), let window = windows[id] else { return .snappedBack }
        let drop: TiledDrop
        switch (target.zone, target.window) {
        case (.swap, let other?):
            modify(window.workspace) {
                $0.tree.swap(id, other)
                $0.stack.swap(id, other)
            }
            drop = .swapped(with: other)
        case (.side(let side), let other?):
            modify(window.workspace) {
                $0.tree.remove(id)
                $0.tree.insert(id, beside: other, on: side)
            }
            drop = .inserted(beside: other, side: side)
        case (.dock(let side), _):
            modify(window.workspace) {
                $0.tree.remove(id)
                $0.tree.insert(id, along: side)
            }
            drop = .docked(side)
        default:
            return .snappedBack
        }
        fitMinimums(in: window.workspace)
        return drop
    }

    /// The split lines between tiled windows of a workspace in tiles layout.
    public func splits(in workspace: WorkspaceID) -> [BSPSplit] {
        guard let ws = self.workspace(workspace), ws.layout == .bsp, let area = area(of: workspace) else { return [] }
        return ws.tree.splits(in: area, gap: CGFloat(layout.innerGap))
    }

    /// Moves a split line, as when its handle is dragged; `ratio` is the first side's share. During
    /// a drag `baseline` is the tree as it began, so a line pushed aside returns when the dragged
    /// one comes back. Lines stop where a window would get smaller than its known minimum.
    @discardableResult
    public mutating func setSplitRatio(in workspace: WorkspaceID, at path: [Bool], to ratio: Double,
                                       from baseline: BSPTree? = nil) -> Bool {
        guard self.workspace(workspace)?.layout == .bsp, let area = area(of: workspace) else { return false }
        let gap = CGFloat(layout.innerGap)
        return changingTree(of: workspace, from: baseline) { $0.setRatio(at: path, to: ratio, in: area, gap: gap) }
    }

    /// The user dragged an edge of a tiled window; the matching split lines follow it. The front
    /// card of a stack always fills the window area, so it snaps back.
    public mutating func resizeTiledWindow(_ id: WindowID, to frame: CGRect) -> Bool {
        guard let window = windows[id], let cell = tiledFrames(in: window.workspace)[id] else { return false }
        return resizeTiledWindow(id, to: frame, edges: FrameMath.movedEdges(from: cell, to: frame, tolerance: 1))
    }

    /// The user is dragging these edges of a tiled window; only their split lines follow, so an
    /// edge the window never quite filled (character grid) does not move its neighbours. As for
    /// `setSplitRatio`, `baseline` is the tree when the drag began. A window the user made smaller
    /// than its known minimum was not at its minimum: what it is now is the new one.
    public mutating func resizeTiledWindow(_ id: WindowID, to frame: CGRect, edges: Set<Direction>,
                                           from baseline: BSPTree? = nil) -> Bool {
        guard let window = windows[id], isTiled(id), workspace(window.workspace)?.layout == .bsp,
              let area = area(of: window.workspace) else { return false }
        let minimum = window.minimumSize
        windows[id]?.minimumSize = CGSize(width: min(minimum.width, frame.width), height: min(minimum.height, frame.height))
        let gap = CGFloat(layout.innerGap)
        return changingTree(of: window.workspace, from: baseline) { $0.resize(id, edges: edges, to: frame, in: area, gap: gap) }
    }

    /// Applies a drag to the workspace's tree, or to `baseline` while that has the same windows in
    /// the same places, then makes room for the minimums where they fit; where they cannot, the
    /// line stays where the user drags it. True when any cell changed.
    private mutating func changingTree(of workspace: WorkspaceID, from baseline: BSPTree?,
                                       _ change: (inout BSPTree) -> Void) -> Bool {
        guard let before = self.workspace(workspace)?.tree else { return false }
        modify(workspace) {
            if let baseline, baseline.hasSameShape(as: $0.tree) { $0.tree = baseline }
            change(&$0.tree)
        }
        fitMinimums(in: workspace, sharingShortfall: false)
        return self.workspace(workspace)?.tree != before
    }

    /// Applies a saved layout, keeping every eligible window in `tree` and one slot per ordinary app in `stack`.
    public mutating func restoreLayout(of id: WorkspaceID, mode: LayoutMode, tree: BSPTree,
                                       stack: WindowStack = WindowStack()) {
        guard let ws = workspace(id) else { return }
        let eligibleSet = Set(eligibleTilingWindows(in: ws))
        var representatives = Dictionary(uniqueKeysWithValues: paneWindows(in: ws).compactMap { winID in
            windows[winID].map { ($0.pid, winID) }
        })
        let preferredSaved = mode == .stack ? (stack.windows + tree.windows) : (tree.windows + stack.windows)
        var restoredPIDs: Set<Int32> = []
        for savedID in preferredSaved {
            guard let window = windows[savedID], window.workspace == id,
                  !window.isFloating, !window.isSuspended,
                  restoredPIDs.insert(window.pid).inserted else { continue }
            representatives[window.pid] = savedID
        }
        if !restoredPIDs.isEmpty {
            let snapshotWindows = windows
            modify(id) { workspace in
                for pid in restoredPIDs {
                    guard let chosen = representatives[pid],
                          let chosenIndex = workspace.windowOrder.firstIndex(of: chosen),
                          let firstIndex = workspace.windowOrder.firstIndex(where: { winID in
                              guard let window = snapshotWindows[winID] else { return false }
                              return window.pid == pid && !window.isFloating && !window.isSuspended
                          }),
                          chosenIndex != firstIndex else { continue }
                    workspace.windowOrder.remove(at: chosenIndex)
                    workspace.windowOrder.insert(chosen, at: firstIndex)
                }
            }
        }
        var stackSlots = savedSlots(stack.windows, in: id, representatives: representatives)
        modify(id) {
            $0.layout = mode
            $0.tree = tree
            $0.tree.prune(keeping: eligibleSet)
            $0.stack = stack
            $0.stack.remapWindows { stackSlots.removeValue(forKey: $0) }
        }
        if mode == .float, let updated = workspace(id) { prepareFreeFrames(in: updated) }
        rebuildTiling(of: id)
    }

    /// Keeps a saved slot for the selected window when possible, otherwise the first sibling slot.
    private func savedSlots(_ ids: [WindowID], in workspace: WorkspaceID,
                            representatives: [Int32: WindowID]) -> [WindowID: WindowID] {
        let saved = Set(ids)
        var remaining = representatives
        var slots: [WindowID: WindowID] = [:]
        for id in ids {
            guard let window = windows[id], window.workspace == workspace, !window.isFloating,
                  let selected = remaining[window.pid], id == selected || !saved.contains(selected) else { continue }
            slots[id] = remaining.removeValue(forKey: window.pid)
        }
        return slots
    }

    // MARK: Displays

    public mutating func updateDisplays(_ newDisplays: [DisplayInfo]) {
        let oldAvailable = Dictionary(uniqueKeysWithValues: displays.map {
            ($0.id, StageGeometry.availableFrame(visibleFrame: $0.visibleFrame, settings: stage))
        })
        displays = newDisplays
        let present = Set(newDisplays.map(\.id))
        guard let main = mainDisplay else {
            activeWorkspace = [:]
            return
        }

        for d in activeWorkspace.keys where !present.contains(d) {
            activeWorkspace[d] = nil
            previousWorkspace[d] = nil
        }
        if let focusedDisplay, !present.contains(focusedDisplay) { self.focusedDisplay = nil }

        // Workspaces of a display that went away move to the main display.
        for ws in workspaces {
            let target = ws.display.flatMap { present.contains($0) ? $0 : nil } ?? main
            if ws.display != target {
                let from = ws.display.flatMap { oldAvailable[$0] }
                relocate(ws.id, to: target, previousArea: from)
            }
        }

        // Every display needs a workspace: borrow an inactive one, or create one.
        for d in orderedDisplays where workspaces(on: d).isEmpty {
            let donor = workspaces.reversed().first { ws in
                !isActive(ws.id) && ws.display.map { workspaces(on: $0).count > 1 } == true
            }
            if let donor {
                relocate(donor.id, to: d, previousArea: donor.display.flatMap { oldAvailable[$0] ?? availableFrame(for: $0) })
            } else {
                let index = workspaces.count + 1
                var ws = Workspace(id: WorkspaceID((workspaces.map(\.id.rawValue).max() ?? 0) + 1),
                                   index: index, name: nil)
                ws.display = d
                ws.layout = layout.defaultMode
                workspaces.append(ws)
                workspaceIndex[ws.id] = workspaces.count - 1
            }
        }

        for d in present {
            if let active = activeWorkspace[d], workspace(active)?.display == d { continue }
            activeWorkspace[d] = workspaces(on: d).first?.id
        }
        for (d, previous) in previousWorkspace where workspace(previous)?.display != d {
            previousWorkspace[d] = nil
        }
    }

    private var orderedDisplays: [DisplayID] {
        displays.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map(\.id)
    }

    /// Assigns a workspace to a display and maps its windows into the new available area.
    private mutating func relocate(_ id: WorkspaceID, to display: DisplayID, previousArea: CGRect? = nil) {
        guard let i = workspaceIndex[id] else { return }
        let from = previousArea ?? workspaces[i].display.flatMap { availableFrame(for: $0) }
        workspaces[i].display = display
        guard let to = availableFrame(for: display) else { return }
        for windowID in workspaces[i].windowOrder {
            guard let frame = windows[windowID]?.frame else { continue }
            windows[windowID]?.frame = from.map { FrameMath.remap(frame, from: $0, to: to) } ?? FrameMath.clamp(frame, to: to)
        }
    }

    // MARK: Membership helpers

    private mutating func insert(_ descriptor: WindowDescriptor, into target: WorkspaceID, atFront: Bool,
                                 floating: Bool, hasFloatFrame: Bool? = nil) {
        var frame = descriptor.frame
        if let d = workspace(target)?.display, let area = availableFrame(for: d) {
            if let source = displayContaining(frame), let info = display(source), let sourceArea = availableFrame(for: source) {
                // Fit against the display the window opened on, then carry it over if it was routed elsewhere.
                frame = FrameMath.fit(frame, visible: info.visibleFrame, available: sourceArea)
                frame = source == d ? FrameMath.clamp(frame, to: area) : FrameMath.remap(frame, from: sourceArea, to: area)
            } else {
                frame = FrameMath.clamp(frame, to: area)
            }
        }
        var managed = ManagedWindow(id: descriptor.id, pid: descriptor.pid, bundleID: descriptor.bundleID,
                                    workspace: target, frame: frame)
        managed.isFloating = floating
        managed.hasFloatFrame = hasFloatFrame ?? (floating || workspace(target)?.layout == .float)
        windows[descriptor.id] = managed
        joinPane(descriptor.id, in: target, atFront: atFront, seedFreeFrame: hasFloatFrame != false)
    }

    private mutating func joinPane(_ id: WindowID, in workspace: WorkspaceID, atFront: Bool, seedFreeFrame: Bool = true) {
        guard let window = windows[id], let ws = self.workspace(workspace) else { return }
        let previous = representative(for: window.pid, in: ws)
        if ws.layout == .bsp {
            let splitTarget = focusedInTree?.workspace == workspace
                ? focusedInTree?.window
                : ws.windowOrder.first(where: { $0 != id && ws.tree.contains($0) })
            insertInOrder(id, in: workspace, atFront: atFront)
            if !window.isFloating && !window.isSuspended {
                insertIntoTree(id, in: workspace, nextTo: splitTarget)
            }
            updateAppPane(for: window.pid, in: workspace, replacing: previous, seedFreeFrame: false)
        } else {
            let joinedSibling = !window.isFloating && inheritFreeFrame(of: window, in: ws)
            // A new or moved ordinary sibling waits for selection when the process already has a pane.
            insertInOrder(id, in: workspace, atFront: atFront && !joinedSibling)
            updateAppPane(for: window.pid, in: workspace, replacing: previous, seedFreeFrame: seedFreeFrame)
        }
    }

    /// Removes membership before updating the BSP tree and reassigning any per-app pane.
    @discardableResult
    private mutating func detach(_ window: ManagedWindow) -> Bool {
        guard let ws = workspace(window.workspace) else { return false }
        let previous = representative(for: window.pid, in: ws)
        removeFromOrder(window.id, in: ws.id)
        let treeChanged = removeFromTree(window.id, in: ws.id)
        let appChanged = updateAppPane(for: window.pid, in: ws.id, replacing: previous)
        return ws.layout == .bsp ? treeChanged : appChanged
    }

    /// Keeps the ordinary pane's free frame when a sibling joins it. Floating exceptions have
    /// independent frames and can seed a pane when they return to tiling as its only member.
    @discardableResult
    private mutating func inheritFreeFrame(of window: ManagedWindow, in ws: Workspace) -> Bool {
        guard let siblingID = ws.windowOrder.first(where: { id in
            id != window.id && windows[id]?.pid == window.pid && windows[id]?.isFloating == false
        }), let sibling = windows[siblingID] else { return false }
        windows[window.id]?.hasFloatFrame = sibling.hasFloatFrame
        if sibling.hasFloatFrame { windows[window.id]?.frame = sibling.frame }
        return true
    }

    private mutating func setFreeFrame(_ frame: CGRect, for pid: Int32, in ws: Workspace) {
        for id in ws.windowOrder where windows[id]?.pid == pid && windows[id]?.isFloating == false {
            windows[id]?.frame = frame
            windows[id]?.hasFloatFrame = true
        }
    }

    private mutating func prepareFreeFrames(in ws: Workspace, using tiled: [WindowID: CGRect] = [:]) {
        for id in paneWindows(in: ws) {
            guard let window = windows[id], !window.hasFloatFrame else { continue }
            setFreeFrame(tiled[id] ?? window.frame, for: window.pid, in: ws)
        }
    }

    // MARK: Tiling helpers

    private mutating func modify(_ id: WorkspaceID, _ body: (inout Workspace) -> Void) {
        guard let i = workspaceIndex[id] else { return }
        body(&workspaces[i])
    }

    private func paneRepresentatives(in ws: Workspace) -> [Int32: WindowID] {
        var reps: [Int32: WindowID] = [:]
        for id in ws.windowOrder {
            guard let window = windows[id], !window.isFloating, !window.isSuspended, reps[window.pid] == nil else { continue }
            reps[window.pid] = id
        }
        return reps
    }

    private func representative(for pid: Int32, in ws: Workspace) -> WindowID? {
        ws.windowOrder.first { id in
            guard let window = windows[id], window.pid == pid else { return false }
            return !window.isFloating && !window.isSuspended
        }
    }

    private func eligibleTilingWindows(in ws: Workspace) -> [WindowID] {
        ws.windowOrder.filter { id in
            guard let window = windows[id] else { return false }
            return !window.isFloating && !window.isSuspended
        }
    }

    private func paneWindows(in ws: Workspace) -> [WindowID] {
        var seen: Set<Int32> = []
        return ws.windowOrder.filter { id in
            guard let window = windows[id], !window.isFloating, !window.isSuspended else { return false }
            return seen.insert(window.pid).inserted
        }
    }

    private mutating func insertIntoTree(_ id: WindowID, in workspace: WorkspaceID, nextTo target: WindowID?) {
        let area = self.area(of: workspace) ?? Self.fallbackArea
        let gap = CGFloat(layout.innerGap)
        modify(workspace) { $0.tree.insert(id, splitting: target, in: area, gap: gap) }
    }

    @discardableResult
    private mutating func removeFromTree(_ id: WindowID, in workspace: WorkspaceID) -> Bool {
        guard self.workspace(workspace)?.tree.contains(id) == true else { return false }
        modify(workspace) { $0.tree.remove(id) }
        return true
    }

    /// Updates per-PID stack/free panes without altering `tree` (where every window tiles independently).
    @discardableResult
    private mutating func updateAppPane(for pid: Int32, in workspace: WorkspaceID, replacing previous: WindowID?,
                                        seedFreeFrame: Bool = true) -> Bool {
        guard let ws = self.workspace(workspace) else { return false }
        let next = representative(for: pid, in: ws)
        guard next != previous else { return false }
        if let previous {
            modify(workspace) {
                if let next {
                    $0.stack.replace(previous, with: next)
                } else {
                    $0.stack.remove(previous)
                }
            }
        } else if let next, ws.layout == .stack {
            modify(workspace) { $0.stack.insert(next) }
        }
        if seedFreeFrame, ws.layout == .float, let next, let window = windows[next], !window.hasFloatFrame {
            setFreeFrame(window.frame, for: pid, in: ws)
        }
        return true
    }

    private mutating func insertTiled(_ id: WindowID, in workspace: WorkspaceID, nextTo target: WindowID?) {
        let area = self.area(of: workspace) ?? Self.fallbackArea
        let gap = CGFloat(layout.innerGap)
        modify(workspace) {
            switch $0.layout {
            case .bsp: $0.tree.insert(id, splitting: target, in: area, gap: gap)
            case .stack: $0.stack.insert(id)
            case .float: break
            }
        }
    }

    /// Grows BSP cells to the minimum sizes their windows are known to keep.
    @discardableResult
    private mutating func fitMinimums(in workspace: WorkspaceID, sharingShortfall: Bool = true) -> Bool {
        guard let ws = self.workspace(workspace), ws.layout == .bsp, let area = area(of: workspace) else { return false }
        var minimums: [WindowID: CGSize] = [:]
        for id in ws.tree.windows {
            if let size = windows[id]?.minimumSize, size != .zero { minimums[id] = size }
        }
        let gap = CGFloat(layout.innerGap)
        var changed = false
        modify(workspace) { changed = $0.tree.fit(minimums: minimums, in: area, gap: gap, sharingShortfall: sharingShortfall) }
        return changed
    }

    /// Keeps the tree or stack of the current layout for windows that still tile, then adds the
    /// others left to right, top to bottom by `order` (their free frames by default). In a stack
    /// they go on top in that order, the first one in front.
    private mutating func rebuildTiling(of id: WorkspaceID, order: [WindowID: CGRect] = [:]) {
        guard let ws = workspace(id), ws.layout.isTiling else { return }
        let candidates = ws.layout == .bsp ? eligibleTilingWindows(in: ws) : paneWindows(in: ws)
        var missing = candidates.filter { !ws.tiles($0) }.sorted { a, b in
            let fa = order[a] ?? windows[a]?.frame ?? .zero, fb = order[b] ?? windows[b]?.frame ?? .zero
            return (fa.minX, fa.minY, a.rawValue) < (fb.minX, fb.minY, b.rawValue)
        }
        // Each new card goes on top, so the last one has to go first.
        if ws.layout == .stack { missing.reverse() }
        var previous: WindowID?
        for window in missing {
            insertTiled(window, in: id, nextTo: previous)
            previous = window
        }
    }

    /// Records selection, changes the app's representative, and shows its deck card if needed.
    private mutating func selectWindow(_ window: ManagedWindow, in ws: Workspace, on display: DisplayID) -> Bool {
        let previous = representative(for: window.pid, in: ws)
        focusedWindow = window.id
        focusedDisplay = display
        insertInOrder(window.id, in: ws.id, atFront: true)
        let replaced = updateAppPane(for: window.pid, in: ws.id, replacing: previous)
        let revealed = reveal(window.id)
        return (ws.layout != .bsp && replaced) || revealed
    }

    /// Brings the representative's card to the front of a deck.
    @discardableResult
    private mutating func reveal(_ id: WindowID) -> Bool {
        guard let window = windows[id], workspace(window.workspace)?.layout == .stack else { return false }
        var moved = false
        modify(window.workspace) { moved = $0.stack.bringToFront(id) }
        return moved
    }

    /// Who gets focus when the focused window leaves a workspace: the new front card of a stack,
    /// else the most recently focused window still shown.
    private func nextFocus(in id: WorkspaceID) -> WindowID? {
        guard let ws = workspace(id) else { return nil }
        if ws.layout == .stack, let front = ws.stack.front { return front }
        return ws.windowOrder.first { windows[$0]?.isSuspended == false }
    }

    /// When a workspace has non-suspended windows belonging to exactly one app, returns the window
    /// of that app that should receive focus; nil when zero or multiple apps remain.
    private func soleRemainingAppFocus(in id: WorkspaceID) -> WindowID? {
        guard let ws = workspace(id) else { return nil }
        var solePID: Int32?
        for winID in ws.windowOrder {
            guard let window = windows[winID], !window.isSuspended else { continue }
            if let existing = solePID {
                if existing != window.pid { return nil }
            } else {
                solePID = window.pid
            }
        }
        guard solePID != nil else { return nil }
        return nextFocus(in: id)
    }

    private mutating func insertInOrder(_ window: WindowID, in id: WorkspaceID, atFront: Bool) {
        guard let i = workspaceIndex[id] else { return }
        workspaces[i].windowOrder.removeAll { $0 == window }
        if atFront { workspaces[i].windowOrder.insert(window, at: 0) } else { workspaces[i].windowOrder.append(window) }
    }

    private mutating func removeFromOrder(_ window: WindowID, in id: WorkspaceID) {
        guard let i = workspaceIndex[id] else { return }
        workspaces[i].windowOrder.removeAll { $0 == window }
    }
}
