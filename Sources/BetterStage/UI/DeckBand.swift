import AppKit
import Observation
import SwiftUI
import WorkspaceCore

/// One card behind the front window of a deck, as its edge in the band shows it.
struct DeckBandCard: Identifiable, Equatable {
    let id: WindowID
    var icon: CGImage?
    var app: String
    var title: String?
}

@MainActor
@Observable
final class DeckBandModel {
    /// Nearest first.
    var cards: [DeckBandCard] = []
    /// Holding ⌃⌥ fans the deck out, so the nearest card says so.
    var fanOnHold = false

    @ObservationIgnored var onSelect: (WindowID) -> Void = { _ in }

    func update(_ cards: [DeckBandCard]) {
        guard self.cards != cards else { return }
        withAnimation(Motion.animation(Motion.select)) { self.cards = cards }
    }
}

/// The edges of the cards behind a deck's front window, above it: each one a little narrower and
/// higher than the one in front of it, as a deck seen from the front, showing its app and title.
/// A click brings that card to the front.
private struct DeckBandView: View {
    let model: DeckBandModel
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency

    var body: some View {
        GeometryReader { geometry in
            let stack = ZStack(alignment: .bottom) {
                // Deepest first, so nearer cards cover the lower part of the ones behind.
                ForEach(Array(model.cards.enumerated()).reversed(), id: \.element.id) { offset, card in
                    DeckEdgeView(card: card, depth: offset + 1, isNearest: offset == 0, fanOnHold: model.fanOnHold) { model.onSelect(card.id) }
                        .frame(width: max(0, geometry.size.width - 2 * DeckEdgeView.inset(depth: offset + 1)),
                               height: CGFloat(offset + 1) * WindowStack.peekHeight)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)

            if appearance.style == .glass && !(appearance.reduceTransparency || envReduceTransparency) {
                GlassEffectContainer(spacing: 4) { stack }
            } else {
                stack
            }
        }
    }
}

private struct DeckEdgeView: View {
    let card: DeckBandCard
    let depth: Int
    let isNearest: Bool
    let fanOnHold: Bool
    let select: () -> Void
    @State private var hovering = false

    /// Each card is this much narrower on both sides than the one in front of it, down to a limit
    /// so a deep deck keeps room for its titles.
    static func inset(depth: Int) -> CGFloat { CGFloat(min(depth, 8)) * 14 }

    private static let topRadius: CGFloat = 12
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: Self.topRadius, topTrailingRadius: Self.topRadius, style: .continuous)
    }

    var body: some View {
        Button(action: select) {
            VStack(spacing: 0) {
                edge
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .stageSurface(.deckTab(topRadius: Self.topRadius, depth: depth, hovering: hovering))
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle(scale: 0.985))
        .onHover { hovering = $0 }
        .animation(Motion.animation(Motion.hover), value: hovering)
        .help(tr("Bring to front", "放到最前"))
        .accessibilityLabel(tr("\(card.app)\(card.title.map { ", \($0)" } ?? ""), card \(depth + 1) in deck",
                               "\(card.app)\(card.title.map { "，\($0)" } ?? "")，牌组第 \(depth + 1) 张"))
        .accessibilityAddTraits(.isButton)
    }

    /// What shows of the card: its app and title; the nearest one also tells how to look through the deck.
    private var edge: some View {
        HStack(spacing: 7) {
            if let icon = card.icon {
                Image(decorative: icon, scale: 4).resizable().frame(width: 16, height: 16)
            }
            Text(card.app)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
            if let title = card.title, !title.isEmpty, title != card.app {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isNearest, fanOnHold {
                Text(tr("Hold ⌃⌥ to fan out", "按住 ⌃⌥ 展开"))
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: WindowStack.peekHeight)
        .opacity(hovering || isNearest ? 1 : max(0.92 - 0.05 * Double(depth - 2), 0.80))
    }
}

/// The band of the deck on screen: a non-activating panel at normal window level, where no tiled
/// window reaches, so floating windows dragged over it stay above it.
@MainActor
final class DeckBandController {
    let model = DeckBandModel()
    private let panel = OverlayPanel(level: .normal)
    private var shown = false

    init(appearance: StageAppearance? = nil) {
        let host = FirstMouseHostingView(rootView: DeckBandView(model: model).environment(appearance ?? .shared))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// `frame` is in AX coordinates. With `above` given the band goes at that level right above
    /// that window: the simulated desktop of the demo.
    func show(_ cards: [DeckBandCard], at frame: CGRect, above: (level: NSWindow.Level, window: Int)? = nil) {
        model.update(cards)
        panel.place(frame)
        guard !shown else { return }
        shown = true
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        if let above {
            panel.level = above.level
            panel.order(.above, relativeTo: above.window)
        }
        panel.fade(to: 1, duration: 0.2)
    }

    func hide() {
        guard shown else { return }
        shown = false
        panel.orderOut(nil)
    }
}
