import AppKit
import Observation
import SwiftUI
import WorkspaceCore

/// Shortest signed carousel offset and depth calculations for `DeckFanView`.
enum DeckFanLayout {
    /// Shortest signed distance from `selected` to `index` round a circular deck.
    static func circularOffset(index: Int, selected: Int, count: Int) -> Int {
        guard count > 2 else { return index - selected }
        let raw = ((index - selected) % count + count) % count
        return raw > count / 2 ? raw - count : raw
    }
}

/// Synchronizes `DeckFanController` close animation completion with `WindowPlacer`'s asynchronous
/// Accessibility completion so the overlay never clips its settle animation or lingers after placement.
@MainActor
final class DeckFanHandoffGate {
    private(set) var generation: UInt64 = 0
    private(set) var animationDone = false
    private(set) var windowsReady = false
    private(set) var didTriggerFadeOut = false

    func cancel() {
        generation &+= 1
        animationDone = false
        windowsReady = false
        didTriggerFadeOut = false
    }

    @discardableResult
    func beginClose() -> UInt64 {
        generation &+= 1
        animationDone = false
        windowsReady = false
        didTriggerFadeOut = false
        return generation
    }

    func markAnimationDone(generation: UInt64) -> Bool {
        guard generation == self.generation, !didTriggerFadeOut else { return false }
        animationDone = true
        guard windowsReady else { return false }
        didTriggerFadeOut = true
        return true
    }

    func markWindowsReady(generation: UInt64) -> Bool {
        guard generation == self.generation, !didTriggerFadeOut else { return false }
        windowsReady = true
        guard animationDone else { return false }
        didTriggerFadeOut = true
        return true
    }

    func forceTimeout(generation: UInt64) -> Bool {
        guard generation == self.generation, !didTriggerFadeOut else { return false }
        didTriggerFadeOut = true
        return true
    }
}

@MainActor
@Observable
final class FanModel {
    struct Card: Equatable, Identifiable {
        var id: WindowID
        var app: String
        var title: String?
        var pid: pid_t
    }

    enum Phase: Equatable {
        case closed
        case opening
        case open
        case closing(Int)
    }

    var cards: [Card] = []
    var selected = 0
    var isOpen = false
    var phase: Phase = .closed
    /// Opened by holding ⌃⌥, so letting go picks; otherwise Return or a click does.
    var heldByKeys = false
    /// Workspace accent color aligned with `OverviewCard`.
    var accent: StageColor = StageColor.palette[0]
    /// Front window frame in screen-local top-left coordinates.
    var area: CGRect = .zero

    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }
    @ObservationIgnored var onPick: (Int) -> Void = { _ in }
    @ObservationIgnored var onCancel: () -> Void = {}
}

struct FanLabel: View {
    let fan: FanModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            // All titles participate in sizing, so browsing never changes the glass panel's width.
            ZStack {
                ForEach(Array(fan.cards.enumerated()), id: \.element.id) { index, card in
                    let selected = index == fan.selected
                    HStack(spacing: 6) {
                        Text(card.app).fontWeight(.bold)
                        if let title = card.title, !title.isEmpty, title != card.app {
                            Text(title).foregroundStyle(.primary.opacity(0.72)).truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)
                    .opacity(selected ? 1 : 0)
                    .offset(y: reduceMotion || selected ? 0 : (index < fan.selected ? -12 : 12))
                    .accessibilityHidden(!selected)
                }
            }
            .font(.system(size: 17))
            .clipped()
            .animation(reduceMotion ? Motion.reduced : .easeOut(duration: 0.22), value: fan.selected)
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(fan.accent.color)
                        .frame(width: 7, height: 7)
                    Text("\(fan.selected + 1) / \(max(1, fan.cards.count))")
                        .monospacedDigit()
                }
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
                HStack(spacing: 4) {
                    KeyCap(text: "esc", size: 10)
                    Text(tr("Cancel", "取消"))
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary.opacity(0.68))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .stageSurface(.fanLabel)
        .opacity(fan.isOpen ? 1 : 0)
        .animation(Motion.fade, value: fan.isOpen)
        .frame(maxWidth: 620)
        .padding(.horizontal, 16)
    }
}

struct DeckFanView: View {
    let fan: FanModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool { Motion.reduceMotion || envReduceMotion }
    private var backdropVisible: Bool { fan.phase == .open }

