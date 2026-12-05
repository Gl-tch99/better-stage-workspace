import AppKit
import Observation
import SwiftUI
import WorkspaceCore

/// Card sizes of the shelf for a band and a number of workspaces. The view and the drop hit
/// test both use it, so a card is where the pointer finds it.
struct ShelfLayout: Equatable {
    var cardWidth: CGFloat = 152
    var cardHeight: CGFloat = 84
    var count = 0
    var capacity = 1
    static let arrowWidth: CGFloat = 24
    static let padding: CGFloat = 10
    static let spacing: CGFloat = 10
    static let cardPadding: CGFloat = 9
    static let labelHeight: CGFloat = 18
    static let labelSpacing: CGFloat = 6
    /// Room around the glass for lifted cards and their glow.
    static let margin: CGFloat = 14

    init() {}

    init(band: CGSize, count: Int) {
        self.count = max(count, 1)
        cardHeight = max(56, band.height - 2 * Self.padding - 2 * Self.margin).rounded(.down)
        let usable = max(1, band.width - 2 * (Self.padding + Self.margin))
        let minimum: CGFloat = 112
        let step = minimum + Self.spacing
        let fits = max(1, Int((usable + Self.spacing) / step))
        let needsPages = self.count > fits
        let reserved = needsPages ? 2 * (Self.arrowWidth + Self.spacing) : 0
        capacity = needsPages ? max(1, Int((usable - reserved + Self.spacing) / step)) : self.count
        let byWidth = (usable - reserved - CGFloat(capacity - 1) * Self.spacing) / CGFloat(capacity)
        cardWidth = max(1, min(cardHeight * 1.9, byWidth, 220)).rounded(.down)
    }

    var isPaged: Bool { count > capacity }
    var pageInset: CGFloat { isPaged ? Self.arrowWidth + Self.spacing : 0 }
    var rowWidth: CGFloat { CGFloat(capacity) * cardWidth + CGFloat(capacity - 1) * Self.spacing }
    var iconHeight: CGFloat { max(22, cardHeight - 2 * Self.cardPadding - Self.labelHeight - Self.labelSpacing) }

    func pageDirection(at point: CGPoint) -> Int {
        guard isPaged else { return 0 }
        let arrow = CGRect(x: Self.margin + Self.padding, y: Self.margin + Self.padding, width: Self.arrowWidth, height: cardHeight)
        if arrow.contains(point) { return -1 }
        if arrow.offsetBy(dx: pageInset + rowWidth + Self.spacing, dy: 0).contains(point) { return 1 }
        return 0
    }

    /// The glass, without the margin.
    var glassSize: CGSize {
        CGSize(width: rowWidth + 2 * pageInset + 2 * Self.padding,
               height: cardHeight + 2 * Self.padding)
    }

    var panelSize: CGSize {
        CGSize(width: glassSize.width + 2 * Self.margin, height: glassSize.height + 2 * Self.margin)
    }

    /// A visible slot, in panel coordinates with a top-left origin.
    func cardRect(_ slot: Int) -> CGRect {
        CGRect(x: Self.margin + Self.padding + pageInset + CGFloat(slot) * (cardWidth + Self.spacing), y: Self.margin + Self.padding,
               width: cardWidth, height: cardHeight)
    }
}

@MainActor
@Observable
final class ShelfModel {
    enum Mode { case browse, drop }

    var visible = false
    var mode = Mode.browse
    var pinned = false
    /// The card a dragged window would drop into.
    var hot: WorkspaceID?
    /// Changes when a window lands in a card, to bounce it.
    var bump: (id: WorkspaceID, token: Int)?
    var layout = ShelfLayout()
    var page = 0

    func turnPage(by step: Int) {
        page = min(max(0, page + step), max(0, layout.count - 1) / layout.capacity)
        hot = nil
    }

    @ObservationIgnored var onSelect: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onMoveFocusedWindow: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onHover: (Bool) -> Void = { _ in }
}

