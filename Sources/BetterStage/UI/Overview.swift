import AppKit
import Observation
import SwiftUI
import WorkspaceCore

@MainActor
@Observable
final class OverviewModel {
    var isOpen = false
    var selected: WorkspaceID?
    /// Where the pointer was when the overview opened: cards rising under a pointer that has not
    /// moved since are not hovered on purpose.
    @ObservationIgnored var pointerAtOpen: CGPoint?
    /// False for the first frame after opening, so the cards rise in.
    var entered = false

    @ObservationIgnored var onSelect: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onCommit: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onCancel: () -> Void = {}
}

/// Every workspace in a row on a darkened desktop, with a beam of light on the selected one.
struct OverviewView: View {
    let model: StageModel
    let overview: OverviewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let selectedIndex = model.cards.firstIndex { $0.id == overview.selected } ?? 0
            let metrics = Metrics(size: size, count: model.cards.count, selected: selectedIndex)
            let selected = model.cards.indices.contains(selectedIndex) ? model.cards[selectedIndex] : nil
            ZStack(alignment: .topLeading) {
                backdrop
                    .onTapGesture { overview.onCancel() }
                beam(metrics: metrics, x: metrics.centerX(selectedIndex), tint: selected?.color.color ?? .white)
                title(selected, metrics: metrics)
                ForEach(Array(model.cards[metrics.page].enumerated()), id: \.element.id) { offset, card in
                    OverviewCard(card: card, model: model, overview: overview, width: metrics.cardWidth,
                                 height: metrics.cardHeight, isSelected: card.id == overview.selected, keySize: metrics.keySize)
                        .position(x: metrics.centerX(metrics.page.lowerBound + offset), y: metrics.rowTop + metrics.cardHeight / 2)
                        .opacity(overview.entered ? 1 : 0)
                        .offset(y: overview.entered || reduceMotion ? 0 : metrics.cardWidth * 0.16)
                        .scaleEffect(overview.entered || reduceMotion ? 1 : 0.92)
                        .animation(Motion.animation(Motion.select.delay(Double(offset) * Motion.stagger)), value: overview.entered)
                }
                if metrics.page.count < model.cards.count {
                    paging(metrics: metrics)
                }
                hints(metrics: metrics)
            }
            .frame(width: size.width, height: size.height)
        }
        .animation(Motion.animation(Motion.select), value: overview.selected)
        .environment(\.colorScheme, .dark)
    }

    private var backdrop: some View {
        ZStack {
            VisualEffectBackdrop()
            RadialGradient(colors: [.black.opacity(0.42), .black.opacity(0.82)], center: UnitPoint(x: 0.5, y: 0.42),
                           startRadius: 40, endRadius: 1100)
        }
        .ignoresSafeArea()
    }

    private func beam(metrics: Metrics, x: CGFloat, tint: Color) -> some View {
        let width = metrics.cardWidth * 1.7
        let height = metrics.rowTop + metrics.cardHeight * 0.55
        return ZStack {
            Trapezoid(topInset: 0.42)
                .fill(LinearGradient(colors: [Color(white: 1, opacity: 0), Color(red: 1, green: 0.96, blue: 0.88, opacity: 0.1),
                                              Color(red: 1, green: 0.96, blue: 0.88, opacity: 0.32)],
                                     startPoint: .top, endPoint: .bottom))
                .blur(radius: 6)
                .onGPU(margin: 18)
            // The floor where the light lands.
            Ellipse()
                .fill(RadialGradient(colors: [tint.opacity(0.35), .clear], center: .center, startRadius: 0, endRadius: width * 0.42))
                .frame(width: width * 0.95, height: metrics.cardWidth * 0.3)
                .blur(radius: 8)
                .onGPU(margin: 24)
                .offset(y: height / 2 + metrics.cardHeight * 0.45)
        }
        .frame(width: width, height: height)
        .position(x: x, y: height / 2)
        .allowsHitTesting(false)
    }

    private func title(_ card: WorkspaceCard?, metrics: Metrics) -> some View {
        VStack(spacing: metrics.size.width * 0.004) {
            Text(card?.label ?? "")
                .font(.system(size: min(56, max(30, metrics.size.width * 0.036)), weight: .bold))
                .tracking(-0.5)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
            Text(card.map { $0.summary(current: $0.id == model.activeID) } ?? "")
                .font(.system(size: min(18, max(13, metrics.size.width * 0.0115)), weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .contentTransition(.opacity)
        }
        .foregroundStyle(.white)
        .frame(width: metrics.size.width * 0.9)
        // The cross-fade between names is otherwise drawn by the CPU, on every frame.
        .onGPU(margin: 0)
        .position(x: metrics.size.width / 2, y: metrics.size.height * 0.15)
        .allowsHitTesting(false)
    }

    private func paging(metrics: Metrics) -> some View {
        let previous = metrics.page.lowerBound - 1
        let next = metrics.page.upperBound
        return HStack(spacing: 12) {
            Button(tr("Previous page", "上一页"), systemImage: "chevron.left") { overview.onSelect(model.cards[previous].id) }
                .disabled(previous < 0)
            Text("\(metrics.page.lowerBound + 1)–\(next) / \(model.cards.count)")
                .font(.callout.monospacedDigit())
            Button(tr("Next page", "下一页"), systemImage: "chevron.right") { overview.onSelect(model.cards[next].id) }
                .disabled(next == model.cards.count)
        }
        .labelStyle(.iconOnly)
        .position(x: metrics.size.width / 2, y: metrics.rowTop + metrics.cardHeight + 42)
    }

    private func hints(metrics: Metrics) -> some View {
        HStack(spacing: metrics.size.width * 0.024) {
            hint([" ← ", " → "], tr("Select", "选择"))
            hint(["⌥"], tr("Release to switch", "松开切换"))
            hint(["esc"], tr("Cancel", "取消"))
        }
        .font(.system(size: metrics.keySize * 1.1, weight: .medium))
        .foregroundStyle(.white.opacity(0.62))
        .frame(width: metrics.size.width)
        .position(x: metrics.size.width / 2, y: metrics.size.height * 0.92)
        .allowsHitTesting(false)
    }

    private func hint(_ keys: [String], _ text: String) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { KeyCap(text: $0, tint: .white.opacity(0.22), size: 10) }
            Text(text)
        }
    }

    struct Metrics {
        let size: CGSize
        let page: Range<Int>
        let cardWidth: CGFloat
        let cardHeight: CGFloat
        let gap: CGFloat
        let rowTop: CGFloat
        let keySize: CGFloat

        init(size: CGSize, count: Int, selected: Int) {
            self.size = size
            let available = size.width * 0.89
            gap = min(28, max(12, size.width * 0.015))
            let capacity = max(1, Int((available + gap) / (146 + gap)))
            let columns = max(1, min(count, capacity))
            let start = selected / columns * columns
            page = start..<min(start + columns, count)
            cardWidth = min(250, (available - gap * CGFloat(columns - 1)) / CGFloat(columns))
            keySize = min(13, max(11, size.width * 0.0075))
            cardHeight = (cardWidth * 0.61).rounded()
            rowTop = (size.height - cardHeight) * 0.48
        }

        func centerX(_ index: Int) -> CGFloat {
            let total = CGFloat(page.count) * (cardWidth + gap) - gap
            return (size.width - total) / 2 + CGFloat(index - page.lowerBound) * (cardWidth + gap) + cardWidth / 2
        }
    }
}