    var body: some View {
        let isDark = colorScheme == .dark
        GeometryReader { geometry in
            let size = geometry.size
            let hasArea = fan.area.width > 40 && fan.area.height > 40
            let cardSize = hasArea
                ? fan.area.size
                : CGSize(width: min(size.width * 0.56, 680), height: min(size.height * 0.56, 440))
            let center = hasArea
                ? CGPoint(x: fan.area.midX, y: fan.area.midY)
                : CGPoint(x: size.width / 2, y: size.height * 0.46)
            let isClosing: Bool = if case .closing = fan.phase { true } else { false }
            let motionCurve = reduceMotion ? Motion.reduced : (isClosing ? Motion.deckClose : Motion.deckFan)

            ZStack(alignment: .topLeading) {
                StageBackdropView()
                    .opacity(backdropVisible ? 1 : 0)
                    .animation(Motion.animation(Motion.fade), value: backdropVisible)
                    .onTapGesture { fan.onCancel() }

                RadialGradient(
                    colors: [fan.accent.color.opacity(isDark ? 0.22 : 0.14), .clear],
                    center: .center,
                    startRadius: 20,
                    endRadius: max(cardSize.width, cardSize.height) * 0.65
                )
                .frame(width: cardSize.width * 1.3, height: cardSize.height * 1.1)
                .position(x: center.x, y: center.y)
                .opacity(backdropVisible ? 1 : 0)
                .animation(Motion.animation(Motion.fade), value: backdropVisible)
                .allowsHitTesting(false)

                ForEach(Array(fan.cards.enumerated()), id: \.element.id) { index, card in
                    let placement = cardPlacement(index: index, cardSize: cardSize)
                    DeckFanCardView(
                        card: card,
                        index: index,
                        isSelected: index == fan.selected && fan.phase == .open,
                        isFrontmost: index == 0,
                        cardSize: cardSize,
                        accent: fan.accent.color,
                        icon: fan.icon(card.pid)
                    ) {
                        fan.onPick(index)
                    }
                    .scaleEffect(placement.scale)
                    .rotation3DEffect(
                        .degrees(placement.yawDegrees),
                        axis: (x: 0, y: 1, z: 0),
                        perspective: 0.45
                    )
                    .offset(x: placement.offset.width, y: placement.offset.height)
                    .opacity(placement.opacity)
                    .zIndex(placement.zIndex)
                    .position(x: center.x, y: center.y)
                    .allowsHitTesting(fan.phase == .open && placement.opacity > 0.1)
                }
                .animation(motionCurve, value: fan.phase)
                .animation(Motion.animation(Motion.deckFan), value: fan.selected)

                FanLabel(fan: fan)
                    .frame(width: size.width, height: size.height * 0.91, alignment: .bottom)
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private struct CardPlacement {
        let scale: CGFloat
        let yawDegrees: Double
        let offset: CGSize
        let opacity: Double
        let zIndex: Double
    }

    private func cardPlacement(index: Int, cardSize: CGSize) -> CardPlacement {
        switch fan.phase {
        case .closed:
            return CardPlacement(scale: 0.92, yawDegrees: 0, offset: .zero, opacity: 0, zIndex: 0)
        case .opening:
            let front = index == 0
            return CardPlacement(scale: front ? 1.0 : 0.88, yawDegrees: 0, offset: .zero,
                                 opacity: front ? 1 : 0, zIndex: front ? 200 : 0)
        case .closing(let chosen):
            let picked = index == chosen
            return CardPlacement(scale: picked ? 1.0 : 0.88, yawDegrees: 0, offset: .zero,
                                 opacity: picked ? 1 : 0, zIndex: picked ? 200 : 0)
        case .open:
            let d = DeckFanLayout.circularOffset(index: index, selected: fan.selected, count: fan.cards.count)
            let absD = abs(d)
            let scale: CGFloat = d == 0 ? 0.64 : max(0.44, 0.53 - 0.03 * CGFloat(absD - 1))
            let yaw = reduceMotion ? 0.0 : Double(-d) * 24.0
            let stepX = min(cardSize.width * 0.44, 420)
            let offsetX = CGFloat(d) * stepX
            let offsetY = d == 0 ? -cardSize.height * 0.03 : -cardSize.height * 0.01
            let opacity: Double = absD <= 2 ? (1.0 - 0.12 * Double(absD)) : (absD == 3 ? 0.42 : 0.0)
            return CardPlacement(
                scale: scale,
                yawDegrees: yaw,
                offset: CGSize(width: offsetX, height: offsetY),
                opacity: opacity,
                zIndex: Double(100 - absD)
            )
        }
    }
}

private struct DeckFanCardView: View {
    let card: FanModel.Card
    let index: Int
    let isSelected: Bool
    let isFrontmost: Bool
    let cardSize: CGSize
    let accent: Color
    let icon: CGImage?
    let pick: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        let isDark = colorScheme == .dark
        let pad = max(18, min(cardSize.width, cardSize.height) * 0.04)
        let iconSide = min(112, max(52, min(cardSize.width, cardSize.height) * 0.22))
        let hoverLift: CGFloat = hovering && !isSelected ? 1.03 : 1.0

        VStack(spacing: 0) {
            HStack {
                Text("\(index + 1)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? accent : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(isSelected ? accent.opacity(isDark ? 0.22 : 0.14) : Color.primary.opacity(isDark ? 0.10 : 0.06))
                    )
                Spacer()
                if isFrontmost {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isDark ? Color.white.opacity(0.88) : accent)
                        .accessibilityLabel(tr("Front window", "当前最前窗口"))
                }
            }

            Spacer(minLength: 12)

            Group {
                if let icon {
                    Image(decorative: icon, scale: 2)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "macwindow")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: iconSide, height: iconSide)
            .shadow(color: .black.opacity(0.24), radius: 12, y: 5)

            Spacer(minLength: 12)

            VStack(spacing: 4) {
                Text(card.app)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let title = card.title, !title.isEmpty, title != card.app {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(pad)
        .frame(width: cardSize.width, height: cardSize.height)
        .stageSurface(.deckFanCard(cornerRadius: 18, selected: isSelected, accent: accent))
        .scaleEffect(hoverLift)
        .animation(Motion.animation(Motion.hover), value: hovering)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hovering = $0 }
        .onTapGesture { pick() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("\(card.app)\(card.title.map { ", \($0)" } ?? "")", "\(card.app)\(card.title.map { "，\($0)" } ?? "")"))
        .accessibilityAction { pick() }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Holding ⌃⌥ on a deck fans its cards out like a hand of cards; ↑ ↓ pick one, and releasing
/// brings it to the front. The cards are drawn from previews; the real windows only move once
/// the choice is made.
@MainActor
final class DeckFanController {
    let fan = FanModel()
    private let panel = OverlayPanel(level: StageLevel.overlay)
    private let handoff = DeckFanHandoffGate()
    private var animWork: DispatchWorkItem?
    private var safetyWork: DispatchWorkItem?
    private var activeCloseGeneration: UInt64 = 0
    var onPick: (Int) -> Void = { _ in }
    var onCancel: () -> Void = {}

    init(appearance: StageAppearance? = nil) {
        let resolved = appearance ?? .shared
        let host = FirstMouseHostingView(rootView: DeckFanView(fan: fan).environment(resolved))
        host.sizingOptions = []
        panel.contentView = host
        fan.onPick = { [weak self] index in self?.onPick(index) }
        fan.onCancel = { [weak self] in self?.onCancel() }
    }

    func updateAppearance() {
        // `DeckFanView` reacts directly to `StageAppearance` observation changes.
    }

    var isOpen: Bool { fan.isOpen }
    var windowNumber: Int { panel.windowNumber }

    /// `screen` and `area` are in AX coordinates; the first card is the front window.
    func open(_ cards: [FanModel.Card], heldByKeys: Bool, screen: CGRect, area: CGRect,
              accent: StageColor = StageColor.palette[0], icon: @escaping (pid_t) -> CGImage?) {
        cancelCloseTimers()
        handoff.cancel()

        fan.heldByKeys = heldByKeys
        fan.accent = accent
        fan.icon = icon
        fan.area = area.offsetBy(dx: -screen.minX, dy: -screen.minY)
        fan.cards = cards
        fan.selected = 0
        fan.phase = .opening
        fan.isOpen = true

        panel.place(screen)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        DispatchQueue.main.async { [weak self] in
            guard let self, self.fan.isOpen else { return }
            self.fan.phase = .open
        }
    }

    func select(_ index: Int) {
        guard fan.isOpen, fan.cards.indices.contains(index), fan.selected != index else { return }
        fan.selected = index
    }

    func step(_ offset: Int) {
        guard fan.isOpen, !fan.cards.isEmpty else { return }
        select((fan.selected + offset + fan.cards.count) % fan.cards.count)
    }

    /// Brings the chosen card (or, cancelled, the front one) to full size where the window is,
    /// then waits for both the settle animation and `placed()` before fading away.
    func close(choosing index: Int) {
        guard fan.isOpen else { return }
        cancelCloseTimers()
        let generation = handoff.beginClose()
        activeCloseGeneration = generation

        fan.isOpen = false
        fan.phase = .closing(index)
        panel.ignoresMouseEvents = true

        let animDuration = Motion.reduceMotion ? Motion.deckCloseReducedDuration : Motion.deckCloseDuration
        let animItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.handoff.markAnimationDone(generation: generation) {
                self.beginPanelFadeOut(generation: generation)
            }
        }
        animWork = animItem
        DispatchQueue.main.asyncAfter(deadline: .now() + animDuration, execute: animItem)

        let safetyItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.handoff.forceTimeout(generation: generation) {
                self.beginPanelFadeOut(generation: generation)
            }
        }
        safetyWork = safetyItem
        DispatchQueue.main.asyncAfter(deadline: .now() + animDuration + Motion.deckHandoffSafetyTimeout, execute: safetyItem)
    }

    /// The real windows are in place: let the barrier fade the overlay once the card has settled.
    func placed() {
        guard !fan.isOpen else { return }
        let generation = activeCloseGeneration
        if handoff.markWindowsReady(generation: generation) {
            beginPanelFadeOut(generation: generation)
        }
    }

    private func beginPanelFadeOut(generation: UInt64) {
        cancelCloseTimers()
        let duration = Motion.reduceMotion ? Motion.deckCloseReducedDuration : Motion.deckFadeOutDuration
        panel.fade(to: 0, duration: duration) { [weak self] in
            guard let self, !self.fan.isOpen, self.handoff.generation == generation else { return }
            self.panel.orderOut(nil)
            self.fan.phase = .closed
            self.fan.cards.removeAll()
        }
    }

    private func cancelCloseTimers() {
        animWork?.cancel()
        animWork = nil
        safetyWork?.cancel()
        safetyWork = nil
    }
}
