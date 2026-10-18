import AppKit
import Observation
import SwiftUI
import WorkspaceCore

struct SlotModel: Identifiable, Equatable {
    let id: WindowID
    /// Window frame normalized to the workspace's available area, top-left origin.
    var rect: CGRect
    var pid: pid_t
    var status: CaptureStatus
    /// How far the window lies back in the shade: the cards behind a deck's front one.
    var shade: Float = 0
}

/// One workspace as every surface shows it: the shelf, the overview and the menu bar panel.
struct WorkspaceCard: Identifiable, Equatable {
    let id: WorkspaceID
    var index: Int
    /// The configured name; else the front window's app; else "Workspace N".
    var label: String
    var isNamed: Bool
    var color: StageColor
    var layout: LayoutMode
    /// Back to front.
    var slots: [SlotModel]
    /// Windows floating above a tiling layout.
    var floatingCount: Int = 0

    var windowCount: Int { slots.count }
    var isEmpty: Bool { slots.isEmpty }
    /// Apps with windows here, the one in front first, each once.
    var appPIDs: [pid_t] {
        var seen: Set<pid_t> = []
        return slots.reversed().compactMap { seen.insert($0.pid).inserted ? $0.pid : nil }
    }
}

/// Shared by every surface that shows workspaces. Changes only when membership, layout or the
/// active workspace change; live frames bypass it entirely through `PreviewHub`.
@MainActor
@Observable
final class StageModel {
    var cards: [WorkspaceCard] = []
    var activeID: WorkspaceID?
    var previousID: WorkspaceID?
    /// Width over height of the window area.
    var aspect: CGFloat = 1.6
    /// Window corner radius in screen points, scaled down with each preview.
    var windowCorner: CGFloat = 14
    /// Width of the window area in points, to scale corner radii.
    var areaWidth: CGFloat = 1500
    var wallpaper: CGImage?
    /// The switch hotkey of each workspace, shown on its card.
    var hotkeys: [WorkspaceID: String] = [:]

    @ObservationIgnored let hub: PreviewHub
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }

    init(hub: PreviewHub) {
        self.hub = hub
    }

    func card(_ id: WorkspaceID?) -> WorkspaceCard? {
        cards.first { $0.id == id }
    }

    /// Writes only what changed so SwiftUI does not re-evaluate unrelated views.
    func update(cards: [WorkspaceCard], activeID: WorkspaceID?, previousID: WorkspaceID?, aspect: CGFloat, areaWidth: CGFloat,
                hotkeys: [WorkspaceID: String], animation: Animation?) {
        if abs(self.aspect - aspect) > 0.001 { self.aspect = aspect }
        if self.areaWidth != areaWidth { self.areaWidth = areaWidth }
        if self.hotkeys != hotkeys { self.hotkeys = hotkeys }
        if self.previousID != previousID { self.previousID = previousID }
        let apply = {
            if self.cards != cards { self.cards = cards }
            if self.activeID != activeID { self.activeID = activeID }
        }
        if let animation, self.activeID != activeID || self.cards != cards {
            withAnimation(animation, apply)
        } else {
            apply()
        }
    }
}

extension LayoutMode {
    /// Name shown in the shelf, overview and menu bar panel.
    var title: String {
        switch self {
        case .bsp: tr("Tiles", "平铺")
        case .stack: tr("Deck", "牌组")
        case .float: tr("Free", "自由")
        }
    }

    var symbolName: String {
        switch self {
        case .bsp: "rectangle.split.2x1"
        case .stack: "rectangle.stack"
        case .float: "square.on.square"
        }
    }
}

/// The preview of one workspace at any width: wallpaper, windows at their frames, an empty hint.
struct WorkspaceThumb: View {
    let card: WorkspaceCard
    let model: StageModel
    let width: CGFloat
    var corner: CGFloat = 10

    var body: some View {
        let height = (width / max(model.aspect, 0.3)).rounded()
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        PreviewCanvas(slots: card.slots, hub: model.hub, wallpaper: model.wallpaper, icon: model.icon,
                      windowCorner: max(2, model.windowCorner * width / max(model.areaWidth, 1)))
            .frame(width: width, height: height)
            .overlay {
                if card.isEmpty {
                    Text(tr("Empty", "空"))
                        .font(.system(size: max(9, min(width * 0.07, 15)), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.78))
                }
            }
            .clipShape(shape)
    }
}

/// "⌥1"-style key cap.
struct KeyCap: View {
    let text: String
    var tint: Color?
    var size: CGFloat = 10

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(tint == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            .padding(.horizontal, size * 0.45)
            .padding(.vertical, size * 0.12)
            .background {
                RoundedRectangle(cornerRadius: size * 0.38, style: .continuous)
                    .fill(tint.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(.primary.opacity(0.1)))
                    .shadow(color: .black.opacity(0.18), radius: 0, y: 0.6)
            }
    }
}