private struct OverviewCard: View {
    let card: WorkspaceCard
    let model: StageModel
    let overview: OverviewModel
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let keySize: CGFloat

    var body: some View {
        let pad = max(10, (width * 0.065).rounded())
        let corner = max(14, (width * 0.08).rounded())
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let labelHeight = (keySize * 2.1).rounded()
        let iconHeight = max(24, height - pad * 2 - labelHeight - 10)
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceIcons(card: card, model: model, width: max(0, width - pad * 2), height: iconHeight)
                .overlay(alignment: .topLeading) {
                    if let shortcut = model.hotkeys[card.id] { KeyCap(text: shortcut, size: keySize) }
                }
                .overlay(alignment: .topTrailing) {
                    if card.id == model.activeID {
                        Image(systemName: "checkmark.circle.fill").font(.callout).foregroundStyle(.white)
                    }
                }
            HStack(spacing: 7) {
                Text(card.label)
                    .font(.system(size: keySize * 1.2, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !card.isEmpty {
                    Text(card.windowCount, format: .number)
                        .font(.system(size: keySize, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .foregroundStyle(.white)
            .frame(height: labelHeight)
        }
        .padding(pad)
        .frame(width: width, height: height)
        .background {
            shape.fill(.white.opacity(isSelected ? 0.12 : 0.055))
            if isSelected {
                shape.fill(LinearGradient(colors: [card.color.color.opacity(0.22), card.color.color.opacity(0.06)],
                                          startPoint: .top, endPoint: .bottom))
            }
        }
        .overlay {
            shape.strokeBorder(isSelected ? card.color.color : .white.opacity(0.14), lineWidth: isSelected ? 2 : 0.5)
        }
        .shadow(color: isSelected ? card.color.color.opacity(0.5) : .black.opacity(0.45), radius: isSelected ? 26 : 16,
                y: isSelected ? 0 : 8)
        .scaleEffect(isSelected ? 1.09 : 1)
        .offset(y: isSelected ? -width * 0.06 : 0)
        .opacity(isSelected ? 1 : 0.86)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside else { return }
            let now = NSEvent.mouseLocation
            if let origin = overview.pointerAtOpen {
                guard hypot(now.x - origin.x, now.y - origin.y) > 4 else { return }
                overview.pointerAtOpen = nil
            }
            overview.onSelect(card.id)
        }
        .onTapGesture { overview.onCommit(card.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.label)
        .accessibilityValue(card.summary(current: card.id == model.activeID))
        .accessibilityAction { overview.onCommit(card.id) }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private extension View {
    /// Drawn on the GPU in one pass. Drawn by the CPU, gradients, blurs and fades cost the main
    /// thread on every frame of an animation, enough to drop frames. `margin` leaves room for a
    /// blur, which would be cut off at the view's edges.
    func onGPU(margin: CGFloat) -> some View {
        padding(margin).drawingGroup().padding(-margin)
    }
}


/// A beam of light: narrow at the top, wide where it lands.
struct Trapezoid: Shape {
    /// Share of the width left out on each side at the top.
    var topInset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * topInset, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - rect.width * topInset, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The desktop behind, blurred.
struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .fullScreenUI

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The overview panel, covering the main display below the menu bar's level.
@MainActor
final class OverviewController {
    let overview = OverviewModel()
    private let panel = OverlayPanel(level: StageLevel.overlay)
    private var orderOutWork: DispatchWorkItem?

    init(model: StageModel) {
        let host = FirstMouseHostingView(rootView: OverviewView(model: model, overview: overview))
        host.sizingOptions = []
        panel.contentView = host
    }

    var isOpen: Bool { overview.isOpen }
    var windowNumber: Int { panel.windowNumber }

    /// `screen` is the main display's frame in AX coordinates.
    func open(on screen: CGRect, selecting id: WorkspaceID?) {
        orderOutWork?.cancel()
        panel.place(screen)
        overview.selected = id
        overview.entered = false
        overview.pointerAtOpen = NSEvent.mouseLocation
        overview.isOpen = true
        panel.ignoresMouseEvents = false
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.fade(to: 1, duration: 0.24)
        DispatchQueue.main.async { [weak self] in self?.overview.entered = true }
    }

    func select(_ id: WorkspaceID?) {
        guard overview.isOpen, overview.selected != id else { return }
        overview.pointerAtOpen = NSEvent.mouseLocation
        overview.selected = id
    }

    func close() {
        guard overview.isOpen else { return }
        overview.isOpen = false
        panel.ignoresMouseEvents = true
        panel.fade(to: 0, duration: 0.22)
        orderOutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.overview.isOpen else { return }
            self.panel.orderOut(nil)
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }
}
