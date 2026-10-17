import AppKit
import QuartzCore
import WorkspaceCore

/// A whole desktop drawn from previews: the wallpaper across the screen and each window's latest
/// frame at its place. Stands in for a workspace that is not on screen yet, behind the switch
/// curtain and as the `--demo` desktop.
final class DesktopComposite: CALayer {
    private let wallpaperLayer = CALayer()
    private let windowsLayer = CALayer()
    private var windowLayers: [WindowID: CALayer] = [:]
    private weak var hub: PreviewHub?
    private var wallpaper: CGImage?

    /// Lives in a flipped root layer, so its coordinates have a top-left origin like AX.
    @MainActor
    init(hub: PreviewHub) {
        self.hub = hub
        super.init()
        masksToBounds = true
        backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        wallpaperLayer.contentsGravity = .resizeAspectFill
        wallpaperLayer.masksToBounds = true
        addSublayer(wallpaperLayer)
        addSublayer(windowsLayer)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `area` is where the window area lies within the layer, top-left origin; slot rects are
    /// normalized to it. `corner` is the window corner radius in points.
    @MainActor
    func update(slots: [SlotModel], area: CGRect, wallpaper: CGImage?, icon: (pid_t) -> CGImage?, corner: CGFloat,
                scale: CGFloat, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wallpaperLayer.frame = bounds
        if self.wallpaper !== wallpaper {
            self.wallpaper = wallpaper
            wallpaperLayer.contents = wallpaper
        }
        windowsLayer.frame = bounds
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        let ids = Set(slots.map(\.id))
        for (id, layer) in windowLayers where !ids.contains(id) {
            if let content = layer.sublayers?.first { hub?.detach(content, from: id) }
            layer.removeFromSuperlayer()
            windowLayers[id] = nil
        }
        for (z, slot) in slots.enumerated() {
            let r = slot.rect
            let frame = CGRect(x: area.minX + r.minX * area.width, y: area.minY + r.minY * area.height,
                               width: r.width * area.width, height: r.height * area.height)
            let layer = windowLayers[slot.id] ?? makeWindowLayer(slot.id, scale: scale)
            windowLayers[slot.id] = layer
            let fresh = layer.superlayer == nil
            if fresh {
                windowsLayer.addSublayer(layer)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
            }
            layer.bounds = CGRect(origin: .zero, size: frame.size)
            layer.position = CGPoint(x: frame.midX, y: frame.midY)
            layer.zPosition = CGFloat(z)
            layer.shadowPath = CGPath(roundedRect: layer.bounds, cornerWidth: corner, cornerHeight: corner, transform: nil)
            if let shade = layer.sublayers?.dropFirst().first {
                shade.frame = layer.bounds
                shade.cornerRadius = corner
                shade.opacity = slot.shade
                shade.borderWidth = slot.shade > 0 ? 1 : 0
            }
            if let content = layer.sublayers?.first {
                content.frame = layer.bounds
                content.cornerRadius = corner
                let hasFrame = hub?.hasFrame(slot.id) ?? false
                content.backgroundColor = hasFrame ? nil : NSColor(calibratedWhite: 0.94, alpha: 1).cgColor
                if let iconLayer = layer.sublayers?.last, iconLayer !== content {
                    let side = min(min(frame.width, frame.height) * 0.3, 96)
                    iconLayer.frame = CGRect(x: (frame.width - side) / 2, y: (frame.height - side) / 2, width: side, height: side)
                    iconLayer.contents = hasFrame ? nil : icon(slot.pid)
                }
            }
            if fresh { CATransaction.commit() }
        }
        CATransaction.commit()
    }

    @MainActor
    func detachAll() {
        for (id, layer) in windowLayers {
            if let content = layer.sublayers?.first { hub?.detach(content, from: id) }
            layer.removeFromSuperlayer()
        }
        windowLayers.removeAll()
    }

    @MainActor
    private func makeWindowLayer(_ id: WindowID, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.actions = SpringAction.frameActions
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 8)
        let content = CALayer()
        content.actions = SpringAction.frameActions.merging(["contents": NSNull()]) { $1 }
        content.masksToBounds = true
        content.cornerCurve = .continuous
        // A frame captured at another size than the window has now is cropped, never stretched.
        content.contentsGravity = .resizeAspectFill
        content.contentsScale = scale
        layer.addSublayer(content)
        let shade = CALayer()
        shade.backgroundColor = NSColor.black.cgColor
        shade.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        shade.cornerCurve = .continuous
        shade.masksToBounds = true
        shade.actions = SpringAction.frameActions
        layer.addSublayer(shade)
        let icon = CALayer()
        icon.contentsGravity = .resizeAspect
        icon.contentsScale = scale
        icon.actions = SpringAction.frameActions
        layer.addSublayer(icon)
        hub?.attach(content, to: id)
        return layer
    }
}

