import AppKit

// Window host for the end-to-end tests: real windows that behave like awkward apps. It runs as an
// accessory app, so window managers that follow regular apps (Better Stage itself) leave it alone.
//
// Commands on stdin, one per line; frames in AX coordinates (top-left origin, y down):
//   open <tag> <x> <y> <w> <h> [min=<w>,<h>] [snap=<n>] [bounce=<seconds>] [busy=<seconds>]
//       min:    minimum size, as apps with a minimum size
//       snap:   heights snap down to multiples of n, as terminals with a character grid
//       bounce: the first frame change from outside is undone that much later, as apps that
//               restore their saved frame
//       busy:   the first frame change from outside blocks the main thread, as a hung app
//   frame <tag> <x> <y> <w> <h>   the app moves its window itself
//   close <tag>
// Output: "ready <pid>", "opened <tag> <window number>", "framed <tag>", "bounced <tag>" and
// "changed <tag> <x> <y> <w> <h>" after every frame change. EOF on stdin quits.

final class HostWindow: NSWindow {
    var snap: CGFloat = 0

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var rect = frameRect
        if snap > 0 {
            let height = max(snap, (rect.height / snap).rounded(.down) * snap)
            rect.origin.y += rect.height - height
            rect.size.height = height
        }
        super.setFrame(rect, display: flag)
    }
}

final class Host: NSObject, NSWindowDelegate {
    private var windows: [String: HostWindow] = [:]
    private var bounceTo: [String: (frame: NSRect, after: TimeInterval)] = [:]
    private var busyFor: [String: TimeInterval] = [:]
    private var statusItem: NSStatusItem?
    private var changingItself = false

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private func cocoa(_ p: ArraySlice<String>) -> NSRect {
        let v = p.prefix(4).map { CGFloat(Double($0) ?? 0) }
        return NSRect(x: v[0], y: primaryHeight - v[1] - v[3], width: v[2], height: v[3])
    }

    private func ax(_ r: NSRect) -> String {
        "\(Int(r.minX)) \(Int(primaryHeight - r.maxY)) \(Int(r.width)) \(Int(r.height))"
    }

    private func tag(of window: NSWindow) -> String? {
        windows.first { $0.value === window }?.key
    }

    private func setOwnFrame(_ window: NSWindow, _ frame: NSRect) {
        changingItself = true
        window.setFrame(frame, display: true)
        changingItself = false
    }

    func handle(_ line: String) {
        let p = line.split(separator: " ").map(String.init)
        guard let command = p.first else { return }
        switch command {
        case "open" where p.count >= 6:
            let tag = p[1]
            let window = HostWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                    backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "Better Stage E2E \(tag)"
            window.delegate = self
            var bounce: TimeInterval?
            for option in p.dropFirst(6) {
                if option.hasPrefix("min=") {
                    let v = option.dropFirst(4).split(separator: ",").map { CGFloat(Double($0) ?? 0) }
                    window.minSize = NSSize(width: v[0], height: v[1])
                } else if option.hasPrefix("snap=") {
                    window.snap = CGFloat(Double(option.dropFirst(5)) ?? 0)
                } else if option.hasPrefix("bounce=") {
                    bounce = Double(option.dropFirst(7))
                } else if option.hasPrefix("busy=") {
                    busyFor[tag] = Double(option.dropFirst(5)) ?? 0
                }
            }
            windows[tag] = window
            setOwnFrame(window, cocoa(p[2...]))
            window.orderFrontRegardless()
            if let bounce { bounceTo[tag] = (window.frame, bounce) }
            print("opened \(tag) \(window.windowNumber)")
        case "frame" where p.count >= 6:
            guard let window = windows[p[1]] else { return }
            setOwnFrame(window, cocoa(p[2...]))
            print("framed \(p[1])")
        case "close" where p.count >= 2:
            windows.removeValue(forKey: p[1])?.close()
            print("closed \(p[1])")
        case "status" where p.count >= 2:
            if p[1] == "on" {
                if statusItem == nil {
                    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                    item.button?.title = "E2E"
                    statusItem = item
                }
                print("status_on")
            } else if p[1] == "off" {
                if let item = statusItem {
                    NSStatusBar.system.removeStatusItem(item)
                    statusItem = nil
                }
                print("status_off")
            } else {
                print("unknown \(line)")
            }
        default:
            print("unknown \(line)")
        }
    }

    private func changed(_ notification: Notification) {
        guard let window = notification.object as? HostWindow, let tag = tag(of: window) else { return }
        print("changed \(tag) \(ax(window.frame))")
        guard !changingItself else { return }
        if let seconds = busyFor.removeValue(forKey: tag) {
            DispatchQueue.main.async { Thread.sleep(forTimeInterval: seconds) }
        }
        if let saved = bounceTo.removeValue(forKey: tag) {
            DispatchQueue.main.asyncAfter(deadline: .now() + saved.after) {
                self.setOwnFrame(window, saved.frame)
                print("bounced \(tag)")
            }
        }
    }

    func windowDidResize(_ notification: Notification) { changed(notification) }
    func windowDidMove(_ notification: Notification) { changed(notification) }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let host = Host()
Thread {
    while let line = readLine() {
        DispatchQueue.main.async { host.handle(line) }
    }
    DispatchQueue.main.async { exit(0) }
}.start()
print("ready \(ProcessInfo.processInfo.processIdentifier)")
app.run()
