import AppKit
import Observation
import QuartzCore
import SwiftUI
import WorkspaceCore

// MARK: Toast

@MainActor
@Observable
final class ToastModel {
    var text = ""
    var symbol: String?
    var visible = false
}

private struct ToastView: View {
    let toast: ToastModel

    var body: some View {
        HStack(spacing: 8) {
            if let symbol = toast.symbol {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            }
            Text(toast.text).font(.system(size: 13, weight: .medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .stageSurface(.toast)
        .opacity(toast.visible ? 1 : 0)
        .offset(y: toast.visible ? 0 : 10)
        .scaleEffect(toast.visible ? 1 : 0.96)
        .animation(Motion.animation(Motion.drop), value: toast.visible)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 6)
    }
}

/// A short note at the top of the screen confirming what just happened.
@MainActor
final class ToastController {
    private let toast = ToastModel()
    private let panel = OverlayPanel(level: StageLevel.toast, interactive: false)
    private var hideWork: DispatchWorkItem?

    init(appearance: StageAppearance? = nil) {
        let host = NSHostingView(rootView: ToastView(toast: toast).environment(appearance ?? .shared))
        host.sizingOptions = []
        panel.contentView = host
    }

    var windowNumber: Int { panel.windowNumber }
    var frame: CGRect { panel.frame }

    /// Shown above `bottom`, the lower edge of the visible frame in AX coordinates, clear of the
    /// shelf and of whatever the user looks at near the top.
    func show(_ text: String, symbol: String? = nil, centeredOn x: CGFloat, bottom: CGFloat, duration: TimeInterval = 1.9) {
        hideWork?.cancel()
        panel.place(CGRect(x: x - 360, y: bottom - 96, width: 720, height: 64))
        let replacing = toast.visible
        toast.text = text
        toast.symbol = symbol
        if !replacing {
            panel.orderFrontRegardless()
            toast.visible = true
        }
        let work = DispatchWorkItem { [weak self] in
            self?.toast.visible = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                if self?.toast.visible == false { self?.panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

// MARK: Drop zones

@MainActor
@Observable
final class DropZonesModel {
    var zone: DropZone = .swap
    /// Tiles split cells; a deck can only swap.
    var allowsSides = true
}

private struct DropZonesView: View {
    let model: DropZonesModel
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            ZStack(alignment: .topLeading) {
                if case .dock(let side) = model.zone {
                    zone(model.zone, Self.dockTitle(side), CGRect(x: 0, y: 0, width: w, height: h))
                } else if model.allowsSides {
                    zone(.side(.left), tr("Left", "左侧"), CGRect(x: 0, y: h * 0.22, width: w * 0.22, height: h * 0.56))
                    zone(.side(.right), tr("Right", "右侧"), CGRect(x: w * 0.78, y: h * 0.22, width: w * 0.22, height: h * 0.56))
                    zone(.side(.up), tr("Top", "上方"), CGRect(x: w * 0.25, y: 0, width: w * 0.5, height: h * 0.22))
                    zone(.side(.down), tr("Bottom", "下方"), CGRect(x: w * 0.25, y: h * 0.78, width: w * 0.5, height: h * 0.22))
                    zone(.swap, tr("Swap", "交换"), CGRect(x: w * 0.25, y: h * 0.25, width: w * 0.5, height: h * 0.5))
                } else {
                    zone(.swap, tr("Swap", "交换"), CGRect(x: w * 0.1, y: h * 0.1, width: w * 0.8, height: h * 0.8))
                }
            }
            .padding(8)
        }
        .animation(Motion.hover, value: model.zone)
    }

    private static func dockTitle(_ side: Direction) -> String {
        switch side {
        case .left: tr("Left column", "左侧整列")
        case .right: tr("Right column", "右侧整列")
        case .up: tr("Top row", "顶部整行")
        case .down: tr("Bottom row", "底部整行")
        }
    }

    private func zone(_ zone: DropZone, _ title: String, _ rect: CGRect) -> some View {
        let on = model.zone == zone
        let isDark = colorScheme == .dark
        let reduceTransparency = appearance.reduceTransparency || envReduceTransparency
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack {
            if !reduceTransparency && appearance.style == .glass {
                shape
                    .fill(.clear)
                    .glassEffect(on ? .regular.tint(.accentColor.opacity(0.45)) : .regular.tint(.accentColor.opacity(0.14)),
                                 in: .rect(cornerRadius: 14))
            } else {
                shape
                    .fill(Color.accentColor.opacity(on ? 0.54 : (reduceTransparency ? 0.24 : 0.16)))
                    .background {
                        if !reduceTransparency {
                            ClassicBackdropView(material: .popover, cornerRadius: 14, appearance: appearance.nsAppearance)
                        }
                    }
            }
            shape
                .strokeBorder(
                    on ? Color.white.opacity(0.95) : (isDark ? Color.white.opacity(0.65) : Color.accentColor.opacity(0.85)),
                    style: StrokeStyle(lineWidth: on ? 2 : 1.5, dash: on ? [] : [7, 5])
                )
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .opacity(on ? 1 : 0.88)
        }
        .shadow(color: .black.opacity(on ? 0.25 : 0), radius: 10)
        .frame(width: rect.width - 8, height: rect.height - 8)
        .offset(x: rect.minX + 4, y: rect.minY + 4)
    }
}

/// Five drop zones over the tiled window a dragged one is over: the sides split its cell, the
/// middle swaps. Along an edge of the window area, one zone where the window would land.
@MainActor
final class DropZonesController {
    private let model = DropZonesModel()
    private let panel = OverlayPanel(level: .floating, interactive: false)
    private var shown: CGRect?

    init(appearance: StageAppearance? = nil) {
        let host = NSHostingView(rootView: DropZonesView(model: model).environment(appearance ?? .shared))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// `frame` is the target window's cell in AX coordinates, or where a docked window would land.
    func show(over frame: CGRect, zone: DropZone, allowsSides: Bool) {
        if model.zone != zone { model.zone = zone }
        if model.allowsSides != allowsSides { model.allowsSides = allowsSides }
        guard shown != frame else { return }
        let first = shown == nil
        shown = frame
        panel.place(frame)
        if first {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            panel.fade(to: 1, duration: 0.15)
        }
    }

    func hide() {
        guard shown != nil else { return }
        shown = nil
        panel.fade(to: 0, duration: 0.12) { [weak self] in
            if self?.shown == nil { self?.panel.orderOut(nil) }
        }
    }
}

// MARK: Split handle

/// Sits in the gap between two tiled windows while the pointer is there: drag it to move the
/// split line, double-click it to make both sides equal.
@MainActor
final class SplitHandleController {
    private let panel = OverlayPanel(level: .floating)
    private let view = SplitHandleView()
    private(set) var split: BSPSplit?
    private var hideWork: DispatchWorkItem?

    var onDrag: (BSPSplit, CGPoint) -> Void = { _, _ in }
    var onDragEnded: () -> Void = {}
    var onDoubleClick: (BSPSplit) -> Void = { _ in }

    init() {
        panel.contentView = view
        view.onDrag = { [weak self] point in
            guard let self, let split = self.split else { return }
            self.onDrag(split, point)
        }
        view.onDragEnded = { [weak self] in self?.onDragEnded() }
        view.onDoubleClick = { [weak self] in
            guard let self, let split = self.split else { return }
            self.onDoubleClick(split)
        }
        view.onExit = { [weak self] in self?.hide(after: 0.25) }
    }

    var level: NSWindow.Level {
        get { panel.level }
        set { panel.level = newValue }
    }
    var isDragging: Bool { view.dragging }

    func updateAppearance() { view.updateAppearance() }

    /// Shows the handle on a split line (AX coordinates).
    func show(_ split: BSPSplit, accent: StageColor = StageColor.palette[0]) {
        hideWork?.cancel()
        hideWork = nil
        let previous = self.split
        self.split = split
        guard !view.dragging else { return }
        let d = split.divider
        let frame = split.axis == .horizontal
            ? CGRect(x: d.midX - 7, y: d.minY, width: 14, height: d.height)
            : CGRect(x: d.minX, y: d.midY - 7, width: d.width, height: 14)
        panel.place(frame)
        view.accent = accent
        view.axis = split.axis
        if previous == nil || !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            panel.fade(to: 1, duration: 0.15)
        }
    }

    /// Moves the handle along with a split line that is being dragged.
    func follow(_ split: BSPSplit) {
        self.split = split
        let d = split.divider
        panel.place(split.axis == .horizontal
                    ? CGRect(x: d.midX - 7, y: d.minY, width: 14, height: d.height)
                    : CGRect(x: d.minX, y: d.midY - 7, width: d.width, height: 14))
    }

    func hide(after delay: TimeInterval = 0) {
        guard !view.dragging else { return }
        if delay > 0, hideWork != nil { return }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.view.dragging, self.split != nil else { return }
            self.hideWork = nil
            self.split = nil
            self.panel.fade(to: 0, duration: 0.15) { [weak self] in
                if self?.split == nil { self?.panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

private final class SplitHandleView: NSView {
    var axis: SplitAxis = .horizontal { didSet { needsLayout = true; window?.invalidateCursorRects(for: self) } }
    var accent: StageColor = StageColor.palette[0] { didSet { if oldValue != accent { updateAppearance() } } }
    private let pill = CALayer()
    private(set) var dragging = false
    private var hovering = false
    var onDrag: (CGPoint) -> Void = { _ in }
    var onDragEnded: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    var onExit: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pill.shadowOffset = .zero
        pill.actions = [
            "bounds": SpringAction.pop,
            "backgroundColor": NSNull(),
            "position": NSNull(),
        ]
        updateAppearance()
        layer?.addSublayer(pill)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    func updateAppearance() {
        let app = StageAppearance.shared
        let isDark = app.effectiveIsDark
        let highContrast = app.increaseContrast
        if dragging {
            pill.backgroundColor = accent.cgColor
            pill.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.6 : 0.85).cgColor
            pill.borderWidth = 0.75
        } else {
            let whiteAlpha: CGFloat = highContrast ? 1.0 : (hovering ? 0.96 : 0.90)
            let darkAlpha: CGFloat = highContrast ? 0.96 : (hovering ? 0.92 : 0.82)
            pill.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(whiteAlpha).cgColor
                : NSColor(white: 0.16, alpha: darkAlpha).cgColor
            pill.borderColor = isDark ? (highContrast ? NSColor.black.withAlphaComponent(0.4).cgColor : nil)
                                      : NSColor.white.withAlphaComponent(highContrast ? 0.85 : 0.55).cgColor
            pill.borderWidth = isDark ? (highContrast ? 0.5 : 0) : 0.5
        }
        pill.shadowColor = dragging ? accent.cgColor : NSColor.black.cgColor
        pill.shadowOpacity = dragging ? 0.55 : (isDark ? 0.35 : 0.22)
        pill.shadowRadius = dragging ? 6 : 4
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pillBounds: CGRect {
        let long: CGFloat = dragging ? 64 : (hovering ? 52 : 44)
        let thick: CGFloat = dragging ? 6 : 5
        return axis == .horizontal ? CGRect(x: 0, y: 0, width: thick, height: long) : CGRect(x: 0, y: 0, width: long, height: thick)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let target = pillBounds
        pill.bounds = target
        pill.cornerRadius = target.width < target.height ? target.width / 2 : target.height / 2
        pill.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    private func animatePillState() {
        updateAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(Motion.reduceMotion)
        let target = pillBounds
        pill.bounds = target
        pill.cornerRadius = target.width < target.height ? target.width / 2 : target.height / 2
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func cursorUpdate(with event: NSEvent) {
        (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        animatePillState()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        animatePillState()
        if !dragging { onExit() }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick()
            return
        }
        dragging = true
        animatePillState()
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        onDrag(ScreenSpace.toAX(NSEvent.mouseLocation))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        animatePillState()
        onDragEnded()
    }
}

// MARK: Fly into a card

/// A window dropped on the shelf shrinks into its new workspace's card.
@MainActor
final class FlyController {
    private let panel = OverlayPanel(level: StageLevel.overlay, interactive: false)
    private let root = CALayer()
    private let appearance: StageAppearance

    init(appearance: StageAppearance? = nil) {
        self.appearance = appearance ?? .shared
        let view = FlippedLayerView(root: root)
        panel.contentView = view
    }

    var windowNumber: Int { panel.windowNumber }
    var frame: CGRect { panel.frame }

    /// All rectangles in AX coordinates.
    func fly(icon: CGImage?, from start: CGRect, to end: CGRect, screen: CGRect,
             accent: StageColor = StageColor.palette[0], completion: @escaping () -> Void) {
        panel.place(screen)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let layer = CALayer()
        let local = { (r: CGRect) in r.offsetBy(dx: -screen.minX, dy: -screen.minY) }
        let from = local(start), to = local(end)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = CGRect(origin: .zero, size: screen.size)
        layer.frame = from
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        let isDark = appearance.effectiveIsDark
        layer.backgroundColor = (isDark
                                 ? NSColor(calibratedWhite: 0.16, alpha: 0.94)
                                 : NSColor(calibratedWhite: 0.96, alpha: 0.94)).cgColor
        layer.borderColor = accent.nsColor.withAlphaComponent(appearance.increaseContrast ? 0.9 : 0.65).cgColor
        layer.borderWidth = appearance.increaseContrast ? 2 : 1.5
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = isDark ? 0.42 : 0.22
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)
        if let icon {
            let iconLayer = CALayer()
            iconLayer.contents = icon
            iconLayer.contentsGravity = .resizeAspect
            let side = min(from.width, from.height) * 0.3
            iconLayer.frame = CGRect(x: (from.width - side) / 2, y: (from.height - side) / 2, width: side, height: side)
            layer.addSublayer(iconLayer)
        }
        root.addSublayer(layer)
        CATransaction.commit()

        let duration = Motion.reduceMotion ? 0.15 : 0.42
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(Motion.glideTiming)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                layer.removeFromSuperlayer()
                if self?.root.sublayers?.isEmpty ?? true { self?.panel.orderOut(nil) }
                completion()
            }
        }
        layer.position = CGPoint(x: to.midX, y: to.midY)
        layer.bounds = CGRect(origin: .zero, size: to.size)
        layer.cornerRadius = 8
        layer.opacity = 0.15
        CATransaction.commit()
    }
}
