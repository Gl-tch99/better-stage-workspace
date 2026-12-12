import AppKit
import Observation
import SwiftUI
import WorkspaceCore

struct ShelfLayout: Equatable {
    var cardWidth: CGFloat = 152, cardHeight: CGFloat = 84, count = 0, capacity = 1
    static let arrowWidth: CGFloat = 24, padding: CGFloat = 10, spacing: CGFloat = 10, cardPadding: CGFloat = 9, labelHeight: CGFloat = 18, labelSpacing: CGFloat = 6, margin: CGFloat = 14
    init() {}
    init(band: CGSize, count: Int) {
        self.count = max(count, 1); cardHeight = max(56, band.height - 2 * Self.padding - 2 * Self.margin).rounded(.down)
        let usable = max(1, band.width - 2 * (Self.padding + Self.margin)), step = 112 + Self.spacing
        let paged = self.count > max(1, Int((usable + Self.spacing) / step)), reserved = paged ? 2 * (Self.arrowWidth + Self.spacing) : 0
        capacity = paged ? max(1, Int((usable - reserved + Self.spacing) / step)) : self.count
        cardWidth = max(1, min(cardHeight * 1.9, (usable - reserved - CGFloat(capacity - 1) * Self.spacing) / CGFloat(capacity), 220)).rounded(.down)
    }
    var isPaged: Bool { count > capacity }
    var pageInset: CGFloat { isPaged ? Self.arrowWidth + Self.spacing : 0 }
    var rowWidth: CGFloat { CGFloat(capacity) * cardWidth + CGFloat(capacity - 1) * Self.spacing }
    var iconHeight: CGFloat { max(22, cardHeight - 2 * Self.cardPadding - Self.labelHeight - Self.labelSpacing) }
    var glassSize: CGSize { CGSize(width: rowWidth + 2 * pageInset + 2 * Self.padding, height: cardHeight + 2 * Self.padding) }
    var panelSize: CGSize { CGSize(width: glassSize.width + 2 * Self.margin, height: glassSize.height + 2 * Self.margin) }
    func pageDirection(at point: CGPoint) -> Int {
        guard isPaged else { return 0 }; let arrow = CGRect(x: Self.margin + Self.padding, y: Self.margin + Self.padding, width: Self.arrowWidth, height: cardHeight)
        return arrow.contains(point) ? -1 : (arrow.offsetBy(dx: pageInset + rowWidth + Self.spacing, dy: 0).contains(point) ? 1 : 0)
    }
    func cardRect(_ slot: Int) -> CGRect { CGRect(x: Self.margin + Self.padding + pageInset + CGFloat(slot) * (cardWidth + Self.spacing), y: Self.margin + Self.padding, width: cardWidth, height: cardHeight) }
}

@MainActor @Observable
final class ShelfModel {
    enum Mode { case browse, drop }
    var visible = false
    var mode = Mode.browse
    var pinned = false
    var hot: WorkspaceID?
    var bump: (id: WorkspaceID, token: Int)?
    var layout = ShelfLayout()
    var page = 0
    @ObservationIgnored var onSelect: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onMoveFocusedWindow: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onHover: (Bool) -> Void = { _ in }
    func turnPage(by step: Int) { page = min(max(0, page + step), max(0, layout.count - 1) / layout.capacity); hot = nil }
}

