import AppKit
import QuartzCore
import WorkspaceCore

private final class DemoWallpaperLayer: CALayer {
    private let imageLayer = CALayer()
    private let tintLayer = CAGradientLayer()
    private var image: CGImage?

    override init() {
        super.init()
        masksToBounds = true
        backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        addSublayer(imageLayer)
        tintLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        tintLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        tintLayer.locations = [0, 0.45, 1]
        addSublayer(tintLayer)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(image: CGImage?, tint: StageColor, size: CGSize) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(origin: .zero, size: size)
        let glowHeight = min(28, size.height)
        tintLayer.frame = CGRect(x: 0, y: size.height - glowHeight, width: size.width, height: glowHeight)
        tintLayer.colors = [
            tint.nsColor.withAlphaComponent(0.24).cgColor,
            tint.nsColor.withAlphaComponent(0.08).cgColor,
            tint.nsColor.withAlphaComponent(0).cgColor,
        ]
        if self.image !== image {
            self.image = image
            imageLayer.contents = image
        }
        CATransaction.commit()
    }
}

/// Composites synthetic window content over the glass in top-left coordinates.
private final class DemoWindowsLayer: CALayer {
    private var windowLayers: [WindowID: CALayer] = [:]
    private weak var demo: DemoContent?

    @MainActor
    init(demo: DemoContent) {
        self.demo = demo
        super.init()
        masksToBounds = true
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Slot rects are normalized to `area`, whose origin is measured from the top-left.
    @MainActor
    func update(slots: [SlotModel], area: CGRect, corner: CGFloat, scale: CGFloat, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        let ids = Set(slots.map(\.id))
        for (id, layer) in windowLayers where !ids.contains(id) {
            if let content = layer.sublayers?.first { demo?.detach(content, from: id) }
            layer.removeFromSuperlayer()
            windowLayers[id] = nil
        }
        for (z, slot) in slots.enumerated() {
            let r = slot.rect
            let frame = CGRect(x: area.minX + r.minX * area.width, y: area.minY + r.minY * area.height,
                               width: r.width * area.width, height: r.height * area.height)
            let layer = windowLayers[slot.id] ?? makeWindowLayer(slot.id)
            windowLayers[slot.id] = layer
            let fresh = layer.superlayer == nil
            if fresh {
                addSublayer(layer)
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
                content.contentsScale = scale
            }
            if fresh { CATransaction.commit() }
        }
        CATransaction.commit()
    }

    @MainActor
    private func makeWindowLayer(_ id: WindowID) -> CALayer {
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
        // Until its first frame is drawn.
        content.backgroundColor = NSColor(calibratedWhite: 0.94, alpha: 1).cgColor
        content.contentsGravity = .resizeAspectFill
        layer.addSublayer(content)
        let shade = CALayer()
        shade.backgroundColor = NSColor.black.cgColor
        shade.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        shade.cornerCurve = .continuous
        shade.masksToBounds = true
        shade.actions = SpringAction.frameActions
        layer.addSublayer(shade)
        demo?.attach(content, to: id)
        return layer
    }
}

private final class DemoDesktopView: NSView {
    override var isFlipped: Bool { true }
}

/// `--demo`: a simulated desktop above the real windows showing the active workspace, so every
/// layout, the overview and the deck can be tried without permissions.
@MainActor
final class DemoDesktop {
    var onSelect: (WindowID) -> Void = { _ in }
    private let window: OverlayPanel
    private let wallpaperLayer = DemoWallpaperLayer()
    private let windowsLayer: DemoWindowsLayer
    private let glass: WorkspaceGlassView
    private var slots: [SlotModel] = []
    private var area = CGRect.zero

    init(demo: DemoContent, appearance: StageAppearance) {
        windowsLayer = DemoWindowsLayer(demo: demo)
        glass = WorkspaceGlassView(appearance: appearance, blendingMode: .withinWindow)
        window = OverlayPanel(level: StageLevel.demoDesktop)
        window.isOpaque = true

        let view = DemoDesktopView(frame: .zero)
        view.wantsLayer = true
        let wallpaperView = FlippedLayerView(root: wallpaperLayer)
        let windowsView = FlippedLayerView(root: windowsLayer)
        for child in [wallpaperView, windowsView] {
            child.frame = view.bounds
            child.autoresizingMask = [.width, .height]
        }
        // The visual effect samples the wallpaper below it in this panel.
        view.addSubview(wallpaperView)
        view.addSubview(glass)
        view.addSubview(windowsView)
        window.contentView = view
        view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(pickPane(_:))))
    }

    @objc private func pickPane(_ gesture: NSClickGestureRecognizer) {
        guard let view = window.contentView, area.width > 0, area.height > 0 else { return }
        let click = gesture.location(in: view)
        let point = CGPoint(x: (click.x - area.minX) / area.width, y: (click.y - area.minY) / area.height)
        if let pane = slots.last(where: { $0.rect.contains(point) }) { onSelect(pane.id) }
    }

    func show(slots: [SlotModel], screen: CGRect, area: CGRect, glassFrame: CGRect, wallpaper: CGImage?, tint: StageColor, corner: CGFloat, animated: Bool) {
        let target = ScreenSpace.toCocoa(screen)
        if window.frame != target { window.setFrame(target, display: false) }
        self.slots = slots
        self.area = area.offsetBy(dx: -screen.minX, dy: -screen.minY)
        wallpaperLayer.update(image: wallpaper, tint: tint, size: screen.size)
        glass.update(frame: glassFrame.offsetBy(dx: -screen.minX, dy: -screen.minY), color: tint)
        windowsLayer.update(slots: slots, area: self.area, corner: corner,
                            scale: window.screen?.backingScaleFactor ?? 2, animated: animated)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func updateAppearance() { glass.updateAppearance() }

    var windowNumber: Int { window.windowNumber }

    func close() {
        window.orderOut(nil)
    }
}
