import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate(demo: CommandLine.arguments.contains("--demo"))
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
