import AppKit
import WorkspaceCore

/// Click-through translucent overlays that dim windows of apps other than the focused one.
/// Overlays are reassigned in-place across focus changes and pooled when hidden to avoid
/// per-switch `NSWindow` churn and synchronous WindowServer flushes.
@MainActor
final class Dimmer {
    private static let maxPoolSize = 8
    private static let fadeDuration: TimeInterval = 0.14
    private static let maxCornerRadius: CGFloat = 16

    private var overlays: [WindowID: NSWindow] = [:]
    private var fadingOut: [ObjectIdentifier: NSWindow] = [:]
    private var idlePool: [NSWindow] = []
    private var animatingIn: Set<ObjectIdentifier> = []
    private var generations: [ObjectIdentifier: UInt64] = [:]
    private var nextGeneration: UInt64 = 0
    /// Inputs of the last update; the same inputs again change nothing, so they are skipped.
    private var applied: (targets: [WindowID: CGRect], focus: WindowID?)?
    private(set) var createdOverlayCount = 0

    var activeWindowIDs: Set<WindowID> { Set(overlays.keys) }
    var activeOverlayCount: Int { overlays.count }
    var pooledOverlayCount: Int { idlePool.count }
    func overlayFrame(for id: WindowID) -> CGRect? { overlays[id]?.frame }
    func overlayWindow(for id: WindowID) -> NSWindow? { overlays[id] }

    var amount: CGFloat = 0.18 {
        didSet {
            guard oldValue != amount else { return }
            for overlay in overlays.values {
                let key = ObjectIdentifier(overlay)
                _ = bumpGeneration(for: overlay)
                animatingIn.remove(key)
                setAlphaImmediately(overlay, to: amount)
            }
        }
    }

    /// `targets` maps the windows to dim to their frames in AX coordinates. A focus change re-orders
    /// every overlay above its window, since the window order may have changed with it.
    func update(_ targets: [WindowID: CGRect], focus: WindowID?, animated: Bool = true) {
        if !animated, !fadingOut.isEmpty {
            flushFadingOut()
        }
        if let applied, applied.focus == focus, applied.targets == targets { return }
        let focusChanged = applied?.focus != focus
        let previousTargets = applied?.targets ?? [:]
        applied = (targets, focus)

        let leaving = overlays.keys.filter { targets[$0] == nil }
        let entering = targets.keys.filter { overlays[$0] == nil }
        let enteringSet = Set(entering)
        let pairCount = min(leaving.count, entering.count)

        // Direct in-place reassignment: avoid allocating a new NSWindow or ordering out during focus swaps.
        for i in 0..<pairCount {
            let oldID = leaving[i]
            let newID = entering[i]
            guard let overlay = overlays.removeValue(forKey: oldID), let frame = targets[newID] else { continue }
            let key = ObjectIdentifier(overlay)
            _ = bumpGeneration(for: overlay)
            animatingIn.remove(key)
            setAlphaImmediately(overlay, to: 0)
            overlays[newID] = overlay
            _ = applyFrame(frame, to: overlay)
            overlay.order(.above, relativeTo: Int(newID.rawValue))
            applyAlpha(for: overlay, key: key, to: amount, animated: animated)
        }

        // Remaining leaving overlays fade out (or hide immediately) and return to the pool if not reused.
        for oldID in leaving.dropFirst(pairCount) {
            guard let overlay = overlays.removeValue(forKey: oldID) else { continue }
            let key = ObjectIdentifier(overlay)
            let gen = bumpGeneration(for: overlay)
            animatingIn.remove(key)
            if animated {
                fadingOut[key] = overlay
                fade(overlay, to: 0) { [weak self, weak overlay] in
                    guard let self, let overlay, self.generations[key] == gen else { return }
                    self.fadingOut.removeValue(forKey: key)
                    overlay.orderOut(nil)
                    self.returnToPool(overlay)
                }
            } else {
                setAlphaImmediately(overlay, to: 0)
                overlay.orderOut(nil)
                returnToPool(overlay)
            }
        }

        // Update existing overlays that stay visible.
        for (id, frame) in targets where !enteringSet.contains(id) {
            guard let overlay = overlays[id] else { continue }
            let key = ObjectIdentifier(overlay)
            let frameChanged = applyFrame(frame, to: overlay)
            if focusChanged || frameChanged || previousTargets[id] == nil {
                overlay.order(.above, relativeTo: Int(id.rawValue))
            }
            if !animatingIn.contains(key), overlay.alphaValue != amount {
                setAlphaImmediately(overlay, to: amount)
            }
        }

        // Remaining entering targets pull from idlePool, reclaim a fading overlay, or allocate a new one.
        for newID in entering.dropFirst(pairCount) {
            guard let frame = targets[newID] else { continue }
            let overlay = takeOverlay()
            let key = ObjectIdentifier(overlay)
            overlays[newID] = overlay
            _ = bumpGeneration(for: overlay)
            animatingIn.remove(key)
            setAlphaImmediately(overlay, to: 0)
            _ = applyFrame(frame, to: overlay)
            overlay.order(.above, relativeTo: Int(newID.rawValue))
            applyAlpha(for: overlay, key: key, to: amount, animated: animated)
        }
    }

