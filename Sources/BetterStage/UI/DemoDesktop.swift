import AppKit
import QuartzCore
import WorkspaceCore

/// A whole desktop drawn from previews: the wallpaper across the screen and each window's latest
/// frame at its place: the `--demo` desktop.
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

/// `--demo`: a simulated desktop above the real windows showing the active workspace, so every
/// layout, the overview and the deck can be tried without permissions.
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
