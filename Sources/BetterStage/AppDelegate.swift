import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let demo: Bool
    private var coordinator: Coordinator?
    private var statusMenu: StatusMenu?
    private var signalSources: [DispatchSourceSignal] = []

    init(demo: Bool) {
        self.demo = demo
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let coordinator = Coordinator(demo: demo)
        self.coordinator = coordinator
        statusMenu = StatusMenu(coordinator: coordinator)
        coordinator.start()
        installSignalHandlers()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }

    /// Ctrl-C or `kill` from a terminal still puts every parked window back on screen.
    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }
}
