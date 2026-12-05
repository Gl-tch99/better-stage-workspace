import AppKit
import Observation
import SwiftUI
import WorkspaceCore

struct SlotModel: Identifiable, Equatable {
    let id: WindowID
    /// Window frame normalized to the workspace's available area, top-left origin.
    var rect: CGRect
    var pid: pid_t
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

    /// Includes documents sharing another window's pane, which do not have a preview slot.
    var windowCount: Int = 0
    var isEmpty: Bool { windowCount == 0 }
    func summary(current: Bool) -> String {
        let windows = isEmpty ? tr("Empty", "空工作区") : tr(windowCount == 1 ? "1 window" : "\(windowCount) windows", "\(windowCount) 个窗口")
        return windows + " · " + layout.title + (current ? tr(" · current", " · 当前") : "")
    }

    /// Apps with windows here, the one in front first, each once.
    var appPIDs: [pid_t] {
        var seen: Set<pid_t> = []
        return slots.reversed().compactMap { seen.insert($0.pid).inserted ? $0.pid : nil }
    }
}

/// Shared by every surface that shows workspaces. Changes only when membership, layout or the
/// active workspace change.
@MainActor
@Observable
final class StageModel {
    var cards: [WorkspaceCard] = []
    var activeID: WorkspaceID?
    var previousID: WorkspaceID?
    /// The switch hotkey of each workspace, shown on its card.
    var hotkeys: [WorkspaceID: String] = [:]

    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }

    func card(_ id: WorkspaceID?) -> WorkspaceCard? {
        cards.first { $0.id == id }
    }

    /// Writes only what changed so SwiftUI does not re-evaluate unrelated views.
    func update(cards: [WorkspaceCard], activeID: WorkspaceID?, previousID: WorkspaceID?,
                hotkeys: [WorkspaceID: String], animation: Animation?) {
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

/// The open apps of a workspace, front first, sized to fill their slot cleanly.
struct WorkspaceIcons: View {
    let card: WorkspaceCard
    let model: StageModel
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let pids = card.appPIDs
        Group {
            if pids.isEmpty {
                let ring = min(max(height * 0.28, 12), 24).rounded()
                Circle()
                    .strokeBorder(card.color.color.opacity(0.42), lineWidth: max(1.5, ring * 0.1))
                    .frame(width: ring, height: ring)
            } else {
                let slots = width < 90 ? min(pids.count, 3) : min(pids.count, 4)
                let heightRatio: CGFloat = switch slots {
                case 1: 0.82
                case 2: 0.72
                case 3: 0.64
                default: 0.58
                }
                let maxCap: CGFloat = switch slots {
                case 1: 68
                case 2: 58
                case 3: 52
                default: 46
                }
                let widthPerSlot = width / (CGFloat(slots) + CGFloat(slots - 1) * 0.2)
                let size = min(height * heightRatio, widthPerSlot, maxCap).rounded(.down)
                if size > 0 {
                    let spacing = (size * 0.2).rounded()
                    let fits = max(1, Int((width + spacing) / (size + spacing)))
                    let shown = pids.count > fits ? Array(pids.prefix(max(1, fits - 1))) : pids
                    HStack(spacing: spacing) {
                        ForEach(shown, id: \.self) { pid in
                            if let image = model.icon(pid) {
                                Image(decorative: image, scale: 2)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: size, height: size)
                            }
                        }
                        if shown.count < pids.count {
                            Text("+\(pids.count - shown.count)")
                                .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary.opacity(0.85))
                                .frame(minWidth: size, minHeight: size)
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

/// "⌥1"-style key cap.
struct KeyCap: View {
    let text: String
    var tint: Color?
    var size: CGFloat = 10
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.38, style: .continuous)
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(tint == nil ? AnyShapeStyle(.primary.opacity(0.84)) : AnyShapeStyle(.white))
            .padding(.horizontal, size * 0.45)
            .padding(.vertical, size * 0.12)
            .background {
                shape
                    .fill(tint.map { AnyShapeStyle($0.gradient) }
                          ?? AnyShapeStyle(.primary.opacity(colorScheme == .dark ? 0.16 : 0.10)))
                    .overlay {
                        if tint == nil {
                            shape.strokeBorder(.primary.opacity(colorScheme == .dark ? 0.14 : 0.12), lineWidth: 0.5)
                        }
                    }
                    .shadow(color: .black.opacity(0.16), radius: 0, y: 0.6)
            }
    }
}
