import AppKit
import QuartzCore
import WorkspaceCore

private final class DemoWallpaperLayer: CALayer {
    private let imageLayer = CALayer(), tintLayer = CAGradientLayer(); private var image: CGImage?
    override init() {
        super.init(); masksToBounds = true; backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        imageLayer.contentsGravity = .resizeAspectFill; imageLayer.masksToBounds = true; addSublayer(imageLayer)
        tintLayer.startPoint = CGPoint(x: 0.5, y: 1); tintLayer.endPoint = CGPoint(x: 0.5, y: 0)
        tintLayer.locations = [0, 0.45, 1]; addSublayer(tintLayer)
    }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(image: CGImage?, tint: StageColor, size: CGSize) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(origin: .zero, size: size)
        let glowH = min(28, size.height); tintLayer.frame = CGRect(x: 0, y: size.height - glowH, width: size.width, height: glowH)
        tintLayer.colors = [tint.nsColor.withAlphaComponent(0.24).cgColor, tint.nsColor.withAlphaComponent(0.08).cgColor, tint.nsColor.withAlphaComponent(0).cgColor]
        if self.image !== image { self.image = image; imageLayer.contents = image }
        CATransaction.commit()
    }
    func setGlowVisible(_ visible: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tintLayer.isHidden = !visible
        CATransaction.commit()
    }
}

private final class DemoWindowsLayer: CALayer {
    private var windowLayers: [WindowID: CALayer] = [:]; private weak var demo: DemoContent?
    @MainActor init(demo: DemoContent) { self.demo = demo; super.init(); masksToBounds = true }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @MainActor func update(slots: [SlotModel], area: CGRect, corner: CGFloat, scale: CGFloat, animated: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(!animated); let ids = Set(slots.map(\.id))
        for (id, layer) in windowLayers where !ids.contains(id) {
            if let c = layer.sublayers?.first { demo?.detach(c, from: id) }; layer.removeFromSuperlayer(); windowLayers[id] = nil
        }
        for (z, slot) in slots.enumerated() {
            let r = slot.rect, f = CGRect(x: area.minX + r.minX * area.width, y: area.minY + r.minY * area.height, width: r.width * area.width, height: r.height * area.height)
            let layer = windowLayers[slot.id] ?? makeWindowLayer(slot.id); windowLayers[slot.id] = layer
            let fresh = layer.superlayer == nil
            if fresh { addSublayer(layer); CATransaction.begin(); CATransaction.setDisableActions(true) }
            layer.bounds = CGRect(origin: .zero, size: f.size); layer.position = CGPoint(x: f.midX, y: f.midY); layer.zPosition = CGFloat(z)
            layer.shadowPath = CGPath(roundedRect: layer.bounds, cornerWidth: corner, cornerHeight: corner, transform: nil)
            if let s = layer.sublayers?.dropFirst().first { s.frame = layer.bounds; s.cornerRadius = corner; s.opacity = slot.shade; s.borderWidth = slot.shade > 0 ? 1 : 0 }
            if let c = layer.sublayers?.first { c.frame = layer.bounds; c.cornerRadius = corner; c.contentsScale = scale }
            if fresh { CATransaction.commit() }
        }
        CATransaction.commit()
    }

    @MainActor private func makeWindowLayer(_ id: WindowID) -> CALayer {
        let l = CALayer(); l.actions = SpringAction.frameActions; l.shadowColor = NSColor.black.cgColor
        l.shadowOpacity = 0.35; l.shadowRadius = 18; l.shadowOffset = CGSize(width: 0, height: 8)
        let c = CALayer(); c.actions = SpringAction.frameActions.merging(["contents": NSNull()]) { $1 }
        c.masksToBounds = true; c.cornerCurve = .continuous; c.backgroundColor = NSColor(calibratedWhite: 0.94, alpha: 1).cgColor; c.contentsGravity = .resizeAspectFill
        l.addSublayer(c)
        let s = CALayer(); s.backgroundColor = NSColor.black.cgColor; s.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        s.cornerCurve = .continuous; s.masksToBounds = true; s.actions = SpringAction.frameActions; l.addSublayer(s)
        demo?.attach(c, to: id); return l
    }
}

private final class DemoDesktopView: NSView { override var isFlipped: Bool { true } }

