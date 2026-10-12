/// Which windows the sidebar captures right now.
///
/// The active workspace is on screen, so its previews are not captured: they keep the frame
/// they had when the user switched in, and capture resumes once the user switches away. Other
/// workspaces stream live, or with `livePreview` off get a single still whenever their preview
/// is out of date. A window that has never been captured always gets one still.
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
    ///   - visibleCards: workspaces whose cards are scrolled into view.
    ///   - current: windows whose preview is up to date, i.e. captured since they were last on screen.
    public static func make(for state: WorkspaceState, visibleCards: Set<WorkspaceID>, current: Set<WindowID>) -> PreviewPlan {
        var plan = PreviewPlan()
        for ws in state.workspaces where visibleCards.contains(ws.id) {
            let onScreen = state.isActive(ws.id)
            for id in ws.windowOrder where state.windows[id]?.isSuspended == false {
                if state.strip.livePreview, !onScreen {
                    plan.live.insert(id)
                } else if !current.contains(id) {
                    plan.still.insert(id)
                }
            }
        }
        return plan
    }
}