struct ShelfView: View {
    let model: StageModel, shelf: ShelfModel; @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let shown = shelf.visible || shelf.pinned, layout = shelf.layout, start = shelf.page * layout.capacity
        HStack(spacing: ShelfLayout.spacing) {
            if layout.isPaged { pageButton(-1) }
            HStack(spacing: ShelfLayout.spacing) {
                ForEach(Array(model.cards.dropFirst(start).prefix(layout.capacity).enumerated()), id: \.element.id) { offset, card in
                    ShelfCard(card: card, model: model, shelf: shelf, layout: layout).opacity(shown ? 1 : 0).offset(y: shown || reduceMotion ? 0 : -8)
                        .animation(Motion.animation(Motion.drop.delay(shown ? Double(offset) * 0.025 : 0)), value: shown)
                }
            }.frame(width: layout.rowWidth, alignment: .leading)
            if layout.isPaged { pageButton(1) }
        }.padding(ShelfLayout.padding).stageSurface(.floatingDock(cornerRadius: 22, tint: shelf.mode == .drop ? .accentColor.opacity(0.22) : nil))
            .overlay {
                if shelf.mode == .drop {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(shown || reduceMotion ? 1 : 0.96, anchor: .top).offset(y: shown || reduceMotion ? 0 : -12).opacity(shown ? 1 : 0)
            .animation(Motion.animation(Motion.drop), value: shown).animation(Motion.animation(Motion.hover), value: shelf.mode).onHover { shelf.onHover($0) }
            .onChange(of: model.activeID, initial: true) { _, id in if let index = model.cards.firstIndex(where: { $0.id == id }) { shelf.page = index / shelf.layout.capacity } }
            .padding(ShelfLayout.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    private func pageButton(_ step: Int) -> some View {
        let title = step < 0 ? tr("Previous page", "上一页") : tr("Next page", "下一页")
        let disabled = step < 0 ? shelf.page == 0 : (shelf.page + 1) * shelf.layout.capacity >= model.cards.count
        return ShelfPageButton(step: step, title: title, height: shelf.layout.cardHeight, disabled: disabled) {
            shelf.turnPage(by: step)
        }
    }
}

private struct ShelfPageButton: View {
    let step: Int, title: String, height: CGFloat, disabled: Bool, action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(disabled ? .tertiary : hovering ? .primary : .secondary)
                .frame(width: ShelfLayout.arrowWidth, height: height)
                .background(hovering && !disabled ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.animation(Motion.hover), value: hovering)
        .accessibilityLabel(title)
        .help(title)
        .disabled(disabled)
    }
}

private struct ShelfCard: View {
    let card: WorkspaceCard, model: StageModel, shelf: ShelfModel, layout: ShelfLayout
    @Environment(\.colorScheme) private var colorScheme; @State private var hovering = false; @State private var bounce = 0
    private var isActive: Bool { card.id == model.activeID }; private var isHot: Bool { shelf.hot == card.id }; private var lifted: Bool { isHot || hovering }
    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous), innerWidth = max(0, layout.cardWidth - 2 * ShelfLayout.cardPadding)
        let isDropSource = shelf.mode == .drop && isActive
        VStack(alignment: .leading, spacing: ShelfLayout.labelSpacing) {
            WorkspaceMiniMap(card: card, model: model, width: innerWidth, height: layout.iconHeight, compact: true)
                .overlay(alignment: .topLeading) {
                    if let shortcut = model.hotkeys[card.id] {
                        KeyCap(text: shortcut, size: 8.5).padding(3)
                    }
                }
                .overlay {
                    if isHot {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.to.line").font(.system(size: 9.5, weight: .bold))
                            Text(tr("Move here", "移至此处")).font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3.5)
                        .background(card.color.color.gradient, in: Capsule())
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 1.5)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
            HStack(spacing: 4.5) {
                Circle().fill(card.color.color).frame(width: 5.5, height: 5.5)
                Text(card.label).font(.system(size: 11.5, weight: isActive ? .semibold : .medium)).foregroundStyle(Color.primary.opacity(card.isNamed || isActive ? 0.96 : 0.90)).lineLimit(1)
                Spacer(minLength: 2)
                if !card.isEmpty {
                    Text("\(card.windowCount)")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                }
            }.frame(width: innerWidth, height: ShelfLayout.labelHeight)
        }.padding(ShelfLayout.cardPadding).frame(width: layout.cardWidth, height: layout.cardHeight)
            .background { shape.fill(.primary.opacity(isHot ? 0.15 : isActive ? 0.10 : hovering ? 0.08 : 0.045)); if isActive || isHot { shape.fill(card.color.color.opacity(isHot ? 0.24 : 0.14)) } }
            .overlay { shape.strokeBorder(isHot ? (isDark ? Color.white : Color.accentColor) : isActive ? card.color.color : .primary.opacity(hovering ? 0.20 : 0.12), lineWidth: isHot ? 2 : isActive ? 1.5 : 0.75) }
            .shadow(color: isHot ? card.color.color.opacity(0.45) : isActive ? card.color.color.opacity(0.28) : .clear, radius: isHot ? 10 : 8)
            .opacity(isDropSource ? 0.55 : 1)
            .scaleEffect(lifted && !isDropSource ? 1.05 : 1, anchor: .center).offset(y: lifted && !isDropSource ? -3 : 0)
            .keyframeAnimator(initialValue: 1.0, trigger: bounce) { c, s in c.scaleEffect(s) } keyframes: { _ in SpringKeyframe(1.12, duration: 0.18); SpringKeyframe(1.0, duration: 0.32) }
            .animation(Motion.animation(Motion.hover), value: lifted).animation(Motion.animation(Motion.select), value: isActive).animation(Motion.animation(Motion.hover), value: isHot)
            .contentShape(Rectangle()).onHover { hovering = $0 }.onTapGesture { shelf.onSelect(card.id) }
            .contextMenu { Button(tr("Move Current Window Here", "将当前窗口移到这里")) { shelf.onMoveFocusedWindow(card.id) } }
            .onChange(of: shelf.bump?.token) { _, _ in if shelf.bump?.id == card.id { bounce += 1 } }
            .help(card.label).accessibilityElement(children: .ignore).accessibilityLabel(card.label)
            .accessibilityValue(card.summary(current: isActive)).accessibilityAction { shelf.onSelect(card.id) }.accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

@MainActor
final class ShelfController {
    let shelf = ShelfModel(); private let panel = OverlayPanel(level: StageLevel.shelf)
    private var hideWork: DispatchWorkItem?, showWork: DispatchWorkItem?, orderOutWork: DispatchWorkItem?, dragPageDirection = 0, pointerOnShelf = false, pointerOnMarks = false, cover: UInt32?, coverTimer: Timer?
    private(set) var frame: CGRect = .zero; var stepsBehindCovers = false, windowsOnScreen: () -> [ScreenWindow] = ScreenWindows.onScreen, onBeforeShow: (() -> Void)?

    init(model: StageModel, appearance: StageAppearance? = nil) {
        panel.host(ShelfView(model: model, shelf: shelf), appearance: appearance)
        shelf.onHover = { [weak self] inside in self?.pointerOnShelf = inside; self?.pointerMoved(); if inside { self?.updateCover() } }
    }
    var isVisible: Bool { shelf.visible || shelf.pinned }; var windowNumber: Int { panel.windowNumber }

    func layout(band: CGRect, count: Int, pinned: Bool) {
        let layout = ShelfLayout(band: CGSize(width: band.width + 2 * ShelfLayout.margin, height: band.height + 2 * ShelfLayout.margin), count: count)
        if shelf.layout != layout { let first = shelf.page * shelf.layout.capacity; shelf.layout = layout; shelf.page = min(first, layout.count - 1) / layout.capacity }
        let size = layout.panelSize; frame = CGRect(x: band.midX - size.width / 2, y: band.minY - ShelfLayout.margin, width: size.width, height: size.height); panel.place(frame)
        if shelf.pinned != pinned {
            shelf.pinned = pinned; if pinned { orderFront() } else if !shelf.visible { scheduleOrderOut() }
            coverTimer?.invalidate(); coverTimer = nil
            if pinned, stepsBehindCovers { coverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateCover() } } }
            updateCover()
        }
    }

