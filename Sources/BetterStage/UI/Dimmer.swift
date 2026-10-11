import AppKit
import WorkspaceCore

/// Click-through translucent overlays that dim windows of apps other than the focused one.
/// Each overlay sits directly above its own window, so anything stacked above that window stays
/// bright and the dimming follows the real window order.
@MainActor
final class Dimmer {
    private var overlays: [WindowID: NSWindow] = [:]

    var amount: CGFloat = 0.25 {
        didSet { if oldValue != amount { overlays.values.forEach { $0.alphaValue = amount } } }
    }

    /// `targets` maps the windows to dim to their frames in AX coordinates.
    func update(_ targets: [WindowID: CGRect]) {
        for (id, overlay) in overlays where targets[id] == nil {
            overlays[id] = nil
            fade(overlay, to: 0) { overlay.orderOut(nil) }
        }
        for (id, frame) in targets {
            let isNew = overlays[id] == nil
            let overlay = overlays[id] ?? makeOverlay()
            overlays[id] = overlay
            let target = ScreenSpace.toCocoa(frame)
            if overlay.frame != target { overlay.setFrame(target, display: false) }
            overlay.order(.above, relativeTo: Int(id.rawValue))
            if isNew {
                overlay.alphaValue = 0
                fade(overlay, to: amount)
            }
        }
    }

    func removeAll() {
        overlays.values.forEach { $0.orderOut(nil) }
        overlays.removeAll()
    }

    private func fade(_ overlay: NSWindow, to alpha: CGFloat, completion: (() -> Void)? = nil) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0 : 0.18
            overlay.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }

    private func makeOverlay() -> NSWindow {
        let overlay = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true
        overlay.level = .normal
        overlay.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        overlay.isReleasedWhenClosed = false
        overlay.animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        // Close to the corner radius of macOS 26 windows.
        view.layer?.cornerRadius = 16
        view.layer?.cornerCurve = .continuous
        overlay.contentView = view
        return overlay
    }
}
