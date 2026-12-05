import AppKit
import ApplicationServices
import WorkspaceCore

/// Keeps windows where the layout puts them.
///
/// AeroSpace treats its tree as the truth and applies its layout again after every event. Here
/// each placement of a tiled or parked window is read back once it ran and applied again until the
/// window is in place (`PlacementCheck`); windows that move on their own later are put back within
/// a budget; and an app that keeps a window larger than its cell is left at that size and reported,
/// so the layout can make room for it.
@MainActor
final class PlacementSupervisor {
    enum Target: Equatable {
        case shown(CGRect)
        case parked(CGPoint)
    }

    /// What happens once a placement ran.
    enum Followup {
        /// Read back and placed again until in place: tiled and parked windows.
        case check
        /// Reported through `onPlaced`, so the caller can look at what the app made of it: free windows.
        case report
        /// Nothing: live reflow while the pointer drags a neighbour; the release places them again.
        case none
    }

    struct Request {
        let id: WindowID
        let pid: pid_t
        let element: AXUIElement
        let target: Target
        let followup: Followup

        var operation: WindowPlacer.Operation {
            switch target {
            case .shown(let frame): .init(id: id, pid: pid, element: element, action: .show(frame))
            case .parked(let origin): .init(id: id, pid: pid, element: element, action: .park(origin))
            }
        }
    }

    /// The app keeps the window larger than its cell; the window is left as the app keeps it.
    var onRefusal: ((WindowID, CGSize) -> Void)?
    /// Placements with `.report` ran.
    var onPlaced: (([WindowID]) -> Void)?
    /// A check came to an end; overlays may want the frames again.
    var onSettled: (() -> Void)?
    /// Display frames, which parked windows have to stay off.
    var displays: () -> [CGRect] = { [] }

    private struct Episode {
        let request: Request
        var check: PlacementCheck
        let token: Int
        /// Whether the app answered the latest placement in time.
        var answered = false
    }

    private let placer: WindowPlacer
    /// The target last applied per window.
    private var targets: [WindowID: Target] = [:]
    /// Where a window was left instead of its target: kept there by its app, or given up on.
    private var leftAt: [WindowID: CGRect] = [:]
    /// Applied again by the next `apply` although their target did not change.
    private var stale: Set<WindowID> = []
    /// Placements submitted and not finished, per window; frame notifications meanwhile are echoes.
    private var running: [WindowID: Int] = [:]
    private var episodes: [WindowID: Episode] = [:]
    private var pendingChecks: [WindowID: (token: Int, fireAt: ContinuousClock.Instant)] = [:]
    private var checkWork: DispatchWorkItem?
    private var budgets: [WindowID: CorrectionBudget] = [:]
    private var lastToken = 0

    init(placer: WindowPlacer) {
        self.placer = placer
    }

    func target(of id: WindowID) -> Target? { targets[id] }

    /// Where the window is as far as we know: where it was left, else its shown target.
    func frame(of id: WindowID) -> CGRect? {
        if let frame = leftAt[id] { return frame }
        if case .shown(let frame) = targets[id] { return frame }
        return nil
    }

    func isPlacing(_ id: WindowID) -> Bool { running[id] != nil }

    /// No placement is running or being checked for the window: it is where it will stay.
    func isSettled(_ id: WindowID) -> Bool { running[id] == nil && episodes[id] == nil }

    /// Places windows whose target changed or went stale, then focuses. Unchanged ones are left
    /// alone: a check is already following them, or they are in place.
    func apply(_ requests: [Request], focus: WindowPlacer.Focus?, completion: (() -> Void)? = nil) {
        let changed = requests.filter { targets[$0.id] != $0.target || stale.contains($0.id) }
        for request in changed {
            targets[request.id] = request.target
            leftAt[request.id] = nil
            stale.remove(request.id)
            budgets[request.id] = nil
            episodes[request.id] = request.followup == .check ? makeEpisode(request) : nil
        }
        submit(changed, focus: focus, completion: completion)
    }

    /// Places synchronously and checks nothing; used while quitting.
    func applyNow(_ requests: [Request]) {
        for request in requests {
            targets[request.id] = request.target
            episodes[request.id] = nil
        }
        placer.applyNow(requests.map(\.operation))
    }

    /// The window moved or resized on its own, not through us or the pointer, and is now at
    /// `frame`. It is put back unless it is where it belongs or was left, a check is already
    /// following it, or its app has used up its corrections.
    func windowMoved(_ request: Request, to frame: CGRect) {
        guard targets[request.id] == request.target, episodes[request.id] == nil else { return }
        switch request.target {
        case .shown(let cell):
            if PlacementCheck.matches(frame, cell) {
                leftAt[request.id] = nil
                return
            }
            if let left = leftAt[request.id], PlacementCheck.matches(frame, left) { return }
        case .parked:
            if ParkingGeometry.looksParked(frame, displays: displays()) { return }
        }
        guard budgets[request.id, default: CorrectionBudget()].spend(at: Date()) else {
            // Left there until the layout changes.
            leftAt[request.id] = frame
            stale.insert(request.id)
            onSettled?()
            return
        }
        episodes[request.id] = makeEpisode(request)
        pendingChecks[request.id] = nil
        submit([request], focus: nil, completion: nil)
    }

    /// Takes the window's frame as its target without placing it: a free window the user put
    /// somewhere, or a window the pointer holds.
    func record(_ id: WindowID, at frame: CGRect) {
        targets[id] = .shown(frame)
        leftAt[id] = nil
        episodes[id] = nil
    }

