import AppKit
import Observation
import SwiftUI
import WorkspaceCore

struct DeckBandCard: Identifiable, Equatable { let id: WindowID; var icon: CGImage? = nil, app: String, title: String? = nil }

enum DeckBandTransition: Equatable {
    case none, flipForward, flipBackward, jump(fromDepth: Int), structural
    static func classify(from oldIDs: [WindowID], to newIDs: [WindowID]) -> DeckBandTransition {
        guard oldIDs != newIDs else { return .none }; guard oldIDs.count == newIDs.count, !oldIDs.isEmpty else { return .structural }
        if oldIDs.count == 1 || oldIDs.dropFirst().elementsEqual(newIDs.dropLast()) { return .flipForward }
        if newIDs.dropFirst().elementsEqual(oldIDs.dropLast()) { return .flipBackward }
        for k in 1..<oldIDs.count where newIDs.starts(with: oldIDs.dropFirst(k + 1)) && Set(oldIDs).subtracting(newIDs).count == 1 { return .jump(fromDepth: k) }
        return .structural
    }
}

@MainActor @Observable
final class DeckBandModel {
    var cards: [DeckBandCard] = []
    var overflowCount = 0
    var accent: StageColor = StageColor.palette[0]
    var fanOnHold = false
    var transition: DeckBandTransition = .none
    @ObservationIgnored var onSelect: (WindowID) -> Void = { _ in }
    @ObservationIgnored var onOpenFan: () -> Void = {}
    @ObservationIgnored private var lastPeekingIDs: [WindowID] = []

    func update(_ cards: [DeckBandCard], animated: Bool) { update(visibleCards: cards, allPeekingIDs: cards.map(\.id), overflowCount: 0, accent: accent, animated: animated) }
    func update(visibleCards: [DeckBandCard], allPeekingIDs: [WindowID], overflowCount: Int, accent: StageColor, animated: Bool) {
        let kind = DeckBandTransition.classify(from: lastPeekingIDs, to: allPeekingIDs)
        guard cards != visibleCards || self.overflowCount != overflowCount || self.accent != accent || kind != .none else { return }
        lastPeekingIDs = allPeekingIDs; transition = kind; let animate = animated && !Motion.reduceMotion && kind != .none && kind != .structural
        if self.accent != accent { self.accent = accent }
        withAnimation(animate ? Motion.deckFlip : nil) { if cards != visibleCards { cards = visibleCards }; if self.overflowCount != overflowCount { self.overflowCount = overflowCount } }
    }
}

struct DeckBandOutline: Shape {
    let count: Int, hasOverflow: Bool; static let radius: CGFloat = 13, overlap: CGFloat = 12
    init(count: Int, hasOverflow: Bool = false) { self.count = count; self.hasOverflow = hasOverflow }
    func inset(at depth: Int, width: CGFloat) -> CGFloat { CGFloat(min(depth, 4)) * min(12, width * 0.023) }
    func path(in rect: CGRect) -> Path {
        let peek = WindowStack.peekHeight, shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous); var path = Path()
        for depth in 0..<count {
            let slot = CGRect(x: rect.minX, y: rect.maxY - CGFloat(depth + 1) * peek, width: rect.width, height: peek + (depth == 0 ? 0 : Self.overlap))
            path.addPath(shape.path(in: slot.insetBy(dx: inset(at: depth, width: rect.width), dy: 0)))
        }
        if hasOverflow {
            let r = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: WindowStack.overflowHeight + (count > 0 ? Self.overlap : 0))
            path.addPath(shape.path(in: r.insetBy(dx: inset(at: count, width: rect.width), dy: 0)))
        }
        return path
    }
}

private struct DeckSlotVisibleMask: Shape {
    let visibleHeight: CGFloat, lowerInset: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(); path.addRect(rect)
        path.addPath(RoundedRectangle(cornerRadius: DeckBandOutline.radius, style: .continuous).path(in: CGRect(x: rect.minX + lowerInset, y: rect.minY + visibleHeight, width: max(0, rect.width - 2 * lowerInset), height: rect.height)))
        return path
    }
}

