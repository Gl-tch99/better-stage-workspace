import AppKit
import Observation
import QuartzCore
import SwiftUI
import WorkspaceCore

@MainActor @Observable
final class ToastModel {
    var text = ""
    var symbol: String?
    var visible = false
}

struct ToastView: View {
    let toast: ToastModel
    var body: some View {
        HStack(spacing: 9) {
            if let symbol = toast.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor.opacity(0.16), in: Circle())
            }
            Text(toast.text).font(.system(size: 13, weight: .semibold))
        }.padding(.leading, toast.symbol == nil ? 16 : 10).padding(.trailing, 16).padding(.vertical, 8).stageSurface(.toast)
            .opacity(toast.visible ? 1 : 0).offset(y: toast.visible ? 0 : 10).scaleEffect(toast.visible ? 1 : 0.96)
            .animation(Motion.animation(Motion.drop), value: toast.visible).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 6)
    }
}

@MainActor
final class ToastController {
    private let toast = ToastModel(), panel = OverlayPanel(level: StageLevel.toast, interactive: false); private var hideWork: DispatchWorkItem?
    init(appearance: StageAppearance? = nil) { panel.host(ToastView(toast: toast), appearance: appearance, firstMouse: false) }
    var windowNumber: Int { panel.windowNumber }; var frame: CGRect { panel.frame }

    func show(_ text: String, symbol: String? = nil, centeredOn x: CGFloat, bottom: CGFloat, duration: TimeInterval = 1.9) {
        hideWork?.cancel(); panel.place(CGRect(x: x - 360, y: bottom - 96, width: 720, height: 64)); toast.text = text; toast.symbol = symbol
        if !toast.visible { panel.orderFrontRegardless(); toast.visible = true }
        let work = DispatchWorkItem { [weak self] in
            self?.toast.visible = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if self?.toast.visible == false { self?.panel.orderOut(nil) } }
        }
        hideWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

@MainActor @Observable
final class DropZonesModel {
    var zone: DropZone = .swap
    var allowsSides = true
}

struct DropZonesView: View {
    let model: DropZonesModel
    @Environment(StageAppearance.self) private var appearance; @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                if case .dock(let side) = model.zone {
                    zone(model.zone, Self.dockTitle(side), CGRect(x: 0, y: 0, width: w, height: h))
                } else if model.allowsSides {
                    zone(.side(.left), tr("Left", "左侧"), CGRect(x: 0, y: h * 0.22, width: w * 0.22, height: h * 0.56))
                    zone(.side(.right), tr("Right", "右侧"), CGRect(x: w * 0.78, y: h * 0.22, width: w * 0.22, height: h * 0.56))
                    zone(.side(.up), tr("Top", "上方"), CGRect(x: w * 0.25, y: 0, width: w * 0.5, height: h * 0.22))
                    zone(.side(.down), tr("Bottom", "下方"), CGRect(x: w * 0.25, y: h * 0.78, width: w * 0.5, height: h * 0.22))
                    zone(.swap, tr("Swap", "交换"), CGRect(x: w * 0.25, y: h * 0.25, width: w * 0.5, height: h * 0.5))
                } else { zone(.swap, tr("Swap", "交换"), CGRect(x: w * 0.1, y: h * 0.1, width: w * 0.8, height: h * 0.8)) }
            }.padding(8)
        }.animation(Motion.hover, value: model.zone)
    }

    private static func dockTitle(_ side: Direction) -> String {
        switch side { case .left: tr("Left column", "左侧整列"); case .right: tr("Right column", "右侧整列"); case .up: tr("Top row", "顶部整行"); case .down: tr("Bottom row", "底部整行") }
    }

    private static func zoneSymbol(_ zone: DropZone) -> String {
        switch zone {
        case .side(.left): "rectangle.lefthalf.filled"
        case .side(.right): "rectangle.righthalf.filled"
        case .side(.up): "rectangle.tophalf.filled"
        case .side(.down): "rectangle.bottomhalf.filled"
        case .swap: "arrow.left.arrow.right"
        case .dock(.left): "sidebar.left"
        case .dock(.right): "sidebar.right"
        case .dock(.up): "rectangle.topthird.inset.filled"
        case .dock(.down): "rectangle.bottomthird.inset.filled"
        }
    }

    private func zone(_ zone: DropZone, _ title: String, _ rect: CGRect) -> some View {
        let on = model.zone == zone, isDark = colorScheme == .dark, rt = appearance.reduceTransparency || envReduceTransparency, shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let sym = Self.zoneSymbol(zone)
        return ZStack {
            if !rt {
                shape.fill(.clear).glassEffect(on ? .regular.tint(.accentColor.opacity(0.45)) : .regular.tint(.accentColor.opacity(0.10)), in: .rect(cornerRadius: 14))
            } else {
                shape.fill(Color.accentColor.opacity(on ? 0.50 : 0.18))
            }
            shape.strokeBorder(on ? Color.white.opacity(0.95) : (isDark ? Color.white.opacity(0.28) : Color.accentColor.opacity(0.35)), lineWidth: on ? 2 : 1)
            if on {
                HStack(spacing: 8) {
                    Image(systemName: sym).font(.system(size: 16, weight: .bold))
                    Text(title).font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.82), in: Capsule())
                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: sym).font(.system(size: 14, weight: .semibold))
                    Text(title).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.primary.opacity(0.76))
            }
        }
        .opacity(on ? 1 : 0.42)
        .scaleEffect(on ? 1 : 0.985)
        .shadow(color: .black.opacity(on ? 0.25 : 0), radius: 10)
        .frame(width: rect.width - 8, height: rect.height - 8)
        .offset(x: rect.minX + 4, y: rect.minY + 4)
    }
}

