import AppKit
import Observation
import SwiftUI
import WorkspaceCore

struct SlotModel: Identifiable, Equatable {
    let id: WindowID
    var rect: CGRect, pid: pid_t, shade: Float = 0
}

struct WorkspaceCard: Identifiable, Equatable {
    let id: WorkspaceID
    var index: Int, label: String, isNamed: Bool, color: StageColor, layout: LayoutMode
    var slots: [SlotModel], windowCount: Int = 0
    var isZoomed: Bool = false, zoomedPID: pid_t? = nil, tuckedCount: Int = 0
    var isEmpty: Bool { windowCount == 0 }

    func summary(current: Bool) -> String {
        let wins = isEmpty ? tr("Empty", "空工作区") : tr(windowCount == 1 ? "1 window" : "\(windowCount) windows", "\(windowCount) 个窗口")
        return wins + " · " + layout.title + (isZoomed ? tr(" · Zoomed", " · 已放大") : "") + (current ? tr(" · current", " · 当前") : "")
    }

    var appPIDs: [pid_t] {
        var seen: Set<pid_t> = []
        return slots.reversed().compactMap { seen.insert($0.pid).inserted ? $0.pid : nil }
    }
}

@MainActor @Observable
final class StageModel {
    var cards: [WorkspaceCard] = []
    var activeID: WorkspaceID?
    var previousID: WorkspaceID?
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }

    func card(_ id: WorkspaceID?) -> WorkspaceCard? { cards.first { $0.id == id } }

    func update(cards: [WorkspaceCard], activeID: WorkspaceID?, previousID: WorkspaceID?, animation: Animation?) {
        if self.previousID != previousID { self.previousID = previousID }
        let apply = {
            if self.cards != cards { self.cards = cards }
            if self.activeID != activeID { self.activeID = activeID }
        }
        if let animation, self.activeID != activeID || self.cards != cards { withAnimation(animation, apply) } else { apply() }
    }
}

extension LayoutMode {
    var title: String { switch self { case .bsp: tr("Tiles", "平铺"); case .stack: tr("Deck", "牌组"); case .float: tr("Free", "自由") } }
    var symbolName: String { switch self { case .bsp: "rectangle.split.2x1"; case .stack: "rectangle.stack"; case .float: "square.on.square" } }
    var subtitle: String {
        switch self {
        case .bsp: tr("Auto-split windows side by side", "窗口自动分屏平铺")
        case .stack: tr("Stack windows like cards with peeking titles", "窗口如卡牌叠放，顶部露出标题")
        case .float: tr("Keep windows at their own size and position", "保持窗口原有大小与位置")
        }
    }
}

struct WorkspaceIcons: View {
    let card: WorkspaceCard, model: StageModel, width: CGFloat, height: CGFloat

    var body: some View {
        let pids = card.appPIDs
        Group {
            if pids.isEmpty {
                let ring = min(max(height * 0.28, 12), 24).rounded()
                Circle().strokeBorder(card.color.color.opacity(0.42), lineWidth: max(1.5, ring * 0.1)).frame(width: ring, height: ring)
            } else {
                let slots = width < 90 ? min(pids.count, 3) : min(pids.count, 4)
                let heightRatio: CGFloat = [0.82, 0.72, 0.64, 0.58][slots - 1]
                let maxCap: CGFloat = [68, 58, 52, 46][slots - 1]
                let size = min(height * heightRatio, width / (CGFloat(slots) * 1.2 - 0.2), maxCap).rounded(.down)
                if size > 0 {
                    let spacing = (size * 0.2).rounded()
                    let fits = max(1, Int((width + spacing) / (size + spacing)))
                    let shown = pids.count > fits ? Array(pids.prefix(max(1, fits - 1))) : pids
                    HStack(spacing: spacing) {
                        ForEach(shown, id: \.self) { pid in
                            if let image = model.icon(pid) {
                                Image(decorative: image, scale: 2).resizable().interpolation(.high).frame(width: size, height: size)
                                    .opacity(card.isZoomed && card.zoomedPID != nil && pid != card.zoomedPID ? 0.68 : 1.0)
                            }
                        }
                        if shown.count < pids.count {
                            Text("+\(pids.count - shown.count)")
                                .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary.opacity(0.85)).frame(minWidth: size, minHeight: size)
                                .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                        }
                    }
                    .shadow(color: .black.opacity(0.22), radius: max(1, size * 0.06), y: max(0.5, size * 0.03))
                }
            }
        }
        .frame(width: width, height: height)
    }
}

struct KeyCap: View {
    let text: String
    var tint: Color?
    var size: CGFloat = 10
    @Environment(StageAppearance.self) private var appearance: StageAppearance?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency

    var body: some View {
        let isDark = colorScheme == .dark
        let reduceTransparency = (appearance?.reduceTransparency ?? false) || envReduceTransparency
        let shape = RoundedRectangle(cornerRadius: max(4, size * 0.38), style: .continuous)
        let fill: AnyShapeStyle = tint.map { AnyShapeStyle($0.gradient) }
            ?? (reduceTransparency
                ? AnyShapeStyle(Color(white: isDark ? 0.24 : 0.96).opacity(isDark ? 0.94 : 0.96))
                : AnyShapeStyle(Color.white.opacity(isDark ? 0.14 : 0.58)))
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(tint == nil ? AnyShapeStyle(.primary.opacity(isDark ? 0.90 : 0.84)) : AnyShapeStyle(.white))
            .padding(.horizontal, max(5, size * 0.48)).padding(.vertical, max(1.5, size * 0.14))
            .background {
                shape.fill(fill)
                    .overlay {
                        if tint == nil {
                            shape.inset(by: 0.5).strokeBorder(Color.white.opacity(isDark ? (reduceTransparency ? 0.12 : 0.14) : 0.72), lineWidth: 0.5)
                        }
                    }
                    .overlay {
                        if tint == nil {
                            shape.strokeBorder(.primary.opacity(isDark ? (reduceTransparency ? 0.18 : 0.20) : 0.14), lineWidth: 0.6)
                        }
                    }
                    .shadow(color: .black.opacity(reduceTransparency ? (isDark ? 0.34 : 0.16) : (isDark ? 0.22 : 0.12)), radius: 0.5, y: reduceTransparency ? 0.8 : 0.6)
            }
    }
}
