import AppKit
import Observation
import SwiftUI
import WorkspaceCore

@MainActor
@Observable
final class OverviewModel {
    var isOpen = false
    var selected: WorkspaceID?
    @ObservationIgnored var pointerAtOpen: CGPoint?
    var entered = false
    @ObservationIgnored var onSelect: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onCommit: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onCancel: () -> Void = {}
}

struct OverviewView: View {
    let model: StageModel, overview: OverviewModel
    @Environment(StageAppearance.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency

    var body: some View {
        let isDark = colorScheme == .dark, useGlass = appearance.style == .glass && !(appearance.reduceTransparency || envReduceTransparency)
        GeometryReader { geometry in
            let size = geometry.size, selectedIndex = model.cards.firstIndex { $0.id == overview.selected } ?? 0
            let m = Metrics(size: size, count: model.cards.count, selected: selectedIndex)
            let selected = model.cards.indices.contains(selectedIndex) ? model.cards[selectedIndex] : nil
            let row = ForEach(Array(model.cards[m.page].enumerated()), id: \.element.id) { offset, card in
                OverviewCard(card: card, model: model, overview: overview, width: m.cardWidth, height: m.cardHeight,
                             isSelected: card.id == overview.selected, keySize: m.keySize)
                    .position(x: m.centerX(m.page.lowerBound + offset), y: m.rowTop + m.cardHeight / 2)
                    .opacity(overview.entered ? 1 : 0).offset(y: overview.entered || reduceMotion ? 0 : m.cardWidth * 0.16)
                    .scaleEffect(overview.entered || reduceMotion ? 1 : 0.92)
                    .animation(Motion.animation(Motion.select.delay(Double(offset) * Motion.stagger)), value: overview.entered)
            }
            ZStack(alignment: .topLeading) {
                StageBackdropView().onTapGesture { overview.onCancel() }
                beam(metrics: m, x: m.centerX(selectedIndex), tint: selected?.color.color ?? .accentColor, isDark: isDark)
                title(selected, metrics: m, isDark: isDark)
                if useGlass { GlassEffectContainer(spacing: m.gap) { row } } else { row }
                if m.page.count < model.cards.count { paging(metrics: m) }
                hints(metrics: m)
            }.frame(width: size.width, height: size.height)
        }.animation(Motion.animation(Motion.select), value: overview.selected)
    }

    private func beam(metrics m: Metrics, x: CGFloat, tint: Color, isDark: Bool) -> some View {
        let width = m.cardWidth * 1.7, height = m.rowTop + m.cardHeight * 0.55
        let colors: [Color] = isDark
            ? [Color(white: 1, opacity: 0), Color(red: 1, green: 0.96, blue: 0.88, opacity: 0.1), Color(red: 1, green: 0.96, blue: 0.88, opacity: 0.32)]
            : [tint.opacity(0), tint.opacity(0.08), tint.opacity(0.18)]
        return ZStack {
            Trapezoid(topInset: 0.42).fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                .blur(radius: 6).padding(18).drawingGroup().padding(-18)
            Ellipse().fill(RadialGradient(colors: [tint.opacity(isDark ? 0.35 : 0.28), .clear], center: .center, startRadius: 0, endRadius: width * 0.42))
                .frame(width: width * 0.95, height: m.cardWidth * 0.3).blur(radius: 8).padding(24).drawingGroup().padding(-24)
                .offset(y: height / 2 + m.cardHeight * 0.45)
        }.frame(width: width, height: height).position(x: x, y: height / 2).allowsHitTesting(false)
    }

    private func title(_ card: WorkspaceCard?, metrics m: Metrics, isDark: Bool) -> some View {
        VStack(spacing: m.size.width * 0.004) {
            Text(card?.label ?? "").font(.system(size: min(56, max(30, m.size.width * 0.036)), weight: .bold))
                .tracking(-0.5).lineLimit(1).truncationMode(.middle).contentTransition(.opacity)
            Text(card.map { $0.summary(current: $0.id == model.activeID) } ?? "")
                .font(.system(size: min(18, max(13, m.size.width * 0.0115)), weight: .medium))
                .foregroundStyle(.primary.opacity(isDark ? 0.68 : 0.65)).contentTransition(.opacity)
        }.foregroundStyle(.primary).frame(width: m.size.width * 0.9).drawingGroup()
            .position(x: m.size.width / 2, y: m.size.height * 0.15).allowsHitTesting(false)
    }

    private func paging(metrics m: Metrics) -> some View {
        let prev = m.page.lowerBound - 1, next = m.page.upperBound
        return HStack(spacing: 12) {
            Button(tr("Previous page", "上一页"), systemImage: "chevron.left") { overview.onSelect(model.cards[prev].id) }.disabled(prev < 0)
            Text("\(m.page.lowerBound + 1)–\(next) / \(model.cards.count)").font(.callout.monospacedDigit())
            Button(tr("Next page", "下一页"), systemImage: "chevron.right") { overview.onSelect(model.cards[next].id) }.disabled(next == model.cards.count)
        }.labelStyle(.iconOnly).position(x: m.size.width / 2, y: m.rowTop + m.cardHeight + 42)
    }

    private func hints(metrics m: Metrics) -> some View {
        let items = [([" ← ", " → "], tr("Select", "选择")), (["⌥"], tr("Release to switch", "松开切换")), (["esc"], tr("Cancel", "取消"))]
        return HStack(spacing: m.size.width * 0.024) {
            ForEach(items.indices, id: \.self) { idx in
                HStack(spacing: 5) { ForEach(items[idx].0, id: \.self) { KeyCap(text: $0, size: 10) }; Text(items[idx].1) }
            }
        }.font(.system(size: m.keySize * 1.1, weight: .medium)).foregroundStyle(.primary.opacity(0.68))
            .frame(width: m.size.width).position(x: m.size.width / 2, y: m.size.height * 0.92).allowsHitTesting(false)
    }

    struct Metrics {
        let size: CGSize, page: Range<Int>, cardWidth: CGFloat, cardHeight: CGFloat, gap: CGFloat, rowTop: CGFloat, keySize: CGFloat
        init(size: CGSize, count: Int, selected: Int) {
            self.size = size; let available = size.width * 0.89; gap = min(28, max(12, size.width * 0.015))
            let columns = max(1, min(count, max(1, Int((available + gap) / (146 + gap))))), start = selected / columns * columns
            page = start..<min(start + columns, count); cardWidth = min(250, (available - gap * CGFloat(columns - 1)) / CGFloat(columns))
            keySize = min(13, max(11, size.width * 0.0075)); cardHeight = (cardWidth * 0.61).rounded(); rowTop = (size.height - cardHeight) * 0.48
        }
        func centerX(_ index: Int) -> CGFloat {
            (size.width - (CGFloat(page.count) * (cardWidth + gap) - gap)) / 2 + CGFloat(index - page.lowerBound) * (cardWidth + gap) + cardWidth / 2
        }
    }
}

private struct OverviewCard: View {
    let card: WorkspaceCard, model: StageModel, overview: OverviewModel
    let width: CGFloat, height: CGFloat, isSelected: Bool, keySize: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark, pad = max(10, (width * 0.065).rounded()), labelH = (keySize * 2.1).rounded()
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceIcons(card: card, model: model, width: max(0, width - pad * 2), height: max(24, height - pad * 2 - labelH - 10))
                .overlay(alignment: .topLeading) { if let s = model.hotkeys[card.id] { KeyCap(text: s, size: keySize) } }
                .overlay(alignment: .topTrailing) {
                    if card.id == model.activeID { Image(systemName: "checkmark.circle.fill").font(.callout).foregroundStyle(isDark ? Color.white : card.color.color) }
                }
            HStack(spacing: 7) {
                Text(card.label).font(.system(size: keySize * 1.2, weight: .semibold)).lineLimit(1); Spacer(minLength: 0)
                if !card.isEmpty {
                    Text(card.windowCount, format: .number).font(.system(size: keySize, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary.opacity(isDark ? 0.65 : 0.62))
                }
            }.foregroundStyle(.primary).frame(height: labelH)
        }.padding(pad).frame(width: width, height: height)
            .stageSurface(.overviewCard(cornerRadius: max(14, (width * 0.08).rounded()), selected: isSelected, accent: card.color.color))
            .scaleEffect(isSelected ? 1.09 : 1).offset(y: isSelected ? -width * 0.06 : 0).opacity(isSelected ? 1 : 0.90)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside else { return }
                let now = NSEvent.mouseLocation
                if let origin = overview.pointerAtOpen { guard hypot(now.x - origin.x, now.y - origin.y) > 4 else { return }; overview.pointerAtOpen = nil }
                overview.onSelect(card.id)
            }
            .onTapGesture { overview.onCommit(card.id) }
            .accessibilityElement(children: .ignore).accessibilityLabel(card.label)
            .accessibilityValue(card.summary(current: card.id == model.activeID)).accessibilityAction { overview.onCommit(card.id) }
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct Trapezoid: Shape {
    var topInset: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.minX + r.width * topInset, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - r.width * topInset, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath(); return p
    }
}