/// What the curtain shows of the workspace being left: an exact picture of the screen, or (in
/// `--demo`, or without one) the same composite the demo desktop draws.
enum CurtainSource {
    case image(CGImage)
    case composite([SlotModel])
}

/// Covers the screen while the windows of a switch are moved underneath it: the workspace being
/// left recedes towards one side and the new one slides in from the other, in workspace order,
/// drawn from its previews; then the curtain fades to show the real windows in place.
@MainActor
final class SwitchCurtain {
    private let window: NSWindow
    private let root = CALayer()
    private let hub: PreviewHub
    private var outgoing: CALayer?
    private var incoming: DesktopComposite?
    private var animationDone = false
    private var placementDone = false
    private var safety: DispatchWorkItem?
    private(set) var isRunning = false
    /// The workspace sliding in; a newer switch while running just redraws it.
    private(set) var target: WorkspaceID?

    init(hub: PreviewHub) {
        self.hub = hub
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = StageLevel.curtain
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let view = FlippedLayerView(root: root)
        window.contentView = view
    }

    var windowNumber: Int { window.windowNumber }

    struct Scene {
        var screen: CGRect
        var area: CGRect
        var wallpaper: CGImage?
        var icon: (pid_t) -> CGImage?
        var corner: CGFloat
    }

    /// Puts the picture of the screen up at once, before any window moves.
    func cover(with source: CurtainSource, scene: Scene) {
        finishNow()
        isRunning = true
        animationDone = false
        placementDone = false
        window.setFrame(ScreenSpace.toCocoa(scene.screen), display: false)
        let scale = window.screen?.backingScaleFactor ?? 2
        root.frame = CGRect(origin: .zero, size: scene.screen.size)
        let layer: CALayer
        switch source {
        case .image(let image):
            layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resize
        case .composite(let slots):
            let composite = DesktopComposite(hub: hub)
            composite.frame = root.bounds
            composite.update(slots: slots, area: local(scene.area, in: scene.screen), wallpaper: scene.wallpaper,
                             icon: scene.icon, corner: scene.corner, scale: scale, animated: false)
            layer = composite
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = root.bounds
        root.addSublayer(layer)
        CATransaction.commit()
        outgoing = layer
        window.alphaValue = 1
        window.orderFrontRegardless()
        window.displayIfNeeded()
        CATransaction.flush()
        // Never leave the screen covered, whatever happens to the placements.
        let work = DispatchWorkItem { [weak self] in self?.finishNow() }
        safety = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    /// Slides the covered workspace out and the new one in; `direction` is +1 when the new one
    /// comes after it.
    func slide(to slots: [SlotModel], workspace: WorkspaceID, direction: Int, scene: Scene) {
        guard isRunning, let outgoing else { return }
        target = workspace
        let scale = window.screen?.backingScaleFactor ?? 2
        let composite = DesktopComposite(hub: hub)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        composite.frame = root.bounds
        composite.update(slots: slots, area: local(scene.area, in: scene.screen), wallpaper: scene.wallpaper,
                         icon: scene.icon, corner: scene.corner, scale: scale, animated: false)
        root.addSublayer(composite)
        CATransaction.commit()
        incoming = composite

        let width = root.bounds.width
        let d = CGFloat(direction == 0 ? 1 : direction)
        let reduce = Motion.reduceMotion
        let duration = reduce ? 0.2 : Motion.glideDuration
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                self?.animationDone = true
                self?.finishIfReady()
            }
        }
        let away = reduce ? CATransform3DIdentity
            : CATransform3DConcat(CATransform3DMakeScale(0.9, 0.9, 1), CATransform3DMakeTranslation(-d * width * 0.26, 0, 0))
        let from = reduce ? CATransform3DIdentity
            : CATransform3DConcat(CATransform3DMakeScale(0.97, 0.97, 1), CATransform3DMakeTranslation(d * width * 0.58, 0, 0))
        animate(outgoing, "transform", from: CATransform3DIdentity, to: away, duration: duration, timing: Motion.glideTiming)
        animate(outgoing, "opacity", from: 1, to: 0, duration: reduce ? duration : 0.45, timing: CAMediaTimingFunction(name: .easeOut))
        animate(composite, "transform", from: from, to: CATransform3DIdentity, duration: duration, timing: Motion.glideTiming)
        animate(composite, "opacity", from: 0, to: 1, duration: reduce ? duration : 0.42, timing: CAMediaTimingFunction(name: .easeOut))
        CATransaction.commit()
    }

