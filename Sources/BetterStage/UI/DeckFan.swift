import AppKit
import Observation
import SwiftUI
import WorkspaceCore

enum DeckFanLayout {
    static func circularOffset(index: Int, selected: Int, count: Int) -> Int {
        guard count > 2 else { return index - selected }
        let raw = ((index - selected) % count + count) % count; return raw > count / 2 ? raw - count : raw
    }
}

@MainActor
final class DeckFanHandoffGate {
    private(set) var generation: UInt64 = 0, animationDone = false, windowsReady = false, didTriggerFadeOut = false
    func cancel() { _ = beginClose() }
    @discardableResult func beginClose() -> UInt64 { generation &+= 1; animationDone = false; windowsReady = false; didTriggerFadeOut = false; return generation }
    func markAnimationDone(generation: UInt64) -> Bool { guard generation == self.generation, !didTriggerFadeOut else { return false }; animationDone = true; guard windowsReady else { return false }; didTriggerFadeOut = true; return true }
    func markWindowsReady(generation: UInt64) -> Bool { guard generation == self.generation, !didTriggerFadeOut else { return false }; windowsReady = true; guard animationDone else { return false }; didTriggerFadeOut = true; return true }
    func forceTimeout(generation: UInt64) -> Bool { guard generation == self.generation, !didTriggerFadeOut else { return false }; didTriggerFadeOut = true; return true }
}

@MainActor @Observable
final class FanModel {
    struct Card: Equatable, Identifiable { var id: WindowID, app: String, title: String? = nil, pid: pid_t }
    enum Phase: Equatable { case closed, opening, open, closing(Int) }
    var cards: [Card] = []
    var selected = 0
    var isOpen = false
    var phase: Phase = .closed
    var heldByKeys = false
    var accent: StageColor = StageColor.palette[0]
    var area: CGRect = .zero
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }
    @ObservationIgnored var onPick: (Int) -> Void = { _ in }
    @ObservationIgnored var onCancel: () -> Void = {}
}

struct FanLabel: View {
    let fan: FanModel; @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                ForEach(Array(fan.cards.enumerated()), id: \.element.id) { index, card in
                    let selected = index == fan.selected
                    HStack(spacing: 6) {
                        Text(card.app).fontWeight(.bold)
                        if let title = card.title, !title.isEmpty, title != card.app { Text(title).foregroundStyle(.primary.opacity(0.72)).truncationMode(.middle) }
                    }.lineLimit(1).opacity(selected ? 1 : 0).offset(y: reduceMotion || selected ? 0 : (index < fan.selected ? -12 : 12)).accessibilityHidden(!selected)
                }
            }.font(.system(size: 17)).clipped().animation(reduceMotion ? Motion.reduced : .easeOut(duration: 0.22), value: fan.selected)
            HStack(spacing: 14) {
                HStack(spacing: 6) { Circle().fill(fan.accent.color).frame(width: 7, height: 7); Text("\(fan.selected + 1) / \(max(1, fan.cards.count))").monospacedDigit() }
                HStack(spacing: 4) { KeyCap(text: "↑", size: 10); KeyCap(text: "↓", size: 10); Text(tr("Browse", "翻看")) }
                HStack(spacing: 4) { KeyCap(text: fan.heldByKeys ? "⌃⌥" : "↩", size: 10); Text(fan.heldByKeys ? tr("Release to bring to front", "松开放到最前") : tr("Bring to front", "放到最前")) }
                HStack(spacing: 4) { KeyCap(text: "esc", size: 10); Text(tr("Cancel", "取消")) }
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.68))
        }.foregroundStyle(.primary).padding(.horizontal, 18).padding(.vertical, 10).stageSurface(.fanLabel)
            .opacity(fan.isOpen ? 1 : 0).animation(Motion.fade, value: fan.isOpen).frame(maxWidth: 620).padding(.horizontal, 16)
    }
}