@MainActor
final class OverviewController {
    let overview = OverviewModel()
    private let panel = OverlayPanel(level: StageLevel.overlay)
    private var orderOutWork: DispatchWorkItem?

    init(model: StageModel, appearance: StageAppearance? = nil) { panel.host(OverviewView(model: model, overview: overview), appearance: appearance) }
    var isOpen: Bool { overview.isOpen }
    var windowNumber: Int { panel.windowNumber }

    func open(on screen: CGRect, selecting id: WorkspaceID?) {
        orderOutWork?.cancel(); panel.place(screen)
        overview.selected = id; overview.entered = false; overview.pointerAtOpen = NSEvent.mouseLocation; overview.isOpen = true
        panel.ignoresMouseEvents = false; panel.alphaValue = 0; panel.orderFrontRegardless(); panel.fade(to: 1, duration: 0.24)
        DispatchQueue.main.async { [weak self] in self?.overview.entered = true }
    }

    func select(_ id: WorkspaceID?) {
        guard overview.isOpen, overview.selected != id else { return }
        overview.pointerAtOpen = NSEvent.mouseLocation; overview.selected = id
    }

    func close() {
        guard overview.isOpen else { return }
        overview.isOpen = false; panel.ignoresMouseEvents = true; panel.fade(to: 0, duration: 0.22)
        orderOutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in if self?.overview.isOpen == false { self?.panel.orderOut(nil) } }
        orderOutWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }
}