struct ShelfView: View {
    let model: StageModel
    let shelf: ShelfModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = shelf.visible || shelf.pinned
        let layout = shelf.layout
        let start = shelf.page * layout.capacity
        HStack(spacing: ShelfLayout.spacing) {
            if layout.isPaged { pageButton(-1) }
            HStack(spacing: ShelfLayout.spacing) {
                ForEach(Array(model.cards.dropFirst(start).prefix(layout.capacity).enumerated()), id: \.element.id) { offset, card in
                    ShelfCard(card: card, model: model, shelf: shelf, layout: layout)
                        .opacity(shown ? 1 : 0)
                        .offset(y: shown || reduceMotion ? 0 : -8)
                        .animation(Motion.animation(Motion.drop.delay(shown ? Double(offset) * 0.025 : 0)), value: shown)
                }
            }
            .frame(width: layout.rowWidth, alignment: .leading)
            if layout.isPaged { pageButton(1) }
        }
        .padding(ShelfLayout.padding)
        .stageSurface(.floatingDock(cornerRadius: 22, tint: shelf.mode == .drop ? .accentColor.opacity(0.22) : nil))
        .scaleEffect(shown || reduceMotion ? 1 : 0.96, anchor: .top)
        .offset(y: shown || reduceMotion ? 0 : -12)
        .opacity(shown ? 1 : 0)
        .animation(Motion.animation(Motion.drop), value: shown)
        .animation(Motion.animation(Motion.hover), value: shelf.mode)
        .onHover { shelf.onHover($0) }
        .onChange(of: model.activeID, initial: true) { _, id in
            if let index = model.cards.firstIndex(where: { $0.id == id }) { shelf.page = index / shelf.layout.capacity }
        }
        .padding(ShelfLayout.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func pageButton(_ step: Int) -> some View {
        let title = step < 0 ? tr("Previous page", "上一页") : tr("Next page", "下一页")
        return Button { shelf.turnPage(by: step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .frame(width: ShelfLayout.arrowWidth, height: shelf.layout.cardHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .disabled(step < 0 ? shelf.page == 0 : (shelf.page + 1) * shelf.layout.capacity >= model.cards.count)
    }
}

private struct ShelfCard: View {
    let card: WorkspaceCard
    let model: StageModel
    let shelf: ShelfModel
    let layout: ShelfLayout
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var bounce = 0

    private var isActive: Bool { card.id == model.activeID }
    private var isHot: Bool { shelf.hot == card.id }
    private var lifted: Bool { isHot || hovering }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let innerWidth = max(0, layout.cardWidth - 2 * ShelfLayout.cardPadding)
        VStack(alignment: .leading, spacing: ShelfLayout.labelSpacing) {
            WorkspaceIcons(card: card, model: model, width: innerWidth, height: layout.iconHeight)
            HStack(spacing: 5) {
                if let shortcut = model.hotkeys[card.id] { KeyCap(text: shortcut, size: 10) }
                Text(card.label)
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(card.isNamed || isActive ? 0.96 : 0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: card.layout.symbolName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: innerWidth, height: ShelfLayout.labelHeight)
        }
        .padding(ShelfLayout.cardPadding)
        .frame(width: layout.cardWidth, height: layout.cardHeight)
        .background {
            shape.fill(.primary.opacity(isHot ? 0.15 : isActive ? 0.10 : hovering ? 0.08 : 0.045))
            if isActive || isHot {
                shape.fill(card.color.color.opacity(isHot ? 0.22 : 0.14))
            }
        }
        .overlay {
            let hotBorder = colorScheme == .dark ? Color.white : Color.accentColor
            shape.strokeBorder(isHot ? hotBorder : isActive ? card.color.color : .primary.opacity(0.12),
                               lineWidth: isHot ? 2 : isActive ? 1.5 : 0.75)
        }
        .shadow(color: isActive || isHot ? card.color.color.opacity(0.35) : .clear, radius: 8)
        .scaleEffect(lifted ? 1.05 : 1, anchor: .center)
        .offset(y: lifted ? -3 : 0)
        .keyframeAnimator(initialValue: 1.0, trigger: bounce) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(1.12, duration: 0.18)
            SpringKeyframe(1.0, duration: 0.32)
        }
        .animation(Motion.animation(Motion.hover), value: lifted)
        .animation(Motion.animation(Motion.select), value: isActive)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { shelf.onSelect(card.id) }
        .contextMenu {
            Button(tr("Move Current Window Here", "将当前窗口移到这里")) { shelf.onMoveFocusedWindow(card.id) }
        }
        .onChange(of: shelf.bump?.token) { _, _ in
            if shelf.bump?.id == card.id { bounce += 1 }
        }
        .help(card.label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.label)
        .accessibilityValue(card.summary(current: isActive))
        .accessibilityAction { shelf.onSelect(card.id) }
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// The shelf panel: drops down below the menu bar when the pointer rests on the menu bar marks or
/// a window is dragged to the top of the screen, and stays when pinned.
@MainActor
final class ShelfController {
    let shelf = ShelfModel()
    private let panel = OverlayPanel(level: StageLevel.shelf)
    private var hideWork: DispatchWorkItem?
    private var showWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    /// Panel frame in AX coordinates.
    private(set) var frame: CGRect = .zero
    private var dragPageDirection = 0
    private var pointerOnShelf = false
    private var pointerOnMarks = false
    /// Off in the demo, whose windows are not real.
    var stepsBehindCovers = false
    /// The window the pinned shelf stepped behind; see `StageGeometry.shelfCover`.
    private var cover: UInt32?
    private var coverTimer: Timer?
    var windowsOnScreen: () -> [ScreenWindow] = ScreenWindows.onScreen
    /// Invoked right before displaying the shelf so lazily cached preview cards and bounds are ready.
    var onBeforeShow: (() -> Void)?

    init(model: StageModel, appearance: StageAppearance? = nil) {
        let host = FirstMouseHostingView(rootView: ShelfView(model: model, shelf: shelf).environment(appearance ?? .shared))
        host.sizingOptions = []
        panel.contentView = host
        shelf.onHover = { [weak self] inside in
            self?.pointerOnShelf = inside
            self?.pointerMoved()
            // About to click: whatever lies over the shelf must be reachable.
            if inside { self?.updateCover() }
        }
    }

    var isVisible: Bool { shelf.visible || shelf.pinned }
    var windowNumber: Int { panel.windowNumber }

    /// Sizes the shelf for the band below the menu bar (AX coordinates).
    func layout(band: CGRect, count: Int, pinned: Bool) {
        let layout = ShelfLayout(band: CGSize(width: band.width + 2 * ShelfLayout.margin, height: band.height + 2 * ShelfLayout.margin),
                                 count: count)
        if shelf.layout != layout {
            let first = shelf.page * shelf.layout.capacity
            shelf.layout = layout
            shelf.page = min(first, layout.count - 1) / layout.capacity
        }
        let size = layout.panelSize
        frame = CGRect(x: band.midX - size.width / 2, y: band.minY - ShelfLayout.margin, width: size.width, height: size.height)
        panel.place(frame)
        if shelf.pinned != pinned {
            shelf.pinned = pinned
            if pinned { orderFront() } else if !shelf.visible { scheduleOrderOut() }
            watchCovers()
        }
    }

    func show(_ mode: ShelfModel.Mode) {
        onBeforeShow?()
        hideWork?.cancel()
        showWork?.cancel()
        dragPageDirection = 0
        if shelf.mode != mode { shelf.mode = mode }
        guard !shelf.visible else { return }
        orderFront()
        shelf.visible = true
    }

    func hide(after delay: TimeInterval = 0) {
        showWork?.cancel()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shelf.visible else { return }
            self.shelf.visible = false
            self.shelf.hot = nil
            self.shelf.mode = .browse
            if !self.shelf.pinned {
                // Fading out, it must not catch clicks meant for the windows below.
                self.panel.ignoresMouseEvents = true
                self.scheduleOrderOut()
            }
            self.updateCover()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The pointer entered or left the menu bar marks.
    func pointerOnMarks(_ inside: Bool) {
        pointerOnMarks = inside
        if inside, !shelf.visible {
            showWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.show(.browse) }
            showWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
        pointerMoved()
    }

    private func pointerMoved() {
        guard shelf.mode == .browse else { return }
        if pointerOnShelf || pointerOnMarks {
            hideWork?.cancel()
        } else {
            showWork?.cancel()
            if shelf.visible { hide(after: 0.35) }
        }
    }

    // MARK: Dropping windows

    /// The workspace whose card is under the point (AX coordinates).
    func workspace(at point: CGPoint, in cards: [WorkspaceCard]) -> WorkspaceID? {
        guard isVisible else { return nil }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let layout = shelf.layout
        let direction = layout.pageDirection(at: local)
        if shelf.mode == .drop, direction != 0, direction != dragPageDirection { shelf.turnPage(by: direction) }
        dragPageDirection = direction
        let start = shelf.page * layout.capacity
        for (slot, card) in cards.dropFirst(start).prefix(layout.capacity).enumerated()
            where layout.cardRect(slot).insetBy(dx: -5, dy: -5).contains(local) {
            return card.id
        }
        return nil
    }

    /// Whether the point is on the shelf's glass or close to it.
    func contains(_ point: CGPoint) -> Bool {
        isVisible && frame.insetBy(dx: -8, dy: -8).contains(point)
    }

    /// The preview of a card in AX coordinates, where a dropped window flies to.
    func thumbFrame(of id: WorkspaceID, in cards: [WorkspaceCard]) -> CGRect? {
        guard let i = cards.firstIndex(where: { $0.id == id }), i / shelf.layout.capacity == shelf.page else { return nil }
        let r = shelf.layout.cardRect(i % shelf.layout.capacity)
        return CGRect(x: frame.minX + r.minX, y: frame.minY + r.minY, width: r.width, height: r.height)
    }

    func setHot(_ id: WorkspaceID?) {
        if shelf.hot != id { shelf.hot = id }
    }

    func bump(_ id: WorkspaceID) {
        shelf.bump = (id, (shelf.bump?.token ?? 0) + 1)
    }

    func close() {
        coverTimer?.invalidate()
        coverTimer = nil
        panel.orderOut(nil)
    }

    // MARK: Windows over the pinned shelf

    /// Pinned, the shelf is looked at for windows over it: an app opens a dialog or a window
    /// Better Stage does not manage there, or one that refuses its place.
    private func watchCovers() {
        coverTimer?.invalidate()
        coverTimer = nil
        if shelf.pinned, stepsBehindCovers {
            coverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCover() }
            }
        }
        updateCover()
    }

    /// The pinned shelf steps behind windows over its glass so they can be clicked, and comes back
    /// on top once they are gone. Dropped down on demand it always stays on top.
    func updateCover() {
        // A window dragged across the shelf is fitted below it on release.
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        var found: UInt32?
        if stepsBehindCovers, shelf.pinned, !shelf.visible {
            let glass = frame.insetBy(dx: ShelfLayout.margin, dy: ShelfLayout.margin)
            found = StageGeometry.shelfCover(glass: glass, windows: windowsOnScreen(),
                                             ignoring: [UInt32(panel.windowNumber)])
        }
        guard found != cover else { return }
        cover = found
        if let found {
            panel.level = .normal
            panel.order(.below, relativeTo: Int(found))
        } else {
            panel.level = StageLevel.shelf
            if isVisible { panel.orderFrontRegardless() }
        }
    }

    private func orderFront() {
        orderOutWork?.cancel()
        cover = nil
        panel.level = StageLevel.shelf
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
    }

    private func scheduleOrderOut() {
        orderOutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.shelf.visible, !self.shelf.pinned else { return }
            self.panel.orderOut(nil)
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}
