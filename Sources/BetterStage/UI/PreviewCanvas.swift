import AppKit
import QuartzCore
import SwiftUI
import WorkspaceCore

/// Composes a workspace preview from per-window layers placed at their logical frames, so
/// parked windows are drawn where they belong rather than where they are stored.
struct PreviewCanvas: NSViewRepresentable {
    let slots: [SlotModel]
    let hub: PreviewHub
    let wallpaper: CGImage?
    let icon: (pid_t) -> CGImage?

    func makeNSView(context: Context) -> PreviewCanvasView {
        PreviewCanvasView(hub: hub)
    }

    func updateNSView(_ view: PreviewCanvasView, context: Context) {
        view.setWallpaper(wallpaper)
        view.update(slots: slots, icon: icon, animated: !context.transaction.disablesAnimations)
    }

    static func dismantleNSView(_ view: PreviewCanvasView, coordinator: ()) {
        view.detachAll()
    }
}

final class PreviewCanvasView: NSView {
    private let hub: PreviewHub
    private let backdrop = CALayer()
    private let shade = CAGradientLayer()
    private var slotLayers: [WindowID: SlotLayer] = [:]
    private var slots: [SlotModel] = []
    private var icon: (pid_t) -> CGImage? = { _ in nil }
    private var wallpaper: CGImage?

    /// Ease-out with a soft landing; matches the strip's SwiftUI spring closely enough.
    static let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)

    init(hub: PreviewHub) {
        self.hub = hub
        super.init(frame: .zero)
        let root = CALayer()
        root.isGeometryFlipped = true
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        backdrop.contentsGravity = .resizeAspectFill
        backdrop.masksToBounds = true
        backdrop.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.25).cgColor
        root.addSublayer(backdrop)

        // Gentle vignette so light windows keep their edges on light wallpapers.
        shade.colors = [NSColor.black.withAlphaComponent(0.0).cgColor, NSColor.black.withAlphaComponent(0.18).cgColor]
        shade.locations = [0.55, 1]
        root.addSublayer(shade)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        shade.frame = bounds
        for slot in slots { slotLayers[slot.id]?.place(in: frame(for: slot)) }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        slotLayers.values.forEach { $0.setContentsScale(scale) }
    }

    func setWallpaper(_ image: CGImage?) {
        guard wallpaper !== image else { return }
        wallpaper = image
        backdrop.contents = image
    }

    func update(slots newSlots: [SlotModel], icon: @escaping (pid_t) -> CGImage?, animated: Bool) {
        self.icon = icon
        let oldIDs = Set(slots.map(\.id))
        let newIDs = Set(newSlots.map(\.id))
        let scale = window?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.32 : 0)
        CATransaction.setAnimationTimingFunction(Self.timing)
        CATransaction.setDisableActions(!animated)

        var removed: [SlotLayer] = []
        for id in oldIDs.subtracting(newIDs) {
            guard let layer = slotLayers.removeValue(forKey: id) else { continue }
            hub.detach(layer.content, from: id)
            removed.append(layer)
            layer.opacity = 0
            layer.transform = CATransform3DMakeScale(0.9, 0.9, 1)
        }
        if !removed.isEmpty {
            CATransaction.setCompletionBlock { removed.forEach { $0.removeFromSuperlayer() } }
        }

        for (z, slot) in newSlots.enumerated() {
            let target = frame(for: slot)
            let layer: SlotLayer
            if let existing = slotLayers[slot.id] {
                layer = existing
                layer.place(in: target)
            } else {
                layer = SlotLayer()
                layer.setContentsScale(scale)
                slotLayers[slot.id] = layer
                self.layer?.insertSublayer(layer, below: shade)
                hub.attach(layer.content, to: slot.id)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.place(in: target)
                if animated {
                    layer.opacity = 0
                    layer.transform = CATransform3DMakeScale(0.92, 0.92, 1)
                }
                CATransaction.commit()
                layer.opacity = 1
                layer.transform = CATransform3DIdentity
            }
            if layer.zPosition != CGFloat(z) { layer.zPosition = CGFloat(z) }
            layer.show(status: slot.status, hasFrame: hub.hasFrame(slot.id), icon: icon(slot.pid))
        }
        CATransaction.commit()
        slots = newSlots
    }

    func detachAll() {
        for (id, layer) in slotLayers { hub.detach(layer.content, from: id) }
    }

    /// Slot rects use a top-left origin; the view's layer has its origin at the bottom left.
    private func frame(for slot: SlotModel) -> CGRect {
        let r = slot.rect
        return CGRect(x: r.minX * bounds.width, y: (1 - r.maxY) * bounds.height,
                      width: max(r.width * bounds.width, 4), height: max(r.height * bounds.height, 4)).integral
    }
}

