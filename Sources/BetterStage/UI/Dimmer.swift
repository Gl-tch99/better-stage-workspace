import AppKit
import WorkspaceCore

/// Click-through translucent overlays that dim windows of apps other than the focused one.
/// Each overlay sits directly above its own window, so anything stacked above that window stays
/// bright and the dimming follows the real window order.
@MainActor
final class Dimmer {
    private var overlays: [WindowID: NSWindow] = [:]
    /// Inputs of the last update; the same inputs again change nothing, so they are skipped.
    private var applied: (targets: [WindowID: CGRect], focus: WindowID?)?

    var amount: CGFloat = 0.25 {
        didSet { if oldValue != amount { overlays.values.forEach { $0.alphaValue = amount } } }
    }

    /// `targets` maps the windows to dim to their frames in AX coordinates. A focus change re-orders
    /// every overlay above its window, since the window order may have changed with it.
    func update(_ targets: [WindowID: CGRect], focus: WindowID?) {
        if let applied, applied.focus == focus, applied.targets == targets { return }
        applied = (targets, focus)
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

    /// The next update applies in full, e.g. after a Space or display change.
    func invalidate() {
        applied = nil
    }

    func removeAll() {
        overlays.values.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        applied = nil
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
