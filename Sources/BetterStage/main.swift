import AppKit
MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = AppDelegate(demo: CommandLine.arguments.contains("--demo"))
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