    /// The next update applies in full, e.g. after a Space or display change.
    func invalidate() {
        applied = nil
    }

    func removeAll() {
        for overlay in overlays.values {
            _ = bumpGeneration(for: overlay)
            setAlphaImmediately(overlay, to: 0)
            overlay.orderOut(nil)
        }
        for overlay in fadingOut.values {
            _ = bumpGeneration(for: overlay)
            setAlphaImmediately(overlay, to: 0)
            overlay.orderOut(nil)
        }
        for overlay in idlePool {
            _ = bumpGeneration(for: overlay)
            overlay.orderOut(nil)
        }
        overlays.removeAll()
        fadingOut.removeAll()
        idlePool.removeAll()
        animatingIn.removeAll()
        generations.removeAll()
        applied = nil
    }

    private func takeOverlay() -> NSWindow {
        if let pooled = idlePool.popLast() {
            return pooled
        }
        if let (key, fading) = fadingOut.first {
            fadingOut.removeValue(forKey: key)
            return fading
        }
        return makeOverlay()
    }

    private func returnToPool(_ overlay: NSWindow) {
        if idlePool.count < Self.maxPoolSize {
            idlePool.append(overlay)
        } else {
            generations[ObjectIdentifier(overlay)] = nil
        }
    }

    private func flushFadingOut() {
        for (_, overlay) in fadingOut {
            _ = bumpGeneration(for: overlay)
            setAlphaImmediately(overlay, to: 0)
            overlay.orderOut(nil)
            returnToPool(overlay)
        }
        fadingOut.removeAll()
    }

    private func applyFrame(_ frame: CGRect, to overlay: NSWindow) -> Bool {
        let target = ScreenSpace.toCocoa(frame)
        let changed = overlay.frame != target
        if changed { overlay.setFrame(target, display: false) }
        let radius = min(Self.maxCornerRadius, min(target.width, target.height) / 2)
        if let layer = overlay.contentView?.layer, layer.cornerRadius != radius {
            layer.cornerRadius = radius
        }
        return changed
    }

    private func applyAlpha(for overlay: NSWindow, key: ObjectIdentifier, to targetAlpha: CGFloat, animated: Bool) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animated, !reduceMotion else {
            animatingIn.remove(key)
            setAlphaImmediately(overlay, to: targetAlpha)
            return
        }
        let gen = generations[key] ?? bumpGeneration(for: overlay)
        animatingIn.insert(key)
        fade(overlay, to: targetAlpha) { [weak self] in
            guard let self, self.generations[key] == gen else { return }
            self.animatingIn.remove(key)
        }
    }

    private func setAlphaImmediately(_ overlay: NSWindow, to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            overlay.animator().alphaValue = alpha
        }
        overlay.alphaValue = alpha
    }

    private func bumpGeneration(for overlay: NSWindow) -> UInt64 {
        nextGeneration &+= 1
        generations[ObjectIdentifier(overlay)] = nextGeneration
        return nextGeneration
    }

    private func fade(_ overlay: NSWindow, to alpha: CGFloat, completion: (() -> Void)? = nil) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0 : Self.fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            overlay.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }

    private func makeOverlay() -> NSWindow {
        createdOverlayCount += 1
        let overlay = DimOverlayWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true
        overlay.hidesOnDeactivate = false
        overlay.isMovable = false
        overlay.level = .normal
        overlay.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone, .moveToActiveSpace]
        overlay.isReleasedWhenClosed = false
        overlay.animationBehavior = .none
        let view = DimOverlayView()
        view.wantsLayer = true
        view.updateFill()
        // Close to the corner radius of macOS 26 windows.
        view.layer?.cornerRadius = Self.maxCornerRadius
        view.layer?.cornerCurve = .continuous
        overlay.contentView = view
        return overlay
    }
}

private final class DimOverlayView: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    func updateFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.backgroundColor = (isDark ? NSColor.black : NSColor.systemGray).cgColor
        }
    }
}

private final class DimOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
