import AppKit
import CoreText
import WorkspaceCore

@MainActor
final class DemoContent {
    enum Style: CaseIterable { case editor, terminal, browser, notes, music, chat }
    private struct FakeWindow { let id: WindowID, pid: pid_t, style: Style, title: String }

    private static let apps: [Style: (pid: pid_t, bundle: String)] = [
        .editor: (9001, "com.apple.dt.Xcode"), .terminal: (9002, "com.apple.Terminal"), .browser: (9003, "com.apple.Safari"),
        .notes: (9004, "com.apple.Notes"), .music: (9005, "com.apple.Music"), .chat: (9006, "com.apple.MobileSMS"),
    ]
    private static let layouts: [[(Style, CGRect, String)]] = [
        [(.editor, CGRect(x: 0.03, y: 0.04, width: 0.64, height: 0.86), "WorkspaceState.swift"),
         (.terminal, CGRect(x: 0.52, y: 0.46, width: 0.45, height: 0.5), "zsh — swift test")],
        [(.browser, CGRect(x: 0.07, y: 0.05, width: 0.82, height: 0.88), "Apple Developer")],
        [(.notes, CGRect(x: 0.04, y: 0.12, width: 0.38, height: 0.72), "Research Notes"),
         (.browser, CGRect(x: 0.34, y: 0.05, width: 0.62, height: 0.82), "ScreenCaptureKit"),
         (.terminal, CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.5), "zsh — swift build")],
        [(.chat, CGRect(x: 0.18, y: 0.1, width: 0.56, height: 0.78), "Messages")],
        [(.music, CGRect(x: 0.1, y: 0.14, width: 0.58, height: 0.62), "Music"),
         (.terminal, CGRect(x: 0.6, y: 0.5, width: 0.36, height: 0.42), "htop")],
    ]

    private var windows: [WindowID: FakeWindow] = [:], appNames: [pid_t: String] = [:], sinks: [WindowID: NSHashTable<CALayer>] = [:]
    private var timer: Timer?, start = Date()

    static func settings() -> StoredSettings {
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        let switching = (1...7).map { #""alt+\#($0)": "workspace \#($0)""# }.joined(separator: ", ")
        let json = """
        { "workspaces": [{"name":"Code"},{"name":"Design","layout":"free"},{"name":"Research","layout":"deck"},{"name":"Chat"},{},{},{}],
          "gaps": {"outer":12,"inner":8}, "shelf": {"pinned": \(args.contains("--pinned")), "style": "\(args.contains("--compact-shelf") ? "compact" : "cards")"}, "fanDeckOnHold": true, "hotkeys": {\(switching)} }
        """
        var settings = (try? JSONDecoder().decode(StoredSettings.self, from: Data(json.utf8))) ?? StoredSettings()
        if let s = arg("--style") { settings.style = s }; if let t = arg("--theme") { settings.theme = t }; return settings
    }

    func populate(_ state: inout WorkspaceState) {
        var next: UInt32 = 1
        for display in state.displays {
            guard let area = state.availableFrame(for: display.id) else { continue }
            let orig = state.activeWorkspace[display.id]
            for (pos, ws) in state.workspaces(on: display.id).sorted(by: { $0.index < $1.index }).enumerated() where pos < Self.layouts.count {
                _ = state.switchTo(ws.id, now: .distantPast)
                for (style, r, title) in Self.layouts[pos] {
                    let id = WindowID(next); next += 1; let app = Self.apps[style]!
                    windows[id] = FakeWindow(id: id, pid: app.pid, style: style, title: title)
                    _ = state.assignNewWindow(WindowDescriptor(id: id, pid: app.pid, bundleID: app.bundle,
                        frame: CGRect(x: area.minX + r.minX * area.width, y: area.minY + r.minY * area.height, width: r.width * area.width, height: r.height * area.height)),
                        now: .distantPast)
                    _ = state.noteFocus(id, now: .distantPast)
                }
            }
            if let orig { _ = state.switchTo(orig, now: .distantPast) }
        }
    }

    func title(for id: WindowID) -> String? { windows[id]?.title }
    func appName(for pid: pid_t) -> String? {
        if let c = appNames[pid] { return c }
        guard let b = Self.apps.values.first(where: { $0.pid == pid })?.bundle,
              let n = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b).map({ FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }) else { return nil }
        appNames[pid] = n; return n
    }
    func icon(for pid: pid_t) -> NSImage? {
        guard let b = Self.apps.values.first(where: { $0.pid == pid })?.bundle,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) else { return NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
    func attach(_ layer: CALayer, to id: WindowID) {
        let t = sinks[id] ?? .weakObjects(); t.add(layer); sinks[id] = t; guard timer == nil else { return }
        let tm = Timer(timeInterval: 1 / 8.0, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        tm.tolerance = 0.025; RunLoop.main.add(tm, forMode: .common); timer = tm
    }
    func detach(_ layer: CALayer, from id: WindowID) { sinks[id]?.remove(layer) }
    func stop() { timer?.invalidate(); timer = nil }
    private func tick() {
        let t = Date().timeIntervalSince(start)
        for (id, layers) in sinks {
            guard let w = windows[id] else { continue }
            for l in layers.allObjects {
                l.contents = DemoRenderer.image(w.style, title: w.title, time: t + Double(id.rawValue) * 1.7,
                                                size: CGSize(width: l.bounds.width * l.contentsScale, height: l.bounds.height * l.contentsScale))
            }
        }
    }
}

enum DemoRenderer {
    static func image(_ style: DemoContent.Style, title: String, time: Double, size: CGSize) -> CGImage? {
        let w = Int(size.width), h = Int(size.height); guard w > 1, h > 1,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        let W = CGFloat(w), H = CGFloat(h), bar = max(H * 0.07, 10), dark = style == .editor || style == .terminal || style == .music
        let rgb = { (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) in CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        func fill(_ r: CGRect, _ c: CGColor) { ctx.setFillColor(c); ctx.fill(r) }
        func grad(_ r: CGRect, _ h0: CGFloat, _ s0: CGFloat, _ b0: CGFloat, _ h1: CGFloat, _ s1: CGFloat, _ b1: CGFloat) {
            let cs = [NSColor(hue: h0, saturation: s0, brightness: b0, alpha: 1).cgColor, NSColor(hue: h1, saturation: s1, brightness: b1, alpha: 1).cgColor] as CFArray
            guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cs, locations: [0, 1]) else { return }
            ctx.saveGState(); ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.height * 0.08, cornerHeight: r.height * 0.08, transform: nil))
            ctx.clip(); ctx.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY), options: []); ctx.restoreGState()
        }
        fill(CGRect(x: 0, y: 0, width: W, height: H), dark ? rgb(0.12, 0.12, 0.14, 1) : rgb(0.98, 0.98, 0.97, 1))
        switch style {
        case .editor:
            fill(CGRect(x: 0, y: bar, width: W * 0.2, height: H - bar), rgb(0.16, 0.16, 0.19, 1))
            let lh = max(H * 0.035, 3), pal = [rgb(0.99, 0.42, 0.6, 0.85), rgb(0.42, 0.77, 0.99, 0.85), rgb(0.62, 0.9, 0.45, 0.85), rgb(0.99, 0.75, 0.35, 0.85), rgb(0.75, 0.6, 0.99, 0.85)]
            var y = bar + lh - CGFloat((time * 10).truncatingRemainder(dividingBy: Double(lh) * 4)), n = 0
            while y < H {
                var x = W * 0.24 + CGFloat([0, 1, 2, 2, 1, 3, 2][n % 7]) * W * 0.03
                for k in 0..<(2 + n % 3) { let l = W * CGFloat([0.08, 0.14, 0.06, 0.2, 0.1][(n + k) % 5]); fill(CGRect(x: x, y: y, width: l, height: lh * 0.55), pal[(n * 3 + k) % pal.count]); x += l + W * 0.015 }
                y += lh * 1.6; n += 1
            }
            if Int(time * 2) % 2 == 0 { fill(CGRect(x: W * 0.62, y: H * 0.52, width: 2, height: lh), .white) }
        case .terminal:
            let lh = max(H * 0.06, 4)
            for i in 0..<(Int(time * 3) % 12 + 1) {
                let y = bar + lh * 0.6 + CGFloat(i) * lh * 1.3; if y >= H - lh { break }
                fill(CGRect(x: W * 0.04, y: y, width: W * CGFloat(0.25 + Double((i * 37) % 50) / 100), height: lh * 0.6), i % 3 == 0 ? rgb(0.38, 0.92, 0.55, 1) : rgb(0.82, 0.84, 0.86, 0.8))
            }
            text(ctx, clock(), at: CGPoint(x: W * 0.04, y: H - lh * 1.6), size: lh * 1.1, color: rgb(0.38, 0.92, 0.55, 1))
        case .browser:
            fill(CGRect(x: 0, y: bar, width: W, height: H * 0.08), rgb(0.93, 0.94, 0.96, 1))
            let hue = CGFloat((time * 0.05).truncatingRemainder(dividingBy: 1)), hero = CGRect(x: W * 0.08, y: bar + H * 0.14, width: W * 0.84, height: H * 0.34)
            grad(hero, hue, 0.55, 0.95, (hue + 0.15).truncatingRemainder(dividingBy: 1), 0.7, 0.85)
            text(ctx, title, at: CGPoint(x: hero.minX + W * 0.04, y: hero.midY - H * 0.03), size: H * 0.06, color: .white)
            for i in 0..<5 { fill(CGRect(x: W * 0.08, y: hero.maxY + H * (0.05 + CGFloat(i) * 0.06), width: W * [0.8, 0.7, 0.84, 0.6, 0.76][i], height: H * 0.022), rgb(0.78, 0.8, 0.84, 1)) }
            fill(CGRect(x: 0, y: bar + H * 0.08 - 2, width: W * CGFloat((time * 0.15).truncatingRemainder(dividingBy: 1)), height: 2), rgb(0.2, 0.48, 1, 1))
        case .notes:
            fill(CGRect(x: 0, y: bar, width: W, height: H - bar), rgb(0.99, 0.96, 0.85, 1))
            for i in 0..<12 {
                let y = bar + H * 0.06 + CGFloat(i) * H * 0.065; if y >= H - H * 0.04 { break }
                let rev = min(1, max(0, CGFloat(time * 0.5) - CGFloat(i) * 0.15).truncatingRemainder(dividingBy: 2.5))
                fill(CGRect(x: W * 0.08, y: y, width: W * 0.8 * min(rev, 1), height: H * 0.025), rgb(0.42, 0.36, 0.25, 0.75))
            }
        case .music:
            let hue = CGFloat((time * 0.08).truncatingRemainder(dividingBy: 1)), art = CGRect(x: W * 0.08, y: bar + H * 0.1, width: min(W * 0.4, H * 0.6), height: min(W * 0.4, H * 0.6))
            grad(art, hue, 0.8, 0.9, (hue + 0.4).truncatingRemainder(dividingBy: 1), 0.8, 0.6)
            let bw = W * 0.38 / 16
            for i in 0..<16 { let bh = H * 0.4 * CGFloat(0.25 + 0.75 * abs(sin(time * 3 + Double(i) * 0.7))); fill(CGRect(x: W * 0.55 + CGFloat(i) * bw, y: art.maxY - bh, width: bw * 0.7, height: bh), rgb(1, 0.3, 0.45, 0.9)) }
            fill(CGRect(x: W * 0.08, y: H * 0.88, width: W * 0.84, height: 3), rgb(1, 1, 1, 0.2))
            fill(CGRect(x: W * 0.08, y: H * 0.88, width: W * 0.84 * CGFloat((time * 0.03).truncatingRemainder(dividingBy: 1)), height: 3), .white)
        case .chat:
            fill(CGRect(x: 0, y: bar, width: W * 0.3, height: H - bar), rgb(0.95, 0.95, 0.96, 1))
            let shift = CGFloat((time * 12).truncatingRemainder(dividingBy: Double(H * 0.14)))
            for i in 0..<9 {
                let mine = i % 3 == 1, y = H - CGFloat(i) * H * 0.14 - H * 0.12 - shift; if y <= bar { continue }
                let bw = W * [0.3, 0.42, 0.24, 0.36][i % 4]
                ctx.addPath(CGPath(roundedRect: CGRect(x: mine ? W * 0.95 - bw : W * 0.34, y: y, width: bw, height: H * 0.09), cornerWidth: H * 0.04, cornerHeight: H * 0.04, transform: nil))
                ctx.setFillColor(mine ? rgb(0.18, 0.5, 1, 1) : rgb(0.9, 0.9, 0.92, 1)); ctx.fillPath()
            }
        }
        fill(CGRect(x: 0, y: 0, width: W, height: bar), dark ? rgb(0.2, 0.2, 0.23, 1) : rgb(0.92, 0.92, 0.93, 1))
        let dot = bar * 0.36
        for (i, c) in [rgb(1, 0.37, 0.34, 1), rgb(1, 0.74, 0.18, 1), rgb(0.16, 0.79, 0.25, 1)].enumerated() {
            ctx.setFillColor(c); ctx.fillEllipse(in: CGRect(x: bar * 0.5 + CGFloat(i) * dot * 1.7, y: (bar - dot) / 2, width: dot, height: dot))
        }
        text(ctx, clock(), at: CGPoint(x: W - bar * 4.2, y: bar * 0.22), size: bar * 0.5, color: dark ? rgb(1, 1, 1, 0.6) : rgb(0, 0, 0, 0.5))
        return ctx.makeImage()
    }

    private static func clock() -> String {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    private static func text(_ ctx: CGContext, _ string: String, at point: CGPoint, size: CGFloat, color: CGColor) {
        guard size >= 3 else { return }
        let attr = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("SFMono-Medium" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        ctx.saveGState(); ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: point.x, y: point.y + size); CTLineDraw(CTLineCreateWithAttributedString(attr), ctx); ctx.restoreGState()
    }
}