@MainActor
final class DropZonesController {
    private let model = DropZonesModel(), panel = OverlayPanel(level: .floating, interactive: false); private var shown: CGRect?
    init(appearance: StageAppearance? = nil) { panel.host(DropZonesView(model: model), appearance: appearance, firstMouse: false) }
    func show(over frame: CGRect, zone: DropZone, allowsSides: Bool) {
        if model.zone != zone { model.zone = zone }; if model.allowsSides != allowsSides { model.allowsSides = allowsSides }; guard shown != frame else { return }
        let first = shown == nil; shown = frame; panel.place(frame); if first { panel.alphaValue = 0; panel.orderFrontRegardless(); panel.fade(to: 1, duration: 0.15) }
    }
    func hide() { guard shown != nil else { return }; shown = nil; panel.dismissFadeOut(duration: 0.12) { [weak self] in self?.shown == nil } }
}

@MainActor
final class SplitHandleController {
    private let panel = OverlayPanel(level: .floating), view = SplitHandleView(); private(set) var split: BSPSplit?; private var hideWork: DispatchWorkItem?
    private var followPending = false
    var onDrag: (BSPSplit, CGPoint) -> Void = { _, _ in }, onDragEnded: () -> Void = {}, onDoubleClick: (BSPSplit) -> Void = { _ in }
    init() {
        panel.contentView = view; view.onDrag = { [weak self] p in if let self, let s = self.split { self.onDrag(s, p) } }
        view.onDragEnded = { [weak self] in self?.onDragEnded() }; view.onDoubleClick = { [weak self] in if let self, let s = self.split { self.onDoubleClick(s) } }
        view.onExit = { [weak self] in self?.hide(after: 0.25) }
    }
    var level: NSWindow.Level { get { panel.level } set { panel.level = newValue } }; var isDragging: Bool { view.dragging }
    var ignoresMouseEvents: Bool { panel.ignoresMouseEvents }; var handleView: NSView { view }
    func updateAppearance() { view.updateAppearance() }
    private static func handleFrame(_ s: BSPSplit) -> CGRect { let d = s.divider; return s.axis == .horizontal ? CGRect(x: d.midX - 7, y: d.minY, width: 14, height: d.height) : CGRect(x: d.minX, y: d.midY - 7, width: d.width, height: 14) }
    func show(_ split: BSPSplit, accent: StageColor = StageColor.palette[0]) {
        hideWork?.cancel(); hideWork = nil; let prev = self.split; self.split = split; guard !view.dragging else { return }
        panel.ignoresMouseEvents = false; panel.place(Self.handleFrame(split)); view.accent = accent; view.axis = split.axis
        if prev == nil || !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless(); panel.fade(to: 1, duration: 0.15) }
    }
    func follow(_ split: BSPSplit) {
        self.split = split
        // Keep drag calculations current, but send only the latest position to
        // WindowServer when multiple events arrive in the same main-queue turn.
        guard !followPending else { return }
        followPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.followPending = false
            guard let current = self.split else { return }
            self.panel.place(Self.handleFrame(current))
        }
    }
    func hide(after delay: TimeInterval = 0) {
        guard !view.dragging, delay == 0 || hideWork == nil else { return }; hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.view.dragging, self.split != nil else { return }; self.hideWork = nil; self.split = nil; self.panel.dismissFadeOut(duration: 0.15) { [weak self] in self?.split == nil }
        }
        hideWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    func cancelAndHide() {
        hideWork?.cancel(); hideWork = nil; view.cancelDrag(); split = nil; panel.ignoresMouseEvents = true; panel.orderOut(nil)
    }
}

