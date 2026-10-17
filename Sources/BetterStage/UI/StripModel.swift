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
}

struct CardModel: Identifiable, Equatable {
    let id: WorkspaceID
    var index: Int
    var name: String?
    var layout: LayoutMode
    /// Back to front.
    var slots: [SlotModel]
    /// App names of the windows floating above a tiling layout, one per window; see
    /// `WorkspaceState.floatingWindows(in:)`.
    var floatingApps: [String] = []
}

struct StripNotice: Equatable {
    var text: String
    var symbol: String
    var action: NoticeAction?
}

enum NoticeAction: Equatable {
    case openAccessibility
    case openScreenRecording
    case openConfig
}

enum StripMetrics {
    static let padding: CGFloat = 10
    static let cornerRadius: CGFloat = 24
    static let cardCorner: CGFloat = 12
    static let cardSpacing: CGFloat = 14
    static let labelHeight: CGFloat = 20
    static let labelSpacing: CGFloat = 6
    /// Room around each card for the selection ring and its glow, so the scroll view never clips them.
    static let ringRoom: CGFloat = 6

    /// Size of one workspace preview for the given strip and display aspect (width / height).
    static func previewSize(strip: StripSettings, aspect: CGFloat) -> CGSize {
        let aspect = max(aspect, 0.3)
        switch strip.position {
        case .left, .right:
            let width = strip.thickness - 2 * padding - 2 * ringRoom
            return CGSize(width: width, height: (width / aspect).rounded())
        case .top:
            let height = strip.thickness - 2 * padding - labelHeight - labelSpacing - 2 * ringRoom
            return CGSize(width: (height * aspect).rounded(), height: height)
        }
    }
}

/// Per-display state of the strip. Changes only when membership, layout or the active
/// workspace change; live frames bypass it entirely through `PreviewHub`.
@MainActor
@Observable
final class StripModel {
    var position: StripPosition = .right
    var cards: [CardModel] = []
    var activeID: WorkspaceID?
    var previewSize: CGSize = CGSize(width: 192, height: 120)
    var wallpaper: CGImage?
    var notice: StripNotice?
    /// The `toggle-float` shortcut, named in the floating windows badge.
    var toggleFloatHint: String?

    @ObservationIgnored let hub: PreviewHub
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }
    @ObservationIgnored var onSelect: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onMoveFocusedWindow: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onNoticeAction: (NoticeAction) -> Void = { _ in }
    @ObservationIgnored var onVisibleCardsChange: () -> Void = {}
    @ObservationIgnored private(set) var visibleCards: Set<WorkspaceID> = []

    init(hub: PreviewHub) {
        self.hub = hub
    }

    func setCard(_ id: WorkspaceID, visible: Bool) {
        let changed = visible ? visibleCards.insert(id).inserted : visibleCards.remove(id) != nil
        if changed { onVisibleCardsChange() }
    }

    /// Writes only what changed so SwiftUI does not re-evaluate unrelated views.
    func update(cards: [CardModel], activeID: WorkspaceID?, previewSize: CGSize, position: StripPosition, animation: Animation?) {
        if self.position != position { self.position = position }
        if self.previewSize != previewSize { self.previewSize = previewSize }
        visibleCards.formIntersection(cards.map(\.id))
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
