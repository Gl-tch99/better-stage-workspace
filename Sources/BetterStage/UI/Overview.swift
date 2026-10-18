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

    @ObservationIgnored var onHover: (WorkspaceID) -> Void = { _ in }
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
            let metrics = Metrics(size: size, count: model.cards.count, aspect: model.aspect)
            let selectedIndex = model.cards.firstIndex { $0.id == overview.selected } ?? 0
            let selected = model.cards.indices.contains(selectedIndex) ? model.cards[selectedIndex] : nil
            ZStack(alignment: .topLeading) {
                backdrop
                    .onTapGesture { overview.onCancel() }
                beam(metrics: metrics, x: metrics.centerX(selectedIndex), tint: selected?.color.color ?? .white)
                title(selected, metrics: metrics)
                ForEach(Array(model.cards.enumerated()), id: \.element.id) { offset, card in
                    OverviewCard(card: card, model: model, overview: overview, width: metrics.cardWidth,
                                 isSelected: card.id == overview.selected, keySize: metrics.keySize, iconSize: metrics.iconSize)
                        .position(x: metrics.centerX(offset), y: metrics.rowTop + metrics.cardHeight / 2)
                        .opacity(overview.entered ? 1 : 0)
                        .offset(y: overview.entered || reduceMotion ? 0 : metrics.cardWidth * 0.16)
                        .scaleEffect(overview.entered || reduceMotion ? 1 : 0.92)
                        .animation(Motion.animation(Motion.select.delay(Double(offset) * Motion.stagger)), value: overview.entered)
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
        let height = metrics.rowTop + metrics.thumbHeight * 0.55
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
                .offset(y: height / 2 + metrics.thumbHeight * 0.45)
        }
        .frame(width: width, height: height)
        .position(x: x, y: height / 2)
        .allowsHitTesting(false)
    }

    private func title(_ card: WorkspaceCard?, metrics: Metrics) -> some View {
        VStack(spacing: metrics.size.width * 0.004) {
            Text(card?.label ?? "")
                .font(.system(size: metrics.size.width * 0.036, weight: .bold))
                .tracking(-0.5)
                .contentTransition(.opacity)
            Text(card.map(subtitle) ?? "")
                .font(.system(size: metrics.size.width * 0.0115, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .contentTransition(.opacity)
        }
        .foregroundStyle(.white)
        .frame(width: metrics.size.width)
        // The cross-fade between names is otherwise drawn by the CPU, on every frame.
        .onGPU(margin: 0)
        .position(x: metrics.size.width / 2, y: metrics.size.height * 0.15)
        .allowsHitTesting(false)
    }

    private func subtitle(_ card: WorkspaceCard) -> String {
        let windows = card.isEmpty ? tr("Empty", "空工作区")
            : tr(card.windowCount == 1 ? "1 window · \(card.layout.title)" : "\(card.windowCount) windows · \(card.layout.title)",
                 "\(card.windowCount) 个窗口 · \(card.layout.title)")
        return windows + (card.id == model.activeID ? tr(" · current", " · 当前") : "")
    }

    private func hints(metrics: Metrics) -> some View {
        HStack(spacing: metrics.size.width * 0.024) {
            hint([" ← ", " → "], tr("Select", "选择"))
            hint(["⌥"], tr("Release to go", "松开前往"))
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
        let count: Int
        let cardWidth: CGFloat
        let gap: CGFloat
        let thumbHeight: CGFloat
        let rowTop: CGFloat
        let keySize: CGFloat
        let iconSize: CGFloat

        init(size: CGSize, count: Int, aspect: CGFloat) {
            self.size = size
            self.count = max(count, 1)
            gap = size.width * 0.02
            cardWidth = min(size.width * 0.164, (size.width * 0.9 - gap * CGFloat(self.count - 1)) / CGFloat(self.count))
            thumbHeight = cardWidth / max(aspect, 0.3)
            rowTop = size.height * 0.37
            keySize = max(10, size.width * 0.0075)
            iconSize = (keySize * 1.9).rounded()
        }

        /// Preview, name and the row of app icons.
        var cardHeight: CGFloat { thumbHeight + 10 + keySize * 2.2 + 10 + iconSize }

        func centerX(_ i: Int) -> CGFloat {
            let total = CGFloat(count) * cardWidth + CGFloat(count - 1) * gap
            return (size.width - total) / 2 + CGFloat(i) * (cardWidth + gap) + cardWidth / 2
        }
    }
}

private struct OverviewCard: View {
    let card: WorkspaceCard
    let model: StageModel
    let overview: OverviewModel
    let width: CGFloat
    let isSelected: Bool
    let keySize: CGFloat
    let iconSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceThumb(card: card, model: model, width: width, corner: width * 0.06)
                .overlay {
                    RoundedRectangle(cornerRadius: width * 0.06, style: .continuous)
                        .strokeBorder(isSelected ? card.color.color : .white.opacity(0.12), lineWidth: isSelected ? 2.5 : 0.5)
                }
                .shadow(color: isSelected ? card.color.color.opacity(0.6) : .black.opacity(0.55), radius: isSelected ? 26 : 18,
                        y: isSelected ? 0 : 10)
            HStack(spacing: 7) {
                KeyCap(text: model.hotkeys[card.id] ?? "\(card.index)", tint: isSelected ? card.color.color : nil, size: keySize)
                Text(card.label)
                    .font(.system(size: keySize * 1.2, weight: .semibold))
                    .lineLimit(1)
                if card.id == model.activeID {
                    Text(tr("current", "当前"))
                        .font(.system(size: keySize * 0.9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 0)
                if !card.isEmpty {
                    Text(card.windowCount, format: .number)
                        .font(.system(size: keySize, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .foregroundStyle(.white)
            .frame(width: width)
            AppIconRow(pids: card.appPIDs, icon: model.icon, size: iconSize, width: width)
        }
        .scaleEffect(isSelected ? 1.12 : 1)
        .offset(y: isSelected ? -width * 0.08 : 0)
        .opacity(isSelected ? 1 : 0.62)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside else { return }
            let now = NSEvent.mouseLocation
            if let origin = overview.pointerAtOpen {
                guard hypot(now.x - origin.x, now.y - origin.y) > 4 else { return }
                overview.pointerAtOpen = nil
            }
            overview.onHover(card.id)
        }
        .onTapGesture { overview.onCommit(card.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.label)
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

/// The apps with windows in a workspace, front first; those that do not fit are counted.
private struct AppIconRow: View {
    let pids: [pid_t]
    let icon: (pid_t) -> CGImage?
    let size: CGFloat
    let width: CGFloat

    var body: some View {
        let spacing = (size * 0.2).rounded()
        let fits = max(1, Int((width + spacing) / (size + spacing)))
        let shown = pids.count > fits ? Array(pids.prefix(fits - 1)) : pids
        HStack(spacing: spacing) {
            ForEach(shown, id: \.self) { pid in
                if let image = icon(pid) {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size, height: size)
                }
            }
            if shown.count < pids.count {
                Text("+\(pids.count - shown.count)")
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(minWidth: size, minHeight: size)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            }
        }
        // The row keeps its height when empty, so every preview stays on the same line.
        .frame(width: width, height: size, alignment: .leading)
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
    private let model: StageModel
    private var orderOutWork: DispatchWorkItem?

    func retext() {
        (panel.contentView as? FirstMouseHostingView<OverviewView>)?.rootView = OverviewView(model: model, overview: overview)
    }

    init(model: StageModel) {
        self.model = model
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