private final class SplitHandleView: NSView {
    var axis: SplitAxis = .horizontal { didSet { needsLayout = true; window?.invalidateCursorRects(for: self) } }
    var accent: StageColor = StageColor.palette[0] { didSet { if oldValue != accent { updateAppearance() } } }
    private let pill = CALayer(), dots: [CALayer] = (0..<3).map { _ in CALayer() }; private(set) var dragging = false; private var hovering = false
    var onDrag: (CGPoint) -> Void = { _ in }, onDragEnded: () -> Void = {}, onDoubleClick: () -> Void = {}, onExit: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; pill.shadowOffset = .zero; pill.actions = ["bounds": SpringAction.pop, "backgroundColor": NSNull(), "position": NSNull()]
        for dot in dots {
            dot.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 2.5); dot.cornerRadius = 1.25; dot.opacity = 0
            dot.actions = ["opacity": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
            pill.addSublayer(dot)
        }
        updateAppearance(); layer?.addSublayer(pill)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearance() }

    func updateAppearance() {
        let app = StageAppearance.shared, isDark = app.effectiveIsDark, hc = app.increaseContrast
        if dragging { pill.backgroundColor = accent.cgColor; pill.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.6 : 0.85).cgColor; pill.borderWidth = 0.75 } else {
            pill.backgroundColor = isDark ? NSColor.white.withAlphaComponent(hc ? 1.0 : (hovering ? 0.96 : 0.90)).cgColor : NSColor(white: 0.16, alpha: hc ? 0.96 : (hovering ? 0.92 : 0.82)).cgColor
            pill.borderColor = isDark ? (hc ? NSColor.black.withAlphaComponent(0.4).cgColor : nil) : NSColor.white.withAlphaComponent(hc ? 0.85 : 0.55).cgColor; pill.borderWidth = isDark ? (hc ? 0.5 : 0) : 0.5
        }
        let dotColor = (dragging || !isDark ? NSColor.white : NSColor.black).withAlphaComponent(dragging ? 0.9 : 0.55).cgColor
        let showDots: Float = (hovering || dragging) ? 1 : 0
        for dot in dots { dot.backgroundColor = dotColor; dot.opacity = showDots }
        pill.shadowColor = dragging ? accent.cgColor : NSColor.black.cgColor; pill.shadowOpacity = dragging ? 0.55 : (isDark ? 0.35 : 0.22); pill.shadowRadius = dragging ? 6 : 4
    }

    private var pillBounds: CGRect {
        let long: CGFloat = dragging ? 64 : (hovering ? 52 : 44), thick: CGFloat = dragging ? 6 : 5
        return axis == .horizontal ? CGRect(x: 0, y: 0, width: thick, height: long) : CGRect(x: 0, y: 0, width: long, height: thick)
    }
    override func layout() { super.layout(); syncPill(disableActions: true) }
    private func syncPill(disableActions: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(disableActions); let target = pillBounds
        pill.bounds = target; pill.cornerRadius = min(target.width, target.height) / 2; pill.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let cx = target.width / 2, cy = target.height / 2, step: CGFloat = 6
        for (i, dot) in dots.enumerated() {
            let offset = CGFloat(i - 1) * step
            dot.position = axis == .horizontal ? CGPoint(x: cx, y: cy + offset) : CGPoint(x: cx + offset, y: cy)
        }
        CATransaction.commit()
    }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTrackingArea(self, cursorUpdate: true) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: axis == .horizontal ? .resizeLeftRight : .resizeUpDown) }
    override func cursorUpdate(with event: NSEvent) { (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() }
    override func mouseEntered(with event: NSEvent) { hovering = true; updateAppearance(); syncPill(disableActions: Motion.reduceMotion) }
    override func mouseExited(with event: NSEvent) { hovering = false; updateAppearance(); syncPill(disableActions: Motion.reduceMotion); if !dragging { onExit() } }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onDoubleClick(); return }; dragging = true; updateAppearance(); syncPill(disableActions: Motion.reduceMotion) }
    override func mouseDragged(with event: NSEvent) { if dragging { onDrag(ScreenSpace.toAX(NSEvent.mouseLocation)) } }
    override func mouseUp(with event: NSEvent) { guard dragging else { return }; dragging = false; updateAppearance(); syncPill(disableActions: Motion.reduceMotion); onDragEnded() }
    func cancelDrag() { dragging = false; hovering = false; updateAppearance(); syncPill(disableActions: true) }
}

