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

/// Direction of the deck rotation observed between consecutive updates of `stack.peeking`.
enum DeckBandTransition: Equatable {
    case none
    case flipForward
    case flipBackward
    case jump(fromDepth: Int)
    case structural

    static func classify(from oldPeekingIDs: [WindowID], to newPeekingIDs: [WindowID]) -> DeckBandTransition {
        guard oldPeekingIDs != newPeekingIDs else { return .none }
        guard oldPeekingIDs.count == newPeekingIDs.count, !oldPeekingIDs.isEmpty else {
            return .structural
        }
        if oldPeekingIDs.count == 1 {
            return .flipForward
        }
        if Array(oldPeekingIDs.dropFirst()) == Array(newPeekingIDs.dropLast()) {
            return .flipForward
        }
        if Array(newPeekingIDs.dropFirst()) == Array(oldPeekingIDs.dropLast()) {
            return .flipBackward
        }
        for k in 1..<oldPeekingIDs.count {
            let tail = Array(oldPeekingIDs.dropFirst(k + 1))
            if newPeekingIDs.starts(with: tail), Set(oldPeekingIDs).subtracting(newPeekingIDs).count == 1 {
                return .jump(fromDepth: k)
            }
        }
        return .structural
    }
}

@MainActor
@Observable
final class DeckBandModel {
    /// Nearest first (up to `WindowStack.maxVisiblePeeking`).
    var cards: [DeckBandCard] = []
    /// Remaining cards behind `cards` summarized in the compact overflow strip.
    var overflowCount = 0
    /// Workspace accent color used for subtle hover feedback.
    var accent: StageColor = StageColor.palette[0]
    /// Holding ⌃⌥ fans the deck out, so the nearest card says so on hover.
    var fanOnHold = false
    /// Classified direction of the latest transition, read by `DeckBandView` transitions.
    var transition: DeckBandTransition = .none

    @ObservationIgnored var onSelect: (WindowID) -> Void = { _ in }
    @ObservationIgnored var onOpenFan: () -> Void = {}
    @ObservationIgnored private var lastPeekingIDs: [WindowID] = []

    func update(_ cards: [DeckBandCard], animated: Bool) {
        update(
            visibleCards: cards,
            allPeekingIDs: cards.map(\.id),
            overflowCount: 0,
            accent: accent,
            animated: animated
        )
    }

    func update(visibleCards: [DeckBandCard], allPeekingIDs: [WindowID], overflowCount: Int,
                accent: StageColor, animated: Bool) {
        let kind = DeckBandTransition.classify(from: lastPeekingIDs, to: allPeekingIDs)
        let changed = self.cards != visibleCards || self.overflowCount != overflowCount || self.accent != accent || kind != .none
        guard changed else { return }

        lastPeekingIDs = allPeekingIDs
        transition = kind

        let shouldAnimate = animated && !Motion.reduceMotion && kind != .none && kind != .structural
        if self.accent != accent { self.accent = accent }
        withAnimation(shouldAnimate ? Motion.deckFlip : nil) {
            if self.cards != visibleCards { self.cards = visibleCards }
            if self.overflowCount != overflowCount { self.overflowCount = overflowCount }
        }
    }
}

/// The outer silhouette belongs to the depth slots. Cards keep their size as they slide behind it.
struct DeckBandOutline: Shape {
    let count: Int
    let hasOverflow: Bool
    static let radius: CGFloat = 13
    static let overlap: CGFloat = 12

    init(count: Int, hasOverflow: Bool = false) {
        self.count = count
        self.hasOverflow = hasOverflow
    }

    func inset(at depth: Int, width: CGFloat) -> CGFloat {
        CGFloat(min(depth, 4)) * min(12, width * 0.023)
    }

    func path(in rect: CGRect) -> Path {
        let peek = WindowStack.peekHeight
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        var path = Path()
        for depth in 0..<count {
            let slot = CGRect(
                x: rect.minX,
                y: rect.maxY - CGFloat(depth + 1) * peek,
                width: rect.width,
                height: peek + (depth == 0 ? 0 : Self.overlap)
            )
            path.addPath(shape.path(in: slot.insetBy(dx: inset(at: depth, width: rect.width), dy: 0)))
        }
        if hasOverflow {
            let overflowRect = CGRect(
                x: rect.minX,
                y: rect.minY,
                width: rect.width,
                height: WindowStack.overflowHeight + (count > 0 ? Self.overlap : 0)
            )
            path.addPath(shape.path(in: overflowRect.insetBy(dx: inset(at: count, width: rect.width), dy: 0)))
        }
        return path
    }
}

