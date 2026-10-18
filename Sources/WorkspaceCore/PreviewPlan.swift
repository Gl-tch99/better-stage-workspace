/// Which windows are captured right now.
///
/// Windows of a workspace on screen are not captured: their preview keeps the frame from before
/// the switch to it, and only a window that was never captured gets one still while previews are
/// shown, so its card is not empty. Once a workspace leaves the screen its windows are captured
/// again. Previews are on screen only while the shelf, the overview or the menu bar panel shows
/// them; then the workspaces off screen stream live (or, with `livePreview` off, get a still
/// whenever their preview is out of date). The rest of the time nothing streams: windows off
/// screen only get a still once their preview is out of date, so the next switch and the next
/// overview start from a recent frame.
public struct PreviewPlan: Equatable, Sendable {
    /// Windows captured continuously.
    public var live: Set<WindowID> = []
    /// Windows that need one still frame.
    public var still: Set<WindowID> = []

    public init(live: Set<WindowID> = [], still: Set<WindowID> = []) {
        self.live = live
        self.still = still
    }

    /// - Parameters:
    ///   - showing: workspaces whose previews are on screen.
    ///   - current: windows whose preview is up to date, i.e. captured since they were last on screen.
    ///   - captured: windows that have a preview frame at all, however old.
    public static func make(for state: WorkspaceState, showing: Set<WorkspaceID>, current: Set<WindowID>,
                            captured: Set<WindowID>) -> PreviewPlan {
        var plan = PreviewPlan()
        for ws in state.workspaces {
            let shown = showing.contains(ws.id)
            let onScreen = state.isActive(ws.id)
            for id in ws.windowOrder where state.windows[id]?.isSuspended == false {
                if onScreen {
                    if shown, !captured.contains(id) { plan.still.insert(id) }
                } else if shown, state.stage.livePreview {
                    plan.live.insert(id)
                } else if !current.contains(id) {
                    plan.still.insert(id)
                }
            }
        }
        return plan
    }
}