    func show(_ mode: ShelfModel.Mode) {
        onBeforeShow?(); hideWork?.cancel(); showWork?.cancel(); dragPageDirection = 0
        if shelf.mode != mode { shelf.mode = mode }; if !shelf.visible { orderFront(); shelf.visible = true }
    }
    func hide(after delay: TimeInterval = 0) {
        showWork?.cancel(); hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shelf.visible else { return }; self.shelf.visible = false; self.shelf.hot = nil; self.shelf.mode = .browse
            if !self.shelf.pinned { self.panel.ignoresMouseEvents = true; self.scheduleOrderOut() }; self.updateCover()
        }
        hideWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    func pointerOnMarks(_ inside: Bool) {
        pointerOnMarks = inside
        if inside, !shelf.visible { showWork?.cancel(); let w = DispatchWorkItem { [weak self] in self?.show(.browse) }; showWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w) }
        pointerMoved()
    }
    private func pointerMoved() {
        guard shelf.mode == .browse else { return }; if pointerOnShelf || pointerOnMarks { hideWork?.cancel() } else { showWork?.cancel(); if shelf.visible { hide(after: 0.35) } }
    }
    func workspace(at point: CGPoint, in cards: [WorkspaceCard]) -> WorkspaceID? {
        guard isVisible else { return nil }; let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY), layout = shelf.layout, dir = layout.pageDirection(at: local)
        if shelf.mode == .drop, dir != 0, dir != dragPageDirection { shelf.turnPage(by: dir) }; dragPageDirection = dir
        for (slot, card) in cards.dropFirst(shelf.page * layout.capacity).prefix(layout.capacity).enumerated() where layout.cardRect(slot).insetBy(dx: -5, dy: -5).contains(local) { return card.id }
        return nil
    }
    func contains(_ point: CGPoint) -> Bool { isVisible && frame.insetBy(dx: -8, dy: -8).contains(point) }
    func thumbFrame(of id: WorkspaceID, in cards: [WorkspaceCard]) -> CGRect? {
        guard let i = cards.firstIndex(where: { $0.id == id }), i / shelf.layout.capacity == shelf.page else { return nil }
        let r = shelf.layout.cardRect(i % shelf.layout.capacity); return CGRect(x: frame.minX + r.minX, y: frame.minY + r.minY, width: r.width, height: r.height)
    }
    func setHot(_ id: WorkspaceID?) { if shelf.hot != id { shelf.hot = id } }; func bump(_ id: WorkspaceID) { shelf.bump = (id, (shelf.bump?.token ?? 0) + 1) }
    func close() { coverTimer?.invalidate(); coverTimer = nil; panel.orderOut(nil) }
    func updateCover() {
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        let found: UInt32? = (stepsBehindCovers && shelf.pinned && !shelf.visible) ? StageGeometry.shelfCover(glass: frame.insetBy(dx: ShelfLayout.margin, dy: ShelfLayout.margin), windows: windowsOnScreen(), ignoring: [UInt32(panel.windowNumber)]) : nil
        guard found != cover else { return }; cover = found
        if let found { panel.level = .normal; panel.order(.below, relativeTo: Int(found)) } else { panel.level = StageLevel.shelf; if isVisible { panel.orderFrontRegardless() } }
    }
    private func orderFront() { orderOutWork?.cancel(); cover = nil; panel.level = StageLevel.shelf; panel.alphaValue = 1; panel.ignoresMouseEvents = false; panel.orderFrontRegardless() }
    private func scheduleOrderOut() {
        orderOutWork?.cancel(); let work = DispatchWorkItem { [weak self] in if let self, !self.shelf.visible, !self.shelf.pinned { self.panel.orderOut(nil) } }
        orderOutWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}