@MainActor
final class FlyController {
    private let panel = OverlayPanel(level: StageLevel.overlay, interactive: false), root = CALayer(), appearance: StageAppearance
    init(appearance: StageAppearance? = nil) { self.appearance = appearance ?? .shared; panel.contentView = FlippedLayerView(root: root) }
    var windowNumber: Int { panel.windowNumber }; var frame: CGRect { panel.frame }

    func fly(icon: CGImage?, from start: CGRect, to end: CGRect, screen: CGRect, accent: StageColor = StageColor.palette[0], completion: @escaping () -> Void) {
        panel.place(screen); panel.alphaValue = 1; panel.orderFrontRegardless()
        let layer = CALayer(), from = start.offsetBy(dx: -screen.minX, dy: -screen.minY), to = end.offsetBy(dx: -screen.minX, dy: -screen.minY), isDark = appearance.effectiveIsDark
        CATransaction.begin(); CATransaction.setDisableActions(true); root.frame = CGRect(origin: .zero, size: screen.size)
        layer.frame = from; layer.cornerRadius = 14; layer.cornerCurve = .continuous; layer.masksToBounds = true
        layer.backgroundColor = NSColor(calibratedWhite: isDark ? 0.16 : 0.96, alpha: 0.94).cgColor
        layer.borderColor = accent.nsColor.withAlphaComponent(appearance.increaseContrast ? 0.9 : 0.65).cgColor; layer.borderWidth = appearance.increaseContrast ? 2 : 1.5
        layer.shadowColor = NSColor.black.cgColor; layer.shadowOpacity = isDark ? 0.42 : 0.22; layer.shadowRadius = 16; layer.shadowOffset = CGSize(width: 0, height: 6)
        if let icon {
            let iconLayer = CALayer(), side = min(from.width, from.height) * 0.3; iconLayer.contents = icon; iconLayer.contentsGravity = .resizeAspect
            iconLayer.frame = CGRect(x: (from.width - side) / 2, y: (from.height - side) / 2, width: side, height: side); layer.addSublayer(iconLayer)
        }
        root.addSublayer(layer); CATransaction.commit()
        CATransaction.begin(); CATransaction.setAnimationDuration(Motion.reduceMotion ? 0.15 : 0.42); CATransaction.setAnimationTimingFunction(Motion.glideTiming)
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { layer.removeFromSuperlayer(); if self?.root.sublayers?.isEmpty ?? true { self?.panel.orderOut(nil) }; completion() } }
        layer.position = CGPoint(x: to.midX, y: to.midY); layer.bounds = CGRect(origin: .zero, size: to.size); layer.cornerRadius = 8; layer.opacity = 0.15; CATransaction.commit()
    }
}