/// Cuts out the rounded silhouette of the card directly in front, preventing lower-corner bleed-through
/// on a single shared backdrop.
private struct DeckSlotVisibleMask: Shape {
    let visibleHeight: CGFloat
    let lowerInset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        let lowerWidth = max(0, rect.width - 2 * lowerInset)
        let lowerRect = CGRect(x: rect.minX + lowerInset, y: rect.minY + visibleHeight, width: lowerWidth, height: rect.height)
        path.addPath(RoundedRectangle(cornerRadius: DeckBandOutline.radius, style: .continuous).path(in: lowerRect))
        return path
    }
}

struct DeckBandView: View {
    let model: DeckBandModel
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    @Environment(\.colorSchemeContrast) private var envContrast
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @State private var hoveringBand = false

    private var tokens: DeckSurfaceTokens {
        let reduceTransparency = appearance.reduceTransparency || envReduceTransparency
        return DeckSurfaceTokens(
            isDark: colorScheme == .dark,
            reduceTransparency: reduceTransparency,
            increaseContrast: appearance.increaseContrast || envContrast == .increased,
            isGlass: appearance.style == .glass && !reduceTransparency
        )
    }

    var body: some View {
        let cards = Array(model.cards.enumerated())
        let peek = WindowStack.peekHeight
        let hasOverflow = model.overflowCount > 0
        let topOffset: CGFloat = hasOverflow ? WindowStack.overflowHeight : 0
        let outline = DeckBandOutline(count: cards.count, hasOverflow: hasOverflow)
        let surfaceTokens = tokens
        let reduceMotion = Motion.reduceMotion || envReduceMotion

        GeometryReader { geometry in
            let width = geometry.size.width
            let labelInset = outline.inset(at: max(cards.count - 1, 0), width: width) + 12
            let slotTransition = cardTransition(peek: peek, reduceMotion: reduceMotion)

            ZStack(alignment: .top) {
                if hasOverflow {
                    let lowerInset = outline.inset(at: max(cards.count - 1, 0), width: width)
                    let overflowInset = outline.inset(at: cards.count, width: width)
                    DeckOverflowStrip(
                        overflowCount: model.overflowCount,
                        fanOnHold: model.fanOnHold,
                        accent: model.accent.color,
                        horizontalInset: overflowInset,
                        lowerInset: lowerInset,
                        tokens: surfaceTokens
                    ) {
                        model.onOpenFan()
                    }
                    .frame(height: WindowStack.overflowHeight + (cards.isEmpty ? 0 : DeckBandOutline.overlap))
                    .zIndex(-Double(cards.count))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                }

                ForEach(cards, id: \.element.id) { depth, card in
                    let currentInset = outline.inset(at: depth, width: width)
                    let lowerInset = depth > 0 ? outline.inset(at: depth - 1, width: width) : nil
                    DeckEdgeView(
                        card: card,
                        depth: depth,
                        fanOnHold: model.fanOnHold,
                        showHint: hoveringBand,
                        labelInset: labelInset,
                        cardInset: currentInset,
                        lowerInset: lowerInset,
                        accent: model.accent.color,
                        tokens: surfaceTokens
                    ) {
                        model.onSelect(card.id)
                    }
                    .frame(height: peek + (depth == 0 ? 0 : DeckBandOutline.overlap))
                    .offset(y: topOffset + CGFloat(cards.count - 1 - depth) * peek)
                    .zIndex(-Double(depth))
                    .transition(slotTransition)
                }
            }
            .frame(width: width, height: geometry.size.height, alignment: .top)
            .background {
                DeckBandBackdrop(outline: outline)
                    .allowsHitTesting(false)
            }
            .clipShape(outline)
            .contentShape(outline)
            .shadow(color: surfaceTokens.bandShadowColor, radius: 5, y: -1)
            .onHover { inside in
                withAnimation(Motion.animation(Motion.hover)) {
                    hoveringBand = inside
                }
            }
        }
        .padding(.horizontal, 14)
    }

    private func cardTransition(peek: CGFloat, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch model.transition {
        case .flipForward, .jump:
            return .asymmetric(
                insertion: .offset(y: -peek).combined(with: .opacity),
                removal: .offset(y: peek).combined(with: .opacity)
            )
        case .flipBackward:
            return .asymmetric(
                insertion: .offset(y: peek).combined(with: .opacity),
                removal: .offset(y: -peek).combined(with: .opacity)
            )
        case .structural, .none:
            return .opacity
        }
    }
}