    /// The next `apply` places the window again, whatever its target.
    func invalidate(_ id: WindowID) {
        targets[id] = nil
        leftAt[id] = nil
        episodes[id] = nil
        pendingChecks[id] = nil
    }

    func invalidateParked() {
        for (id, target) in targets {
            if case .parked = target { invalidate(id) }
        }
    }

    func forget(pid: pid_t) {
        placer.forget(pid: pid)
    }

    func readTitles(_ windows: [(id: WindowID, pid: pid_t, element: AXUIElement)],
                    completion: @escaping @MainActor ([WindowID: String]) -> Void) {
        placer.readTitles(windows, completion: completion)
    }

    func forget(_ id: WindowID) {
        invalidate(id)
        placer.forget(window: id)
        stale.remove(id)
        running[id] = nil
        budgets[id] = nil
    }

    // MARK: Checks

    private func makeEpisode(_ request: Request) -> Episode {
        lastToken += 1
        let goal: PlacementCheck.Goal
        switch request.target {
        case .shown(let frame): goal = .cell(frame)
        case .parked: goal = .parked(displays: displays())
        }
        return Episode(request: request, check: PlacementCheck(goal), token: lastToken)
    }

    private func submit(_ requests: [Request], focus: WindowPlacer.Focus?, completion: (() -> Void)?) {
        guard !requests.isEmpty || focus != nil else {
            completion?()
            return
        }
        for request in requests { running[request.id, default: 0] += 1 }
        let tokens = requests.compactMap { request in episodes[request.id].map { (request.id, $0.token) } }
        placer.apply(requests.map(\.operation), focus: focus) { [weak self] answered in
            guard let self else { return }
            for request in requests { self.finished(request.id) }
            var queued = false
            for (id, token) in tokens {
                guard var episode = self.episodes[id], episode.token == token else { continue }
                episode.answered = answered.contains(id)
                self.episodes[id] = episode
                if let delay = episode.check.nextDelay {
                    let fireAt = ContinuousClock.now + .milliseconds(Int((delay * 1000).rounded()))
                    self.pendingChecks[id] = (token, fireAt)
                    queued = true
                }
            }
            if queued { self.armCheckTimer() }
            let reported = requests.filter { $0.followup == .report && self.targets[$0.id] == $0.target }.map(\.id)
            if !reported.isEmpty { self.onPlaced?(reported) }
            completion?()
        }
    }

    private func finished(_ id: WindowID) {
        guard let count = running[id] else { return }
        running[id] = count > 1 ? count - 1 : nil
    }

    private func armCheckTimer() {
        checkWork?.cancel()
        checkWork = nil
        guard let earliest = pendingChecks.values.map(\.fireAt).min() else { return }
        let now = ContinuousClock.now
        let remaining = now < earliest ? now.duration(to: earliest) : .zero
        let seconds = Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.fireChecks() }
        }
        checkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: work)
    }

    private func fireChecks() {
        checkWork = nil
        let horizon = ContinuousClock.now + .milliseconds(15)
        var batch: [(id: WindowID, pid: pid_t, element: AXUIElement)] = []
        var tokens: [WindowID: Int] = [:]
        for (id, entry) in pendingChecks where entry.fireAt <= horizon {
            pendingChecks[id] = nil
            guard let episode = episodes[id], episode.token == entry.token else { continue }
            batch.append((id, episode.request.pid, episode.request.element))
            tokens[id] = entry.token
        }
        armCheckTimer()
        guard !batch.isEmpty else { return }
        placer.readFrames(batch) { [weak self] frames in
            self?.judgeBatch(tokens, frames: frames)
        }
    }

    func seedEpisodeForTest(_ request: Request, answered: Bool = true) -> Int {
        targets[request.id] = request.target
        leftAt[request.id] = nil
        stale.remove(request.id)
        var episode = makeEpisode(request)
        episode.answered = answered
        episodes[request.id] = episode
        return episode.token
    }

    func judgeBatch(_ tokens: [WindowID: Int], frames: [WindowID: CGRect], now: Date = Date()) {
        var retries: [Request] = []
        var anySettled = false
        var refusals: [(id: WindowID, size: CGSize, target: Target)] = []
        for (id, token) in tokens {
            guard var episode = episodes[id], episode.token == token else { continue }
            switch episode.check.check(frames[id], answered: episode.answered, at: now) {
            case .retry:
                episodes[id] = episode
                retries.append(episode.request)
            case .settled:
                leftAt[id] = nil
                episodes[id] = nil
                anySettled = true
            case .accept:
                leftAt[id] = frames[id]
                episodes[id] = nil
                anySettled = true
            case .giveUp:
                leftAt[id] = frames[id]
                stale.insert(id)
                episodes[id] = nil
                anySettled = true
            case .refuse(let size):
                leftAt[id] = frames[id]
                episodes[id] = nil
                anySettled = true
                refusals.append((id, size, episode.request.target))
            }
        }
        if anySettled { onSettled?() }
        if !retries.isEmpty { submit(retries, focus: nil, completion: nil) }
        for refusal in refusals {
            // An earlier refusal in this batch can reflow the layout synchronously, giving this
            // window a new target or episode; skip stale pre-reflow measurements.
            guard targets[refusal.id] == refusal.target, episodes[refusal.id] == nil else { continue }
            onRefusal?(refusal.id, refusal.size)
        }
    }
}