private struct DeckBandSurfaceModifier: ViewModifier {
    let fill: Color, hovering: Bool, accent: Color, inset: CGFloat, visibleHeight: CGFloat, lowerInset: CGFloat?, tokens: DeckSurfaceTokens
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DeckBandOutline.radius, style: .continuous)
        content.background {
            ZStack {
                shape.fill(fill); if hovering { shape.fill(tokens.hoverTint(accent: accent)) }
                shape.inset(by: 0.5).strokeBorder(tokens.innerHighlightColor, lineWidth: 0.5)
                shape.strokeBorder(hovering ? accent.opacity(0.65) : tokens.borderColor, lineWidth: hovering ? max(1, tokens.borderWidth) : tokens.borderWidth)
            }.shadow(color: tokens.stepShadowColor, radius: lowerInset == nil ? 4 : 2.5, y: -1.5).padding(.horizontal, inset).mask {
                if let lowerInset { DeckSlotVisibleMask(visibleHeight: visibleHeight, lowerInset: lowerInset).fill(style: FillStyle(eoFill: true)) } else { Rectangle() }
            }
        }.contentShape(Rectangle())
    }
}

struct DeckBandView: View {
    let model: DeckBandModel
    @Environment(StageAppearance.self) private var appearance; @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency; @Environment(\.colorSchemeContrast) private var envContrast
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion; @State private var hoveringBand = false
    private var tokens: DeckSurfaceTokens {
        let rt = appearance.reduceTransparency || envReduceTransparency
        return DeckSurfaceTokens(isDark: colorScheme == .dark, reduceTransparency: rt, increaseContrast: appearance.increaseContrast || envContrast == .increased, isGlass: appearance.style == .glass && !rt)
    }

    var body: some View {
        let cards = Array(model.cards.enumerated()), peek = WindowStack.peekHeight, hasOverflow = model.overflowCount > 0, topOffset: CGFloat = hasOverflow ? WindowStack.overflowHeight : 0
        let outline = DeckBandOutline(count: cards.count, hasOverflow: hasOverflow), t = tokens, reduceMotion = Motion.reduceMotion || envReduceMotion
        GeometryReader { geometry in
            let width = geometry.size.width, labelInset = outline.inset(at: max(cards.count - 1, 0), width: width) + 12
            ZStack(alignment: .top) {
                if hasOverflow {
                    DeckOverflowStrip(overflowCount: model.overflowCount, fanOnHold: model.fanOnHold, accent: model.accent.color, horizontalInset: outline.inset(at: cards.count, width: width),
                                      lowerInset: outline.inset(at: max(cards.count - 1, 0), width: width), tokens: t, openFan: model.onOpenFan)
                        .frame(height: WindowStack.overflowHeight + (cards.isEmpty ? 0 : DeckBandOutline.overlap)).zIndex(-Double(cards.count))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                }
                ForEach(cards, id: \.element.id) { depth, card in
                    DeckEdgeView(card: card, depth: depth, fanOnHold: model.fanOnHold, showHint: hoveringBand, labelInset: labelInset, cardInset: outline.inset(at: depth, width: width),
                                 lowerInset: depth > 0 ? outline.inset(at: depth - 1, width: width) : nil, accent: model.accent.color, tokens: t) { model.onSelect(card.id) }
                        .frame(height: peek + (depth == 0 ? 0 : DeckBandOutline.overlap)).offset(y: topOffset + CGFloat(cards.count - 1 - depth) * peek).zIndex(-Double(depth))
                        .transition(cardTransition(peek: peek, reduceMotion: reduceMotion))
                }
            }.frame(width: width, height: geometry.size.height, alignment: .top).background { DeckBandBackdrop(outline: outline).allowsHitTesting(false) }
                .clipShape(outline).contentShape(outline).shadow(color: t.bandShadowColor, radius: 5, y: -1)
                .onHover { inside in withAnimation(Motion.animation(Motion.hover)) { hoveringBand = inside } }
        }.padding(.horizontal, 14)
    }

    private func cardTransition(peek: CGFloat, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch model.transition {
        case .flipForward, .jump: return .asymmetric(insertion: .offset(y: -peek).combined(with: .opacity), removal: .offset(y: peek).combined(with: .opacity))
        case .flipBackward: return .asymmetric(insertion: .offset(y: peek).combined(with: .opacity), removal: .offset(y: -peek).combined(with: .opacity))
        case .structural, .none: return .opacity
        }
    }
}

