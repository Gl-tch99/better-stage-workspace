@testable import BetterStage

// The placement queue is serial. An empty read waits for prior submissions and
// their main-thread callbacks without triggering another layout.
@MainActor
func waitForPlacements(_ coord: Coordinator) async {
    await withCheckedContinuation { done in
        coord.supervisor.readFrames([]) { _ in done.resume() }
    }
}