/// One window inside a preview: live content, a fallback app icon and a status badge.
private final class SlotLayer: CALayer {
    let content = CALayer()
    private let iconLayer = CALayer()
    private let badge = CATextLayer()
    /// Last applied inputs; unchanged ones are skipped so refreshes create no needless animations.
    private var placedRect: CGRect?
    private var shown: (status: CaptureStatus, hasFrame: Bool, icon: CGImage?)?

    override init() {
        super.init()
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.28
        shadowRadius = 2.5
        shadowOffset = CGSize(width: 0, height: 1)

        content.cornerRadius = 3
        content.cornerCurve = .continuous
        content.masksToBounds = true
        content.contentsGravity = .resize
        // Frames are captured at the slot's pixel size, so mipmaps would only cost GPU time per frame.
        content.minificationFilter = .linear
        // Live frames replace `contents` many times a second; never animate that.
        content.actions = ["contents": NSNull()]
        content.backgroundColor = NSColor(calibratedWhite: 0.92, alpha: 0.9).cgColor
        addSublayer(content)

        iconLayer.contentsGravity = .resizeAspect
        addSublayer(iconLayer)

        badge.fontSize = 8
        badge.font = NSFont.systemFont(ofSize: 8, weight: .semibold)
        badge.alignmentMode = .center
        badge.foregroundColor = NSColor.white.cgColor
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        badge.cornerRadius = 5
        badge.isHidden = true
        addSublayer(badge)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setContentsScale(_ scale: CGFloat) {
        contentsScale = scale
        iconLayer.contentsScale = scale
        badge.contentsScale = scale
    }

    func place(in rect: CGRect) {
        guard rect != placedRect else { return }
        placedRect = rect
        // Animate bounds/position rather than frame so the implicit transaction animates them.
        bounds = CGRect(origin: .zero, size: rect.size)
        position = CGPoint(x: rect.midX, y: rect.midY)
        content.frame = bounds
        shadowPath = CGPath(roundedRect: bounds, cornerWidth: 3, cornerHeight: 3, transform: nil)
        let side = min(min(rect.width, rect.height) * 0.42, 30)
        iconLayer.frame = CGRect(x: (rect.width - side) / 2, y: (rect.height - side) / 2, width: side, height: side)
        let badgeWidth = min(rect.width - 6, 52)
        badge.frame = CGRect(x: (rect.width - badgeWidth) / 2, y: rect.height - 16, width: badgeWidth, height: 12)
        badge.isHidden = badge.string == nil || rect.width < 44 || rect.height < 30
    }

    func show(status: CaptureStatus, hasFrame: Bool, icon: CGImage?) {
        if let shown, shown.status == status, shown.hasFrame == hasFrame, shown.icon === icon { return }
        shown = (status, hasFrame, icon)
        var text: String?
        var contentOpacity: Float = 1
        switch status {
        case .live, .pending, .unavailable:
            // Without live capture the last frame stands in as is; only a window never captured shows its icon.
            break
        case .minimized:
            text = tr("Minimized", "已最小化")
            contentOpacity = 0.45
        }
        let showIcon = !hasFrame || status == .minimized
        iconLayer.contents = showIcon ? icon : nil
        iconLayer.isHidden = !showIcon
        content.opacity = hasFrame ? contentOpacity : 1
        badge.string = text
        badge.isHidden = text == nil || bounds.width < 44 || bounds.height < 30
    }
}