    /// A newer switch arrived while sliding: the incoming desktop becomes that workspace.
    func retarget(to slots: [SlotModel], workspace: WorkspaceID, scene: Scene) {
        guard isRunning, let incoming else { return }
        target = workspace
        placementDone = false
        incoming.update(slots: slots, area: local(scene.area, in: scene.screen), wallpaper: scene.wallpaper, icon: scene.icon,
                        corner: scene.corner, scale: window.screen?.backingScaleFactor ?? 2, animated: true)
    }

    /// The real windows are in place.
    func placementsFinished() {
        placementDone = true
        finishIfReady()
    }

    private func finishIfReady() {
        guard isRunning, animationDone, placementDone else { return }
        isRunning = false
        safety?.cancel()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            window.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { [weak self] in self?.clear() }
        }
    }

    private func finishNow() {
        safety?.cancel()
        isRunning = false
        clear()
    }

    private func clear() {
        guard !isRunning else { return }
        window.orderOut(nil)
        (outgoing as? DesktopComposite)?.detachAll()
        incoming?.detachAll()
        outgoing?.removeFromSuperlayer()
        incoming?.removeFromSuperlayer()
        outgoing = nil
        incoming = nil
        target = nil
    }

    private func animate(_ layer: CALayer, _ key: String, from: Any, to: Any, duration: CFTimeInterval, timing: CAMediaTimingFunction) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        layer.setValue(to, forKeyPath: key)
        layer.add(animation, forKey: key)
    }

    private func local(_ rect: CGRect, in screen: CGRect) -> CGRect {
        rect.offsetBy(dx: -screen.minX, dy: -screen.minY)
    }
}

/// `--demo`: a simulated desktop above the real windows showing the active workspace, so every
/// layout, the overview, the deck and the switch curtain can be tried without permissions.
@MainActor
final class DemoDesktop {
    private let window: NSWindow
    private let composite: DesktopComposite

    init(hub: PreviewHub) {
        composite = DesktopComposite(hub: hub)
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = StageLevel.demoDesktop
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let root = CALayer()
        root.addSublayer(composite)
        let view = FlippedLayerView(root: root)
        window.contentView = view
    }

    func show(slots: [SlotModel], screen: CGRect, area: CGRect, wallpaper: CGImage?, icon: (pid_t) -> CGImage?,
              corner: CGFloat, animated: Bool) {
        let target = ScreenSpace.toCocoa(screen)
        if window.frame != target { window.setFrame(target, display: false) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        composite.frame = CGRect(origin: .zero, size: screen.size)
        CATransaction.commit()
        composite.update(slots: slots, area: area.offsetBy(dx: -screen.minX, dy: -screen.minY), wallpaper: wallpaper,
                         icon: icon, corner: corner, scale: window.screen?.backingScaleFactor ?? 2, animated: animated)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    var windowNumber: Int { window.windowNumber }

    func close() {
        window.orderOut(nil)
    }
}
