import AppKit
import WorkspaceCore

@MainActor
final class Dimmer {
    private static let maxPoolSize = 8, fadeDuration: TimeInterval = 0.14, maxCornerRadius: CGFloat = 16
    private var overlays: [WindowID: NSWindow] = [:], fadingOut: [ObjectIdentifier: NSWindow] = [:], idlePool: [NSWindow] = []
    private var animatingIn: Set<ObjectIdentifier> = [], generations: [ObjectIdentifier: UInt64] = [:], nextGeneration: UInt64 = 0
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
            for o in overlays.values { _ = bumpGeneration(for: o); setAlphaImmediately(o, to: amount) }
        }
    }

    func update(_ targets: [WindowID: CGRect], focus: WindowID?, animated: Bool = true) {
        if !animated, !fadingOut.isEmpty { flushFadingOut() }
        if let applied, applied.focus == focus, applied.targets == targets { return }
        let focusChanged = applied?.focus != focus, prevTargets = applied?.targets ?? [:]; applied = (targets, focus)
        let leaving = overlays.keys.filter { targets[$0] == nil }, entering = targets.keys.filter { overlays[$0] == nil }
        let enteringSet = Set(entering), pairCount = min(leaving.count, entering.count)

        for i in 0..<pairCount {
            if let o = overlays.removeValue(forKey: leaving[i]), let f = targets[entering[i]] { activate(o, for: entering[i], frame: f, animated: animated) }
        }
        for oldID in leaving.dropFirst(pairCount) {
            guard let o = overlays.removeValue(forKey: oldID) else { continue }
            let key = ObjectIdentifier(o), gen = bumpGeneration(for: o); animatingIn.remove(key)
            if animated {
                fadingOut[key] = o
                fade(o, to: 0) { [weak self, weak o] in
                    guard let self, let o, self.generations[key] == gen else { return }
                    self.fadingOut.removeValue(forKey: key); o.orderOut(nil); self.returnToPool(o)
                }
            } else { setAlphaImmediately(o, to: 0); o.orderOut(nil); returnToPool(o) }
        }
        for (id, frame) in targets where !enteringSet.contains(id) {
            guard let o = overlays[id] else { continue }
            if applyFrame(frame, to: o) || focusChanged || prevTargets[id] == nil { o.order(.above, relativeTo: Int(id.rawValue)) }
            if !animatingIn.contains(ObjectIdentifier(o)), o.alphaValue != amount { setAlphaImmediately(o, to: amount) }
        }
        for newID in entering.dropFirst(pairCount) {
            guard let f = targets[newID] else { continue }
            activate(idlePool.popLast() ?? fadingOut.first.map { fadingOut.removeValue(forKey: $0.key)! } ?? makeOverlay(),
                     for: newID, frame: f, animated: animated)
        }
    }

    func invalidate() { applied = nil }
    func removeAll() {
        for o in Array(overlays.values) + Array(fadingOut.values) { _ = bumpGeneration(for: o); setAlphaImmediately(o, to: 0); o.orderOut(nil) }
        for o in idlePool { _ = bumpGeneration(for: o); o.orderOut(nil) }
        overlays.removeAll(); fadingOut.removeAll(); idlePool.removeAll(); animatingIn.removeAll(); generations.removeAll(); applied = nil
    }

    private func activate(_ o: NSWindow, for id: WindowID, frame: CGRect, animated: Bool) {
        let key = ObjectIdentifier(o); _ = bumpGeneration(for: o); setAlphaImmediately(o, to: 0)
        overlays[id] = o; _ = applyFrame(frame, to: o); o.order(.above, relativeTo: Int(id.rawValue))
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { animatingIn.remove(key); setAlphaImmediately(o, to: amount); return }
        let gen = generations[key] ?? bumpGeneration(for: o); animatingIn.insert(key)
        fade(o, to: amount) { [weak self] in if let self, self.generations[key] == gen { self.animatingIn.remove(key) } }
    }

    private func returnToPool(_ o: NSWindow) { if idlePool.count < Self.maxPoolSize { idlePool.append(o) } else { generations[ObjectIdentifier(o)] = nil } }
    private func flushFadingOut() {
        for (_, o) in fadingOut { _ = bumpGeneration(for: o); setAlphaImmediately(o, to: 0); o.orderOut(nil); returnToPool(o) }; fadingOut.removeAll()
    }
    private func applyFrame(_ frame: CGRect, to o: NSWindow) -> Bool {
        let target = ScreenSpace.toCocoa(frame), changed = o.frame != target; if changed { o.setFrame(target, display: false) }
        let r = min(Self.maxCornerRadius, min(target.width, target.height) / 2); if let l = o.contentView?.layer, l.cornerRadius != r { l.cornerRadius = r }
        return changed
    }
    private func setAlphaImmediately(_ o: NSWindow, to alpha: CGFloat) {
        let key = ObjectIdentifier(o)
        if animatingIn.remove(key) != nil || fadingOut[key] != nil { NSAnimationContext.runAnimationGroup { $0.duration = 0; o.animator().alphaValue = alpha } }
        o.alphaValue = alpha
    }
    private func bumpGeneration(for o: NSWindow) -> UInt64 { nextGeneration &+= 1; generations[ObjectIdentifier(o)] = nextGeneration; return nextGeneration }

    private func fade(_ o: NSWindow, to alpha: CGFloat, completion: (@Sendable @MainActor () -> Void)? = nil) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0 : Self.fadeDuration; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut); o.animator().alphaValue = alpha
        } completionHandler: { MainActor.assumeIsolated { completion?() } }
    }

    private func makeOverlay() -> NSWindow {
        createdOverlayCount += 1
        let o = DimOverlayWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        o.isOpaque = false; o.backgroundColor = .clear; o.hasShadow = false; o.ignoresMouseEvents = true
        o.hidesOnDeactivate = false; o.isMovable = false; o.level = .normal
        o.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone, .moveToActiveSpace]; o.isReleasedWhenClosed = false; o.animationBehavior = .none
        let v = DimOverlayView(); v.wantsLayer = true; v.updateFill()
        v.layer?.cornerRadius = Self.maxCornerRadius; v.layer?.cornerCurve = .continuous; o.contentView = v; return o
    }
}

private final class DimOverlayView: NSView {
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateFill() }
    func updateFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.black : NSColor.systemGray).cgColor
        }
    }
}
private final class DimOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
