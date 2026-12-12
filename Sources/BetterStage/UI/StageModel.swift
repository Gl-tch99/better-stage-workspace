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
    var isEmpty: Bool { windowCount == 0 }

    func summary(current: Bool) -> String {
        let wins = isEmpty ? tr("Empty", "空工作区") : tr(windowCount == 1 ? "1 window" : "\(windowCount) windows", "\(windowCount) 个窗口")
        return wins + " · " + layout.title + (current ? tr(" · current", " · 当前") : "")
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
    var hotkeys: [WorkspaceID: String] = [:]
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }

    func card(_ id: WorkspaceID?) -> WorkspaceCard? { cards.first { $0.id == id } }

    func update(cards: [WorkspaceCard], activeID: WorkspaceID?, previousID: WorkspaceID?,
                hotkeys: [WorkspaceID: String], animation: Animation?) {
        if self.hotkeys != hotkeys { self.hotkeys = hotkeys }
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

struct WorkspaceMiniMap: View {
    let card: WorkspaceCard, model: StageModel, width: CGFloat, height: CGFloat
    var compact = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let canvasRadius: CGFloat = compact ? 7 : 10
        let canvasShape = RoundedRectangle(cornerRadius: canvasRadius, style: .continuous)
        let pad: CGFloat = compact ? 4 : 6
        let innerW = max(1, width - pad * 2)
        let innerH = max(1, height - pad * 2)

        ZStack {
            canvasShape.fill(isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.04))
            canvasShape.strokeBorder((isDark ? Color.white : .black).opacity(isDark ? 0.08 : 0.07), lineWidth: 0.5)

            if card.slots.isEmpty {
                if card.appPIDs.isEmpty {
                    let ring = min(max(innerH * 0.34, 12), compact ? 18 : 24).rounded()
                    RoundedRectangle(cornerRadius: max(3, canvasRadius - 3), style: .continuous)
                        .strokeBorder(card.color.color.opacity(isDark ? 0.24 : 0.22), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .frame(width: max(8, innerW - 4), height: max(8, innerH - 4))
                    ZStack {
                        Circle().strokeBorder(card.color.color.opacity(0.45), lineWidth: max(1.25, ring * 0.09))
                        Circle().fill(card.color.color.opacity(0.65)).frame(width: max(3, ring * 0.28), height: max(3, ring * 0.28))
                    }
                    .frame(width: ring, height: ring)
                } else {
                    WorkspaceIcons(card: card, model: model, width: innerW, height: innerH)
                }
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(card.slots.enumerated()), id: \.offset) { _, slot in
                        miniTile(slot: slot, in: CGSize(width: innerW, height: innerH), isDark: isDark)
                    }
                }
                .frame(width: innerW, height: innerH, alignment: .topLeading)
            }
        }
        .frame(width: max(1, width), height: max(1, height))
        .clipShape(canvasShape)
    }

    @ViewBuilder
    private func miniTile(slot: SlotModel, in size: CGSize, isDark: Bool) -> some View {
        let nx = min(max(slot.rect.minX, 0), 1)
        let ny = min(max(slot.rect.minY, 0), 1)
        let maxX = min(max(slot.rect.maxX, nx), 1)
        let maxY = min(max(slot.rect.maxY, ny), 1)
        let inset: CGFloat = compact ? 1.0 : 1.5
        let rawW = (maxX - nx) * size.width
        let rawH = (maxY - ny) * size.height
        let tileW = max(8, rawW - inset * 2)
        let tileH = max(8, rawH - inset * 2)
        let tileX = nx * size.width + (rawW - tileW) / 2
        let tileY = ny * size.height + (rawH - tileH) / 2
        let tileRadius: CGFloat = compact ? 3.5 : 5.5
        let tileShape = RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
        let shade = Double(min(max(slot.shade, 0), 0.7))
        let fillWhite = isDark ? max(0.14, 0.28 - shade * 0.22) : max(0.76, 0.99 - shade * 0.24)
        let borderOpacity = isDark ? max(0.08, 0.20 - shade * 0.15) : max(0.08, 0.16 - shade * 0.08)
        let iconSide = min(min(tileW, tileH) * 0.58, compact ? 22 : 34).rounded(.down)

        ZStack {
            tileShape.fill(Color(white: fillWhite))
            if tileH >= 22 {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill((isDark ? Color.white : Color.black).opacity(isDark ? 0.08 : 0.04))
                        .frame(height: compact ? 4 : 5.5)
                    Spacer(minLength: 0)
                }
                .clipShape(tileShape)
            }
            if min(tileW, tileH) >= 14, iconSide >= 8, let image = model.icon(slot.pid) {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSide, height: iconSide)
                    .shadow(color: .black.opacity(isDark ? 0.28 : 0.14), radius: max(0.5, iconSide * 0.06), y: 0.5)
            }
            tileShape.strokeBorder((isDark ? Color.white : Color.black).opacity(borderOpacity), lineWidth: 0.5)
        }
        .frame(width: tileW, height: tileH)
        .shadow(color: .black.opacity(isDark ? 0.30 : 0.10), radius: compact ? 1.5 : 2.5, y: 1)
        .offset(x: tileX, y: tileY)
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: max(4, size * 0.38), style: .continuous)
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(tint == nil ? AnyShapeStyle(.primary.opacity(isDark ? 0.90 : 0.84)) : AnyShapeStyle(.white))
            .padding(.horizontal, max(5, size * 0.48)).padding(.vertical, max(1.5, size * 0.14))
            .background {
                shape.fill(tint.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(Color(white: isDark ? 0.24 : 0.96).opacity(isDark ? 0.86 : 0.92)))
                    .overlay {
                        if tint == nil {
                            shape.inset(by: 0.5).strokeBorder(Color.white.opacity(isDark ? 0.12 : 0.72), lineWidth: 0.5)
                        }
                    }
                    .overlay {
                        if tint == nil {
                            shape.strokeBorder(.primary.opacity(isDark ? 0.18 : 0.14), lineWidth: 0.6)
                        }
                    }
                    .shadow(color: .black.opacity(isDark ? 0.34 : 0.16), radius: 0.5, y: 0.8)
            }
    }
}
