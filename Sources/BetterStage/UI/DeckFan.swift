import AppKit
import Observation
import QuartzCore
import SwiftUI
import WorkspaceCore

@MainActor
@Observable
final class FanModel {
    struct Card: Equatable {
        var id: WindowID
        var app: String
        var title: String?
        var pid: pid_t
    }

    var cards: [Card] = []
    var selected = 0
    var isOpen = false
    /// Opened by holding ⌃⌥, so letting go picks; otherwise Return or a click does.
    var heldByKeys = false
}

private struct FanLabel: View {
    let fan: FanModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let card = fan.cards.indices.contains(fan.selected) ? fan.cards[fan.selected] : nil
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(card?.app ?? "").fontWeight(.bold)
                if let title = card?.title, !title.isEmpty, title != card?.app {
                    Text(title).foregroundStyle(.primary.opacity(0.72)).lineLimit(1)
                }
            }
            .font(.system(size: 17))
            .contentTransition(.opacity)
            HStack(spacing: 14) {
                Text("\(fan.selected + 1) / \(fan.cards.count)").monospacedDigit()
                HStack(spacing: 4) {
                    KeyCap(text: "↑", size: 10)
                    KeyCap(text: "↓", size: 10)
                    Text(tr("Browse", "翻看"))
                }
                HStack(spacing: 4) {
                    if fan.heldByKeys {
                        KeyCap(text: "⌃⌥", size: 10)
                        Text(tr("Release to bring to front", "松开放到最前"))
                    } else {
                        KeyCap(text: "↩", size: 10)
                        Text(tr("Bring to front", "放到最前"))
                    }
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary.opacity(isDark ? 0.68 : 0.68))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .stageSurface(.fanLabel)
        .opacity(fan.isOpen ? 1 : 0)
        .animation(Motion.fade, value: fan.isOpen)
        .animation(Motion.fade, value: fan.selected)
        .containerRelativeFrame(.vertical, alignment: .bottom) { height, _ in height * 0.91 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The cards of a deck in perspective, the selected one in the middle and facing the viewer.
private final class FanCardsView: NSView {
    let deck = CALayer()
    var cardLayers: [CALayer] = []
    var onClick: (Int) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / 1800
        deck.sublayerTransform = perspective
        root.addSublayer(deck)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Top-left origin, like the AX frames the cards are placed by.
    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        deck.frame = bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Topmost first: the last sublayer is drawn on top.
        let drawn = deck.sublayers ?? []
        let ordered = cardLayers.enumerated().sorted { (drawn.firstIndex(of: $0.element) ?? 0) > (drawn.firstIndex(of: $1.element) ?? 0) }
        for (index, card) in ordered {
            guard let presented = card.presentation() else { continue }
            let local = presented.convert(point, from: deck.presentation() ?? deck)
            if presented.bounds.contains(local) {
                onClick(index)
                return
            }
        }
    }
}

/// Holding ⌃⌥ on a deck fans its cards out like a hand of cards; ↑ ↓ pick one, and releasing
/// brings it to the front. The cards are drawn from previews; the real windows only move once
/// the choice is made.
@MainActor
final class DeckFanController {
    let fan = FanModel()
    private let panel = OverlayPanel(level: StageLevel.overlay)
    private let blur = NSVisualEffectView()
    private let dim = NSView()
    private let cardsView = FanCardsView()
    private let appearance: StageAppearance
    private var area: CGRect = .zero
    private var orderOutWork: DispatchWorkItem?
    var onPick: (Int) -> Void = { _ in }

    init(appearance: StageAppearance? = nil) {
        let resolved = appearance ?? .shared
        self.appearance = resolved
        let container = NSView()
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.alphaValue = 0
        dim.wantsLayer = true
        blur.addSubview(dim)
        dim.autoresizingMask = [.width, .height]
        let label = NSHostingView(rootView: FanLabel(fan: fan).environment(resolved))
        for view in [blur, cardsView, label] as [NSView] {
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        panel.contentView = container
        cardsView.onClick = { [weak self] index in self?.onPick(index) }
        updateAppearance()
    }

    func updateAppearance() {
        let isDark = appearance.effectiveIsDark
        let reduceTransparency = appearance.reduceTransparency
        blur.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        blur.isHidden = reduceTransparency
        dim.layer?.backgroundColor = (isDark
            ? NSColor(srgbRed: 8 / 255, green: 10 / 255, blue: 18 / 255, alpha: reduceTransparency ? 0.94 : 0.55)
            : NSColor(srgbRed: 0.84, green: 0.85, blue: 0.87, alpha: reduceTransparency ? 0.94 : 0.68)).cgColor
        if reduceTransparency {
            panel.backgroundColor = isDark
                ? NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 0.94)
                : NSColor(white: 0.86, alpha: 0.94)
        } else {
            panel.backgroundColor = .clear
        }
        let cardBack = (isDark ? NSColor(calibratedWhite: 0.18, alpha: 1) : NSColor(calibratedWhite: 0.96, alpha: 1)).cgColor
        for layer in cardsView.cardLayers {
            layer.sublayers?.first?.backgroundColor = cardBack
        }
    }

    var isOpen: Bool { fan.isOpen }
    var windowNumber: Int { panel.windowNumber }

    /// `screen` and `area` are in AX coordinates; the first card is the front window.
    func open(_ cards: [FanModel.Card], heldByKeys: Bool, screen: CGRect, area: CGRect, icon: (pid_t) -> CGImage?) {
        orderOutWork?.cancel()
        updateAppearance()
        fan.heldByKeys = heldByKeys
        clearCards()
        panel.place(screen)
        panel.contentView?.frame = CGRect(origin: .zero, size: screen.size)
        self.area = area.offsetBy(dx: -screen.minX, dy: -screen.minY)
        fan.cards = cards
        fan.selected = 0
        let scale = panel.screen?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardsView.deck.frame = CGRect(origin: .zero, size: screen.size)
        for (index, card) in cards.enumerated() {
            let layer = CALayer()
            layer.actions = ["transform": SpringAction(duration: 0.55, bounce: 0.12)]
            layer.bounds = CGRect(origin: .zero, size: self.area.size)
            layer.position = CGPoint(x: self.area.midX, y: self.area.midY)
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.5
            layer.shadowRadius = 30
            layer.shadowOffset = CGSize(width: 0, height: 14)
            layer.shadowPath = CGPath(roundedRect: layer.bounds, cornerWidth: 16, cornerHeight: 16, transform: nil)
            let content = CALayer()
            content.frame = layer.bounds
            content.cornerRadius = 16
            content.cornerCurve = .continuous
            content.masksToBounds = true
            content.contentsScale = scale
            content.backgroundColor = (appearance.effectiveIsDark
                                       ? NSColor(calibratedWhite: 0.18, alpha: 1)
                                       : NSColor(calibratedWhite: 0.96, alpha: 1)).cgColor
            content.borderColor = DeckFanController.ring.cgColor
            layer.addSublayer(content)
            if let image = icon(card.pid) {
                let iconLayer = CALayer()
                let side = min(layer.bounds.width, layer.bounds.height) * 0.22
                iconLayer.frame = CGRect(x: (layer.bounds.width - side) / 2, y: (layer.bounds.height - side) / 2, width: side, height: side)
                iconLayer.contents = image
                iconLayer.contentsGravity = .resizeAspect
                iconLayer.contentsScale = scale
                layer.addSublayer(iconLayer)
            }
            // Behind cards start hidden behind the front one, where the real windows are.
            layer.opacity = index == 0 ? 1 : 0
            cardsView.deck.insertSublayer(layer, at: 0)
            cardsView.cardLayers.append(layer)
        }
        CATransaction.commit()
        fan.isOpen = true
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            blur.animator().alphaValue = 1
        }
        DispatchQueue.main.async { [weak self] in self?.layoutFan() }
    }

    func select(_ index: Int) {
        guard fan.isOpen, fan.cards.indices.contains(index), fan.selected != index else { return }
        fan.selected = index
        layoutFan()
    }

    func step(_ offset: Int) {
        guard fan.isOpen, !fan.cards.isEmpty else { return }
        select((fan.selected + offset + fan.cards.count) % fan.cards.count)
    }

    /// Brings the chosen card (or, cancelled, the front one) to full size where the window is,
    /// then lets go once `placed` is called.
    func close(choosing index: Int) {
        guard fan.isOpen else { return }
        fan.isOpen = false
        panel.ignoresMouseEvents = true
        CATransaction.begin()
        for (i, layer) in cardsView.cardLayers.enumerated() {
            if i == index {
                // On top by drawing order: under perspective a z position would also scale it.
                layer.removeFromSuperlayer()
                cardsView.deck.addSublayer(layer)
                layer.transform = CATransform3DIdentity
                layer.sublayers?.first?.borderWidth = 0
            } else {
                layer.opacity = 0
            }
        }
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            blur.animator().alphaValue = 0
        }
    }

    /// The real windows are in place: the overlay fades away.
    func placed() {
        guard !fan.isOpen else { return }
        orderOutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.fan.isOpen else { return }
            self.panel.fade(to: 0, duration: 0.14) { [weak self] in
                guard let self, !self.fan.isOpen else { return }
                self.panel.orderOut(nil)
                self.clearCards()
            }
        }
        orderOutWork = work
        // Long enough for the chosen card to settle at full size.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
    }

    /// The light on the selected card.
    static let ring = NSColor(srgbRed: 0xea / 255, green: 0xa5 / 255, blue: 0x3a / 255, alpha: 1)

    /// The selected card faces the viewer in the middle; each card further out lies another 46 %
    /// of the window's width to its side, smaller and turned 26° towards the middle.
    private func layoutFan() {
        guard fan.isOpen else { return }
        CATransaction.begin()
        for (i, layer) in cardsView.cardLayers.enumerated() {
            let d = CGFloat(i - fan.selected)
            let scale: CGFloat = d == 0 ? 0.64 : 0.52
            var transform = CATransform3DMakeScale(scale, scale, 1)
            transform = CATransform3DConcat(transform, CATransform3DMakeRotation(-d * 26 * .pi / 180, 0, 1, 0))
            transform = CATransform3DConcat(transform, CATransform3DMakeTranslation(d * area.width * 0.46, -area.height * 0.02, 0))
            layer.transform = transform
            layer.opacity = abs(d) > 3 ? 0 : 1
            // About 4 pt on screen whatever the card's scale.
            layer.sublayers?.first?.borderWidth = d == 0 ? 4 / scale : 0
        }
        // Drawing order: the farther from the selected card, the further back.
        let ordered = cardsView.cardLayers.enumerated().sorted { abs($0.offset - fan.selected) > abs($1.offset - fan.selected) }
        for (_, layer) in ordered where layer.superlayer === cardsView.deck {
            layer.removeFromSuperlayer()
            cardsView.deck.addSublayer(layer)
        }
        CATransaction.commit()
    }

    private func clearCards() {
        for layer in cardsView.cardLayers { layer.removeFromSuperlayer() }
        cardsView.cardLayers.removeAll()
    }
}