struct DeckFanView: View {
    let fan: FanModel; @Environment(\.colorScheme) private var colorScheme; @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    private var reduceMotion: Bool { Motion.reduceMotion || envReduceMotion }
    var body: some View {
        let isDark = colorScheme == .dark, backdropVisible = fan.phase == .open
        GeometryReader { geometry in
            let size = geometry.size, hasArea = fan.area.width > 40 && fan.area.height > 40
            let cardSize = hasArea ? fan.area.size : CGSize(width: min(size.width * 0.56, 680), height: min(size.height * 0.56, 440))
            let center = hasArea ? CGPoint(x: fan.area.midX, y: fan.area.midY) : CGPoint(x: size.width / 2, y: size.height * 0.46)
            let isClosing = { if case .closing = fan.phase { true } else { false } }()
            ZStack(alignment: .topLeading) {
                StageBackdropView().opacity(backdropVisible ? 1 : 0).animation(Motion.animation(Motion.fade), value: backdropVisible).onTapGesture { fan.onCancel() }
                RadialGradient(colors: [fan.accent.color.opacity(isDark ? 0.22 : 0.14), .clear], center: .center, startRadius: 20, endRadius: max(cardSize.width, cardSize.height) * 0.65)
                    .frame(width: cardSize.width * 1.3, height: cardSize.height * 1.1).position(x: center.x, y: center.y)
                    .opacity(backdropVisible ? 1 : 0).animation(Motion.animation(Motion.fade), value: backdropVisible).allowsHitTesting(false)
                ForEach(Array(fan.cards.enumerated()), id: \.element.id) { index, card in
                    let p = placement(index: index, cardSize: cardSize)
                    DeckFanCardView(card: card, index: index, isSelected: index == fan.selected && fan.phase == .open, isFrontmost: index == 0,
                                    cardSize: cardSize, accent: fan.accent.color, icon: fan.icon(card.pid)) { fan.onPick(index) }
                        .scaleEffect(p.scale).rotation3DEffect(.degrees(p.yaw), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                        .offset(x: p.dx, y: p.dy).opacity(p.opacity).zIndex(p.zIndex).position(x: center.x, y: center.y).allowsHitTesting(fan.phase == .open && p.opacity > 0.1)
                }.animation(reduceMotion ? Motion.reduced : (isClosing ? Motion.deckClose : Motion.deckFan), value: fan.phase).animation(Motion.animation(Motion.deckFan), value: fan.selected)
                FanLabel(fan: fan).frame(width: size.width, height: size.height * 0.91, alignment: .bottom).frame(width: size.width, height: size.height, alignment: .top)
            }.frame(width: size.width, height: size.height)
        }
    }

    private func placement(index: Int, cardSize: CGSize) -> (scale: CGFloat, yaw: Double, dx: CGFloat, dy: CGFloat, opacity: Double, zIndex: Double) {
        switch fan.phase {
        case .closed: return (0.92, 0, 0, 0, 0, 0)
        case .opening: let f = index == 0; return (f ? 1 : 0.88, 0, 0, 0, f ? 1 : 0, f ? 200 : 0)
        case .closing(let chosen): let k = index == chosen; return (k ? 1 : 0.88, 0, 0, 0, k ? 1 : 0, k ? 200 : 0)
        case .open:
            let d = DeckFanLayout.circularOffset(index: index, selected: fan.selected, count: fan.cards.count), absD = abs(d)
            return (d == 0 ? 0.64 : max(0.44, 0.53 - 0.03 * CGFloat(absD - 1)), reduceMotion ? 0 : Double(-d) * 24,
                    CGFloat(d) * min(cardSize.width * 0.44, 420), d == 0 ? -cardSize.height * 0.03 : -cardSize.height * 0.01,
                    absD <= 2 ? (1.0 - 0.12 * Double(absD)) : (absD == 3 ? 0.42 : 0.0), Double(100 - absD))
        }
    }
}

private struct DeckFanCardView: View {
    let card: FanModel.Card, index: Int, isSelected: Bool, isFrontmost: Bool, cardSize: CGSize, accent: Color, icon: CGImage?, pick: () -> Void
    @Environment(\.colorScheme) private var colorScheme; @State private var hovering = false
    var body: some View {
        let isDark = colorScheme == .dark, pad = max(18, min(cardSize.width, cardSize.height) * 0.04), iconSide = min(112, max(52, min(cardSize.width, cardSize.height) * 0.22))
        VStack(spacing: 0) {
            HStack {
                Text("\(index + 1)").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(isSelected ? accent : .secondary)
                    .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(isSelected ? accent.opacity(isDark ? 0.22 : 0.14) : Color.primary.opacity(isDark ? 0.10 : 0.06)))
                Spacer()
                if isFrontmost { Image(systemName: "checkmark.circle.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(isDark ? Color.white.opacity(0.88) : accent).accessibilityLabel(tr("Front window", "当前最前窗口")) }
            }
            Spacer(minLength: 12)
            Group { if let icon { Image(decorative: icon, scale: 2).resizable().interpolation(.high) } else { Image(systemName: "macwindow").resizable().scaledToFit().foregroundStyle(.secondary) } }
                .frame(width: iconSide, height: iconSide).shadow(color: .black.opacity(0.24), radius: 12, y: 5)
            Spacer(minLength: 12)
            VStack(spacing: 4) {
                Text(card.app).font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                if let title = card.title, !title.isEmpty, title != card.app { Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }.frame(maxWidth: .infinity)
        }.padding(pad).frame(width: cardSize.width, height: cardSize.height).stageSurface(.deckFanCard(cornerRadius: 18, selected: isSelected, accent: accent))
            .scaleEffect(hovering && !isSelected ? 1.03 : 1.0).animation(Motion.animation(Motion.hover), value: hovering)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).onHover { hovering = $0 }.onTapGesture { pick() }
            .accessibilityElement(children: .ignore).accessibilityLabel(tr("\(card.app)\(card.title.map { ", \($0)" } ?? "")", "\(card.app)\(card.title.map { "，\($0)" } ?? "")"))
            .accessibilityAction { pick() }.accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

@MainActor
final class DeckFanController {
    let fan = FanModel(); private let panel = OverlayPanel(level: StageLevel.overlay), handoff = DeckFanHandoffGate()
    private var animWork: DispatchWorkItem?, safetyWork: DispatchWorkItem?, activeCloseGeneration: UInt64 = 0
    var onPick: (Int) -> Void = { _ in }, onCancel: () -> Void = {}
    init(appearance: StageAppearance? = nil) { panel.host(DeckFanView(fan: fan), appearance: appearance); fan.onPick = { [weak self] in self?.onPick($0) }; fan.onCancel = { [weak self] in self?.onCancel() } }
    var isOpen: Bool { fan.isOpen }; var windowNumber: Int { panel.windowNumber }

    func open(_ cards: [FanModel.Card], heldByKeys: Bool, screen: CGRect, area: CGRect, accent: StageColor = StageColor.palette[0], icon: @escaping (pid_t) -> CGImage?) {
        cancelCloseTimers(); handoff.cancel(); fan.heldByKeys = heldByKeys; fan.accent = accent; fan.icon = icon
        fan.area = area.offsetBy(dx: -screen.minX, dy: -screen.minY); fan.cards = cards; fan.selected = 0; fan.phase = .opening; fan.isOpen = true
        panel.place(screen); panel.ignoresMouseEvents = false; panel.alphaValue = 1; panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in if let self, self.fan.isOpen { self.fan.phase = .open } }
    }
    func select(_ index: Int) { if fan.isOpen, fan.cards.indices.contains(index), fan.selected != index { fan.selected = index } }
    func step(_ offset: Int) { if fan.isOpen, !fan.cards.isEmpty { select((fan.selected + offset + fan.cards.count) % fan.cards.count) } }

    func close(choosing index: Int) {
        guard fan.isOpen else { return }; cancelCloseTimers(); let gen = handoff.beginClose(); activeCloseGeneration = gen
        fan.isOpen = false; fan.phase = .closing(index); panel.ignoresMouseEvents = true
        let dur = Motion.reduceMotion ? Motion.deckCloseReducedDuration : Motion.deckCloseDuration
        let a = DispatchWorkItem { [weak self] in if let self, self.handoff.markAnimationDone(generation: gen) { self.beginPanelFadeOut(generation: gen) } }
        let s = DispatchWorkItem { [weak self] in if let self, self.handoff.forceTimeout(generation: gen) { self.beginPanelFadeOut(generation: gen) } }
        animWork = a; safetyWork = s; DispatchQueue.main.asyncAfter(deadline: .now() + dur, execute: a); DispatchQueue.main.asyncAfter(deadline: .now() + dur + Motion.deckHandoffSafetyTimeout, execute: s)
    }
    func placed() { if !fan.isOpen, handoff.markWindowsReady(generation: activeCloseGeneration) { beginPanelFadeOut(generation: activeCloseGeneration) } }
    private func beginPanelFadeOut(generation: UInt64) {
        cancelCloseTimers(); panel.fade(to: 0, duration: Motion.reduceMotion ? Motion.deckCloseReducedDuration : Motion.deckFadeOutDuration) { [weak self] in
            guard let self, !self.fan.isOpen, self.handoff.generation == generation else { return }; self.panel.orderOut(nil); self.fan.phase = .closed; self.fan.cards.removeAll()
        }
    }
    private func cancelCloseTimers() { animWork?.cancel(); animWork = nil; safetyWork?.cancel(); safetyWork = nil }
}
