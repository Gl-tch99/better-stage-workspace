/// Which windows are captured right now.
///
/// Previews are on screen only while the shelf, the overview or the menu bar panel shows them.
/// Then the workspaces they show stream live (or, with `livePreview` off, get a still whenever
/// their preview is out of date), the one on screen included, so its card matches the screen.
/// The rest of the time nothing streams: windows off screen only get a still once their preview is
/// out of date, so the next switch and the next overview start from a recent frame, and windows on
/// screen are not captured at all.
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
    public static func make(for state: WorkspaceState, showing: Set<WorkspaceID>, current: Set<WindowID>) -> PreviewPlan {
        var plan = PreviewPlan()
        for ws in state.workspaces {
            let shown = showing.contains(ws.id)
            for id in ws.windowOrder where state.windows[id]?.isSuspended == false {
                if shown, state.stage.livePreview {
                    plan.live.insert(id)
                } else if !current.contains(id), shown || !state.isVisible(id) {
                    plan.still.insert(id)
                }
            }
        }
        return plan
    }
}