@MainActor final class DemoDesktop {
    var onSelect: (WindowID) -> Void = { _ in }
    private let wallpaperWindow: OverlayPanel, window: OverlayPanel, wallpaperLayer = DemoWallpaperLayer(), windowsLayer: DemoWindowsLayer, glass: WorkspaceGlassView, focusContainer: TileFocusContainerView, appearance: StageAppearance
    private var slots: [SlotModel] = [], area = CGRect.zero, lastScreen = CGRect.zero, lastTint = StageColor.palette[0], lastWorkspace: WorkspaceID?
    var focusContainerFrame: CGRect? { focusContainer.isHidden ? nil : focusContainer.targetFrame }
    var focusContainerViewFrame: CGRect? { focusContainer.isHidden ? nil : focusContainer.frame }

    init(demo: DemoContent, appearance: StageAppearance) {
        self.appearance = appearance; windowsLayer = DemoWindowsLayer(demo: demo); glass = WorkspaceGlassView(appearance: appearance); focusContainer = TileFocusContainerView(appearance: appearance)
        wallpaperWindow = OverlayPanel(level: NSWindow.Level(rawValue: StageLevel.demoDesktop.rawValue - 1), interactive: false)
        wallpaperWindow.isOpaque = true
        let wp = FlippedLayerView(root: wallpaperLayer)
        wp.autoresizingMask = [.width, .height]
        wallpaperWindow.contentView = wp

        window = OverlayPanel(level: StageLevel.demoDesktop)
        let view = DemoDesktopView(frame: .zero); view.wantsLayer = true
        let wins = FlippedLayerView(root: windowsLayer)
        wins.frame = view.bounds; wins.autoresizingMask = [.width, .height]
        view.addSubview(glass); view.addSubview(focusContainer); view.addSubview(wins); window.contentView = view
        view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(pickPane(_:))))
    }

    @objc private func pickPane(_ g: NSClickGestureRecognizer) {
        guard let v = window.contentView, area.width > 0, area.height > 0 else { return }
        let c = g.location(in: v), pt = CGPoint(x: (c.x - area.minX) / area.width, y: (c.y - area.minY) / area.height)
        if let pane = slots.last(where: { $0.rect.contains(pt) }) { onSelect(pane.id) }
    }

    func show(slots: [SlotModel], screen: CGRect, area: CGRect, glassFrame: CGRect, wallpaper: CGImage?, tint: StageColor, corner: CGFloat, animated: Bool, workspace: WorkspaceID? = nil, focusFrame: CGRect? = nil) {
        let target = ScreenSpace.toCocoa(screen)
        if wallpaperWindow.frame != target { wallpaperWindow.setFrame(target, display: false) }
        if window.frame != target { window.setFrame(target, display: false) }
        let workspaceChanged = lastWorkspace != nil && workspace != nil && lastWorkspace != workspace
        self.slots = slots; self.area = area.offsetBy(dx: -screen.minX, dy: -screen.minY); lastScreen = screen; lastTint = tint; lastWorkspace = workspace
        wallpaperLayer.update(image: wallpaper, tint: tint, size: screen.size)
        wallpaperLayer.setGlowVisible(!appearance.container.isTransparent)
        glass.update(frame: glassFrame.offsetBy(dx: -screen.minX, dy: -screen.minY), color: tint)
        focusContainer.update(frame: focusFrame?.offsetBy(dx: -screen.minX, dy: -screen.minY), color: tint, animated: animated && !workspaceChanged)
        windowsLayer.update(slots: slots, area: self.area, corner: corner, scale: window.screen?.backingScaleFactor ?? 2, animated: animated)
        if !wallpaperWindow.isVisible { wallpaperWindow.orderFrontRegardless() }
        if !window.isVisible { window.orderFrontRegardless() }
        window.order(.above, relativeTo: wallpaperWindow.windowNumber)
    }

    func updateFocus(frame: CGRect?, tint: StageColor, animated: Bool) {
        lastTint = tint
        focusContainer.update(frame: frame?.offsetBy(dx: -lastScreen.minX, dy: -lastScreen.minY), color: tint, animated: animated)
    }

    func updateAppearance() { glass.updateAppearance(); focusContainer.updateAppearance(); wallpaperLayer.setGlowVisible(!appearance.container.isTransparent) }
    var windowNumber: Int { window.windowNumber }
    func close() { lastWorkspace = nil; focusContainer.update(frame: nil, color: lastTint, animated: false); window.orderOut(nil); wallpaperWindow.orderOut(nil) }
}
