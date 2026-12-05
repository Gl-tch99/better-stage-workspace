import AppKit
import WorkspaceCore

/// Click-through translucent overlays that dim windows of apps other than the focused one.
/// Overlays are reassigned in-place across focus changes and pooled when hidden to avoid
/// per-switch `NSWindow` churn and synchronous WindowServer flushes.
@MainActor
final class Dimmer {
    private static let maxPoolSize = 8
    private var overlays: [WindowID: NSWindow] = [:]
    private var idlePool: [NSWindow] = []
    private var generations: [ObjectIdentifier: UInt64] = [:]
    private var nextGeneration: UInt64 = 0
    /// Inputs of the last update; the same inputs again change nothing, so they are skipped.
    private var applied: (targets: [WindowID: CGRect], focus: WindowID?)?
    private(set) var createdOverlayCount = 0

    var amount: CGFloat = 0.25 {
        didSet { if oldValue != amount { overlays.values.forEach { $0.alphaValue = amount } } }
    }

    /// `targets` maps the windows to dim to their frames in AX coordinates. A focus change re-orders
    /// every overlay above its window, since the window order may have changed with it.
    func update(_ targets: [WindowID: CGRect], focus: WindowID?) {
        if let applied, applied.focus == focus, applied.targets == targets { return }
        let focusChanged = applied?.focus != focus
        let previousTargets = applied?.targets ?? [:]
        applied = (targets, focus)

        let leaving = overlays.keys.filter { targets[$0] == nil }
        let entering = targets.keys.filter { overlays[$0] == nil }
        let pairCount = min(leaving.count, entering.count)

        // Direct in-place reassignment: avoid allocating a new NSWindow or ordering out during focus swaps.
        for i in 0..<pairCount {
            let oldID = leaving[i]
            let newID = entering[i]
            guard let overlay = overlays.removeValue(forKey: oldID), let frame = targets[newID] else { continue }
            overlays[newID] = overlay
            _ = bumpGeneration(for: overlay)
            let target = ScreenSpace.toCocoa(frame)
            if overlay.frame != target { overlay.setFrame(target, display: false) }
            overlay.order(.above, relativeTo: Int(newID.rawValue))
            if overlay.alphaValue != amount { overlay.alphaValue = amount }
        }

        // Remaining leaving overlays fade out and return to the pool if not reused meanwhile.
        for oldID in leaving.dropFirst(pairCount) {
            guard let overlay = overlays.removeValue(forKey: oldID) else { continue }
            let gen = bumpGeneration(for: overlay)
            fade(overlay, to: 0) { [weak self, weak overlay] in
                guard let self, let overlay, self.generations[ObjectIdentifier(overlay)] == gen else { return }
                overlay.orderOut(nil)
                if self.idlePool.count < Self.maxPoolSize {
                    self.idlePool.append(overlay)
                } else {
                    self.generations[ObjectIdentifier(overlay)] = nil
                }
            }
        }

        // Update existing overlays that stay visible.
        for (id, frame) in targets {
            guard let overlay = overlays[id], !entering.contains(id) else { continue }
            let target = ScreenSpace.toCocoa(frame)
            let frameChanged = overlay.frame != target
            if frameChanged { overlay.setFrame(target, display: false) }
            if focusChanged || frameChanged || previousTargets[id] == nil {
                overlay.order(.above, relativeTo: Int(id.rawValue))
            }
            if overlay.alphaValue != amount { overlay.alphaValue = amount }
        }

        // Remaining entering targets pull from idlePool or allocate a new overlay.
        for newID in entering.dropFirst(pairCount) {
            guard let frame = targets[newID] else { continue }
            let overlay = idlePool.popLast() ?? makeOverlay()
            overlays[newID] = overlay
            _ = bumpGeneration(for: overlay)
            let target = ScreenSpace.toCocoa(frame)
            if overlay.frame != target { overlay.setFrame(target, display: false) }
            overlay.order(.above, relativeTo: Int(newID.rawValue))
            overlay.alphaValue = 0
            fade(overlay, to: amount)
        }
    }

    /// The next update applies in full, e.g. after a Space or display change.
    func invalidate() {
        applied = nil
    }

    func removeAll() {
        for overlay in overlays.values {
            _ = bumpGeneration(for: overlay)
            overlay.orderOut(nil)
        }
        for overlay in idlePool {
            _ = bumpGeneration(for: overlay)
            overlay.orderOut(nil)
        }
        overlays.removeAll()
        idlePool.removeAll()
        generations.removeAll()
        applied = nil
    }

    private func bumpGeneration(for overlay: NSWindow) -> UInt64 {
        nextGeneration &+= 1
        generations[ObjectIdentifier(overlay)] = nextGeneration
        return nextGeneration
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
        createdOverlayCount += 1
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
