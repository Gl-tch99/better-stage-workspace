import AppKit
import ApplicationServices
import WorkspaceCore

@MainActor
final class PlacementSupervisor {
    enum Target: Equatable { case shown(CGRect), parked(CGPoint) }
    enum Followup { case check, report, none }

    struct Request {
        let id: WindowID, pid: pid_t, element: AXUIElement, target: Target, followup: Followup
        var operation: WindowPlacer.Operation {
            switch target {
            case .shown(let frame): .init(id: id, pid: pid, element: element, action: .show(frame))
            case .parked(let origin): .init(id: id, pid: pid, element: element, action: .park(origin))
            }
        }
    }

    var onRefusal: ((WindowID, CGSize) -> Void)?, onPlaced: (([WindowID]) -> Void)?, onSettled: (() -> Void)?, displays: () -> [CGRect] = { [] }
    private struct Episode { let request: Request; var check: PlacementCheck; let token: Int; var answered = false }
    private let placer: WindowPlacer
    private var targets: [WindowID: Target] = [:], leftAt: [WindowID: CGRect] = [:], stale: Set<WindowID> = []
    private var running: [WindowID: Int] = [:], episodes: [WindowID: Episode] = [:]
    private var pendingChecks: [WindowID: (token: Int, fireAt: ContinuousClock.Instant)] = [:]
    private var checkWork: DispatchWorkItem?, budgets: [WindowID: CorrectionBudget] = [:], lastToken = 0

    init(placer: WindowPlacer) { self.placer = placer }
    func target(of id: WindowID) -> Target? { targets[id] }
    func frame(of id: WindowID) -> CGRect? { leftAt[id] ?? { if case .shown(let f) = targets[id] { f } else { nil } }() }
    func isPlacing(_ id: WindowID) -> Bool { running[id] != nil }

    func apply(_ requests: [Request], focus: WindowPlacer.Focus?, completion: (() -> Void)? = nil) {
        let changed = requests.filter { targets[$0.id] != $0.target || stale.contains($0.id) }
        for r in changed {
            targets[r.id] = r.target; leftAt[r.id] = nil; stale.remove(r.id); budgets[r.id] = nil
            episodes[r.id] = r.followup == .check ? makeEpisode(r) : nil
        }
        submit(changed, focus: focus, completion: completion)
    }

    func applyNow(_ requests: [Request]) {
        for r in requests { targets[r.id] = r.target; episodes[r.id] = nil }
        placer.applyNow(requests.map(\.operation))
    }

    func windowMoved(_ request: Request, to frame: CGRect) {
        guard targets[request.id] == request.target, episodes[request.id] == nil else { return }
        switch request.target {
        case .shown(let cell): if PlacementCheck.matches(frame, cell) { leftAt[request.id] = nil; return }
            if let left = leftAt[request.id], PlacementCheck.matches(frame, left) { return }
        case .parked: if ParkingGeometry.looksParked(frame, displays: displays()) { return }
        }
        guard budgets[request.id, default: CorrectionBudget()].spend(at: Date()) else {
            leftAt[request.id] = frame; stale.insert(request.id); onSettled?(); return
        }
        episodes[request.id] = makeEpisode(request); pendingChecks[request.id] = nil; submit([request], focus: nil, completion: nil)
    }

    func record(_ id: WindowID, at frame: CGRect) { targets[id] = .shown(frame); leftAt[id] = nil; episodes[id] = nil }
    func invalidate(_ id: WindowID) { targets[id] = nil; leftAt[id] = nil; episodes[id] = nil; pendingChecks[id] = nil }
    func invalidateParked() { for (id, t) in targets { if case .parked = t { invalidate(id) } } }
    func forget(pid: pid_t) { placer.forget(pid: pid) }
    func readTitles(_ w: [(id: WindowID, pid: pid_t, element: AXUIElement)], completion: @escaping @MainActor ([WindowID: String]) -> Void) { placer.readTitles(w, completion: completion) }
    func forget(_ id: WindowID) { invalidate(id); placer.forget(window: id); stale.remove(id); running[id] = nil; budgets[id] = nil }

