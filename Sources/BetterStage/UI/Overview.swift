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
        let isDark = colorScheme == .dark, useGlass = !(appearance.reduceTransparency || envReduceTransparency)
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
                StageBackdropView(accent: selected?.color.color).onTapGesture { overview.onCancel() }
                ambientGlow(metrics: m, x: m.centerX(selectedIndex), tint: selected?.color.color ?? .accentColor, isDark: isDark)
                title(selected, metrics: m, isDark: isDark)
                if useGlass { GlassEffectContainer(spacing: m.gap) { row } } else { row }
                if m.page.count < model.cards.count { paging(metrics: m) }
                hints(metrics: m, isDark: isDark)
            }.frame(width: size.width, height: size.height)
        }.animation(Motion.animation(Motion.select), value: overview.selected)
    }

    private func ambientGlow(metrics m: Metrics, x: CGFloat, tint: Color, isDark: Bool) -> some View {
        let width = m.cardWidth * 2.1, height = m.cardHeight * 1.9
        return ZStack {
            Ellipse()
                .fill(RadialGradient(
                    colors: [tint.opacity(isDark ? 0.30 : 0.22), tint.opacity(isDark ? 0.08 : 0.05), .clear],
                    center: .center, startRadius: 0, endRadius: width * 0.48
                ))
                .frame(width: width, height: height)
                .blur(radius: 16)
        }
        .frame(width: width, height: height)
        .position(x: x, y: m.rowTop + m.cardHeight * 0.48)
        .allowsHitTesting(false)
    }

    private func title(_ card: WorkspaceCard?, metrics m: Metrics, isDark: Bool) -> some View {
        let tint = card?.color.color ?? .accentColor
        return VStack(spacing: max(8, m.size.width * 0.007)) {
            HStack(spacing: 12) {
                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                    .shadow(color: tint.opacity(0.75), radius: 6)
                Text(card?.label ?? "")
                    .font(.system(size: min(52, max(28, m.size.width * 0.034)), weight: .bold))
                    .tracking(-0.5)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
            }
            if let card {
                HStack(spacing: 7) {
                    Image(systemName: card.isZoomed ? "arrow.up.left.and.arrow.down.right" : card.layout.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(card.summary(current: card.id == model.activeID))
                        .font(.system(size: min(14, max(12, m.size.width * 0.0095)), weight: .medium))
                        .foregroundStyle(.primary.opacity(isDark ? 0.80 : 0.74))
                        .contentTransition(.opacity)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 5)
                .background(.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(isDark ? 0.14 : 0.10), lineWidth: 0.5))
            }
        }
        .foregroundStyle(.primary)
        .frame(width: m.size.width * 0.9)
        .drawingGroup()
        .position(x: m.size.width / 2, y: m.size.height * 0.15)
        .allowsHitTesting(false)
    }

    private func paging(metrics m: Metrics) -> some View {
        let prev = m.page.lowerBound - 1, next = m.page.upperBound
        return HStack(spacing: 10) {
            Button(tr("Previous page", "上一页"), systemImage: "chevron.left") { overview.onSelect(model.cards[prev].id) }
                .disabled(prev < 0)
            Text("\(m.page.lowerBound + 1)–\(next) / \(model.cards.count)")
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
            Button(tr("Next page", "下一页"), systemImage: "chevron.right") { overview.onSelect(model.cards[next].id) }
                .disabled(next == model.cards.count)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .stageSurface(.toast)
        .position(x: m.size.width / 2, y: m.rowTop + m.cardHeight + 44)
    }

    private func hints(metrics m: Metrics, isDark: Bool) -> some View {
        let items = [(["←", "→"], tr("Select", "选择")), (["⌥"], tr("Release to switch", "松开切换")), (["esc"], tr("Cancel", "取消"))]
        return HStack(spacing: 14) {
            ForEach(items.indices, id: \.self) { idx in
                if idx > 0 {
                    Rectangle().fill(.primary.opacity(isDark ? 0.16 : 0.14)).frame(width: 1, height: 12)
                }
                HStack(spacing: 5) {
                    ForEach(items[idx].0, id: \.self) { KeyCap(text: $0, size: 10) }
                    Text(items[idx].1)
                }
            }
        }
        .font(.system(size: max(11, m.keySize * 0.96), weight: .medium))
        .foregroundStyle(.primary.opacity(isDark ? 0.78 : 0.72))
        .padding(.horizontal, 16).padding(.vertical, 7)
        .stageSurface(.toast)
        .position(x: m.size.width / 2, y: m.size.height * 0.91)
        .allowsHitTesting(false)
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
        let isDark = colorScheme == .dark, pad = max(9, (width * 0.058).rounded()), labelH = (keySize * 2.0).rounded()
        let innerW = max(0, width - pad * 2), mapH = max(28, height - pad * 2 - labelH - 8)
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceIcons(card: card, model: model, width: innerW, height: mapH)
                .overlay(alignment: .topLeading) {
                    if card.isZoomed {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: max(8, keySize * 0.72), weight: .bold))
                            Text(tr("Zoomed", "已放大"))
                                .font(.system(size: max(9, keySize * 0.78), weight: .semibold))
                        }
                        .foregroundStyle(isDark ? Color.white : card.color.color)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(card.color.color.opacity(isDark ? 0.30 : 0.18), in: Capsule())
                        .padding(2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if card.id == model.activeID {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: max(12, keySize * 1.15), weight: .semibold))
                            .foregroundStyle(isDark ? Color.white : card.color.color)
                            .padding(2)
                    }
                }
            HStack(spacing: 6) {
                Circle().fill(card.color.color).frame(width: 7, height: 7)
                Text(card.label).font(.system(size: keySize * 1.15, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: card.isZoomed ? "arrow.up.left.and.arrow.down.right" : card.layout.symbolName)
                    .font(.system(size: max(9, keySize * 0.85), weight: .semibold))
                    .foregroundStyle(card.isZoomed ? AnyShapeStyle(card.color.color) : AnyShapeStyle(.secondary))
                if !card.isEmpty {
                    Text(card.windowCount, format: .number)
                        .font(.system(size: max(9, keySize * 0.88), weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary.opacity(isDark ? 0.78 : 0.70))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(.primary.opacity(isDark ? 0.12 : 0.07), in: Capsule())
                }
            }.foregroundStyle(.primary).frame(height: labelH)
        }.padding(pad).frame(width: width, height: height)
            .stageSurface(.overviewCard(cornerRadius: max(14, (width * 0.08).rounded()), selected: isSelected, accent: card.color.color))
            .scaleEffect(isSelected ? 1.08 : 1).offset(y: isSelected ? -width * 0.055 : 0).opacity(isSelected ? 1 : 0.90)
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