private struct DeckEdgeView: View {
    let card: DeckBandCard
    let depth: Int
    let fanOnHold: Bool
    let showHint: Bool
    let labelInset: CGFloat
    let cardInset: CGFloat
    let lowerInset: CGFloat?
    let accent: Color
    let tokens: DeckSurfaceTokens
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DeckBandOutline.radius, style: .continuous)
        Button(action: select) {
            label
                .padding(.horizontal, labelInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background {
                    cardSurface(shape: shape)
                        .padding(.horizontal, cardInset)
                        .mask {
                            if let lowerInset {
                                DeckSlotVisibleMask(visibleHeight: WindowStack.peekHeight, lowerInset: lowerInset)
                                    .fill(style: FillStyle(eoFill: true))
                            } else {
                                Rectangle()
                            }
                        }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.992))
        .onHover { inside in
            withAnimation(Motion.animation(Motion.hover)) {
                hovering = inside
            }
        }
        .help(tr("Bring to front", "放到最前"))
        .accessibilityLabel(tr("\(card.app)\(card.title.map { ", \($0)" } ?? ""), card \(depth + 2) in deck",
                               "\(card.app)\(card.title.map { "，\($0)" } ?? "")，牌组第 \(depth + 2) 张"))
    }

    @ViewBuilder
    private func cardSurface(shape: RoundedRectangle) -> some View {
        ZStack {
            shape.fill(tokens.depthShade(depth: depth + 1, hovering: hovering))
            if hovering {
                shape.fill(tokens.hoverTint(accent: accent))
            }
            shape.inset(by: 0.5).strokeBorder(tokens.innerHighlightColor, lineWidth: 0.5)
            shape.strokeBorder(hovering ? accent.opacity(0.65) : tokens.borderColor,
                               lineWidth: hovering ? max(1, tokens.borderWidth) : tokens.borderWidth)
        }
        .shadow(color: tokens.stepShadowColor, radius: depth == 0 ? 4 : 2.5, y: -1.5)
    }

    private var label: some View {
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
            if depth == 0, fanOnHold {
                Text(tr("Hold ⌃⌥ to fan out", "按住 ⌃⌥ 展开"))
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .opacity(showHint ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: WindowStack.peekHeight)
        .opacity(depth == 0 ? 1 : max(0.94 - 0.04 * Double(depth - 1), 0.82))
    }
}

private struct DeckOverflowStrip: View {
    let overflowCount: Int
    let fanOnHold: Bool
    let accent: Color
    let horizontalInset: CGFloat
    let lowerInset: CGFloat
    let tokens: DeckSurfaceTokens
    let openFan: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DeckBandOutline.radius, style: .continuous)
        Button(action: openFan) {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hovering ? accent : .secondary)
                Text(tr("+\(overflowCount) more in deck", "牌组中还有 \(overflowCount) 个窗口"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                if fanOnHold {
                    KeyCap(text: "⌃⌥", size: 9.5)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, horizontalInset + 12)
            .frame(height: WindowStack.overflowHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                ZStack {
                    shape.fill(tokens.overflowFill)
                    if hovering {
                        shape.fill(tokens.hoverTint(accent: accent))
                    }
                    shape.inset(by: 0.5).strokeBorder(tokens.innerHighlightColor, lineWidth: 0.5)
                    shape.strokeBorder(hovering ? accent.opacity(0.65) : tokens.borderColor,
                                       lineWidth: hovering ? max(1, tokens.borderWidth) : tokens.borderWidth)
                }
                .padding(.horizontal, horizontalInset)
                .mask {
                    DeckSlotVisibleMask(visibleHeight: WindowStack.overflowHeight, lowerInset: lowerInset)
                        .fill(style: FillStyle(eoFill: true))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.992))
        .onHover { inside in
            withAnimation(Motion.animation(Motion.hover)) {
                hovering = inside
            }
        }
        .help(tr("Fan out deck", "展开牌组"))
        .accessibilityLabel(tr("+\(overflowCount) more windows in deck, open fan", "牌组中还有 \(overflowCount) 个窗口，展开查看"))
    }
}

/// The band of the deck on screen: a non-activating panel at normal window level, where no tiled
/// window reaches, so floating windows dragged over it stay above it.
@MainActor
final class DeckBandController {
    let model = DeckBandModel()
    private let panel = OverlayPanel(level: .normal)
    private var shown = false
    private var workspace: WorkspaceID?

    init(appearance: StageAppearance? = nil) {
        let host = FirstMouseHostingView(rootView: DeckBandView(model: model).environment(appearance ?? .shared))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// `frame` is in AX coordinates. With `above` given the band goes at that level right above
    /// that window: the simulated desktop of the demo.
    func show(_ cards: [DeckBandCard], allPeekingIDs: [WindowID]? = nil, overflowCount: Int = 0,
              accent: StageColor = StageColor.palette[0], at frame: CGRect,
              above: (level: NSWindow.Level, window: Int)? = nil,
              workspace: WorkspaceID? = nil, animated: Bool = true) {
        let canSlide = shown && self.workspace == workspace
            && model.cards.count == cards.count
            && model.overflowCount == overflowCount
        self.workspace = workspace
        model.update(
            visibleCards: cards,
            allPeekingIDs: allPeekingIDs ?? cards.map(\.id),
            overflowCount: overflowCount,
            accent: accent,
            animated: animated && canSlide
        )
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