    private func makeEpisode(_ request: Request) -> Episode {
        lastToken += 1
        let goal: PlacementCheck.Goal = switch request.target { case .shown(let f): .cell(f); case .parked: .parked(displays: displays()) }
        return Episode(request: request, check: PlacementCheck(goal), token: lastToken)
    }

    private func submit(_ requests: [Request], focus: WindowPlacer.Focus?, completion: (() -> Void)?) {
        guard !requests.isEmpty || focus != nil else { completion?(); return }
        for r in requests { running[r.id, default: 0] += 1 }
        let tokens = requests.compactMap { r in episodes[r.id].map { (r.id, $0.token) } }
        placer.apply(requests.map(\.operation), focus: focus) { [weak self] answered in
            guard let self else { return }
            for r in requests { self.running[r.id] = self.running[r.id].flatMap { $0 > 1 ? $0 - 1 : nil } }
            var queued = false
            for (id, token) in tokens {
                guard var ep = self.episodes[id], ep.token == token else { continue }
                ep.answered = answered.contains(id); self.episodes[id] = ep
                if let d = ep.check.nextDelay { self.pendingChecks[id] = (token, ContinuousClock.now + .milliseconds(Int((d * 1000).rounded()))); queued = true }
            }
            if queued { self.armCheckTimer() }
            let reported = requests.filter { $0.followup == .report && self.targets[$0.id] == $0.target }.map(\.id)
            if !reported.isEmpty { self.onPlaced?(reported) }; completion?()
        }
    }

    private func armCheckTimer() {
        checkWork?.cancel(); checkWork = nil; guard let earliest = pendingChecks.values.map(\.fireAt).min() else { return }
        let now = ContinuousClock.now, rem = now < earliest ? now.duration(to: earliest) : .zero
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fireChecks() } }
        checkWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + max(0, Double(rem.components.seconds) + Double(rem.components.attoseconds) / 1e18), execute: work)
    }

    private func fireChecks() {
        checkWork = nil; let horizon = ContinuousClock.now + .milliseconds(15)
        var batch: [(id: WindowID, pid: pid_t, element: AXUIElement)] = [], tokens: [WindowID: Int] = [:]
        for (id, entry) in pendingChecks where entry.fireAt <= horizon {
            pendingChecks[id] = nil; guard let ep = episodes[id], ep.token == entry.token else { continue }
            batch.append((id, ep.request.pid, ep.request.element)); tokens[id] = entry.token
        }
        armCheckTimer(); if !batch.isEmpty { placer.readFrames(batch) { [weak self] frames in self?.judgeBatch(tokens, frames: frames) } }
    }

    func seedEpisodeForTest(_ request: Request, answered: Bool = true) -> Int {
        targets[request.id] = request.target; leftAt[request.id] = nil; stale.remove(request.id)
        var ep = makeEpisode(request); ep.answered = answered; episodes[request.id] = ep; return ep.token
    }

    func judgeBatch(_ tokens: [WindowID: Int], frames: [WindowID: CGRect], now: Date = Date()) {
        var retries: [Request] = [], anySettled = false, refusals: [(id: WindowID, size: CGSize, target: Target)] = []
        for (id, token) in tokens {
            guard var ep = episodes[id], ep.token == token else { continue }
            switch ep.check.check(frames[id], answered: ep.answered, at: now) {
            case .retry: episodes[id] = ep; retries.append(ep.request)
            case .settled: leftAt[id] = nil; episodes[id] = nil; anySettled = true
            case .accept: leftAt[id] = frames[id]; episodes[id] = nil; anySettled = true
            case .giveUp: leftAt[id] = frames[id]; stale.insert(id); episodes[id] = nil; anySettled = true
            case .refuse(let size): leftAt[id] = frames[id]; episodes[id] = nil; anySettled = true; refusals.append((id, size, ep.request.target))
            }
        }
        if anySettled { onSettled?() }
        if !retries.isEmpty { submit(retries, focus: nil, completion: nil) }
        for r in refusals where targets[r.id] == r.target && episodes[r.id] == nil { onRefusal?(r.id, r.size) }
    }
}