private struct DeckEdgeView: View {
    let card: DeckBandCard, depth: Int, fanOnHold: Bool, showHint: Bool, labelInset: CGFloat, cardInset: CGFloat, lowerInset: CGFloat?, accent: Color, tokens: DeckSurfaceTokens, select: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: select) {
            HStack(spacing: 7) {
                if let icon = card.icon { Image(decorative: icon, scale: 4).resizable().frame(width: 16, height: 16) }
                Text(card.app).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1)
                if let title = card.title, !title.isEmpty, title != card.app {
                    Text("·").font(.system(size: 12, weight: .bold)).foregroundStyle(.tertiary)
                    Text(title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if depth == 0, fanOnHold, !hovering {
                    Text(tr("Hold ⌃⌥ to fan out", "按住 ⌃⌥ 展开")).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.secondary).lineLimit(1).opacity(showHint ? 1 : 0).allowsHitTesting(false)
                }
                if hovering {
                    Image(systemName: "arrow.up.to.line")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .allowsHitTesting(false)
                }
            }.frame(height: WindowStack.peekHeight).opacity(depth == 0 ? 1 : max(0.94 - 0.04 * Double(depth - 1), 0.82)).padding(.horizontal, labelInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .modifier(DeckBandSurfaceModifier(fill: tokens.depthShade(depth: depth + 1, hovering: hovering), hovering: hovering, accent: accent, inset: cardInset, visibleHeight: WindowStack.peekHeight, lowerInset: lowerInset, tokens: tokens))
        }.buttonStyle(PressableStyle(scale: 0.992)).onHover { inside in withAnimation(Motion.animation(Motion.hover)) { hovering = inside } }.help(tr("Bring to front", "放到最前"))
            .accessibilityLabel(tr("\(card.app)\(card.title.map { ", \($0)" } ?? ""), card \(depth + 2) in deck", "\(card.app)\(card.title.map { "，\($0)" } ?? "")，牌组第 \(depth + 2) 张"))
    }
}

private struct DeckOverflowStrip: View {
    let overflowCount: Int, fanOnHold: Bool, accent: Color, horizontalInset: CGFloat, lowerInset: CGFloat, tokens: DeckSurfaceTokens, openFan: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: openFan) {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.stack").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(hovering ? accent : .secondary)
                Text(tr("+\(overflowCount) more in deck", "牌组中还有 \(overflowCount) 个窗口")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                if fanOnHold { KeyCap(text: "⌃⌥", size: 9.5) }; Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(hovering ? AnyShapeStyle(accent) : AnyShapeStyle(.tertiary))
            }.padding(.horizontal, horizontalInset + 12).frame(height: WindowStack.overflowHeight).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .modifier(DeckBandSurfaceModifier(fill: tokens.overflowFill, hovering: hovering, accent: accent, inset: horizontalInset, visibleHeight: WindowStack.overflowHeight, lowerInset: lowerInset, tokens: tokens))
        }.buttonStyle(PressableStyle(scale: 0.992)).onHover { inside in withAnimation(Motion.animation(Motion.hover)) { hovering = inside } }.help(tr("Fan out deck", "展开牌组"))
            .accessibilityLabel(tr("+\(overflowCount) more windows in deck, open fan", "牌组中还有 \(overflowCount) 个窗口，展开查看"))
    }
}

@MainActor
final class DeckBandController {
    let model = DeckBandModel(); private let panel = OverlayPanel(level: .normal); private var shown = false, workspace: WorkspaceID?
    init(appearance: StageAppearance? = nil) { panel.host(DeckBandView(model: model), appearance: appearance) }
    func show(_ cards: [DeckBandCard], allPeekingIDs: [WindowID]? = nil, overflowCount: Int = 0, accent: StageColor = StageColor.palette[0],
              at frame: CGRect, above: (level: NSWindow.Level, window: Int)? = nil, workspace: WorkspaceID? = nil, animated: Bool = true) {
        let canSlide = shown && self.workspace == workspace && model.cards.count == cards.count && model.overflowCount == overflowCount; self.workspace = workspace
        model.update(visibleCards: cards, allPeekingIDs: allPeekingIDs ?? cards.map(\.id), overflowCount: overflowCount, accent: accent, animated: animated && canSlide)
        panel.place(frame); guard !shown else { return }; shown = true; panel.alphaValue = 0; panel.orderFrontRegardless()
        if let above { panel.level = above.level; panel.order(.above, relativeTo: above.window) }; panel.fade(to: 1, duration: 0.2)
    }
    func hide() { if shown { shown = false; panel.orderOut(nil) } }
}
