import AppKit
import Observation
import SwiftUI
import WorkspaceCore

struct ShelfLayout: Equatable {
    var style: ShelfStyle = .cards
    var cardWidth: CGFloat = 152, cardHeight: CGFloat = 84, count = 0, capacity = 1
    var rowWidth: CGFloat = 152
    var compactWidths: [CGFloat] = []
    var compactPages: [Range<Int>] = []

    static let arrowWidth: CGFloat = 24, padding: CGFloat = 10, spacing: CGFloat = 10, cardPadding: CGFloat = 9, labelHeight: CGFloat = 18, labelSpacing: CGFloat = 6, margin: CGFloat = 14
    static let compactDockHeight: CGFloat = 38, compactPillHeight: CGFloat = 28, compactPaddingX: CGFloat = 6, compactPaddingY: CGFloat = 5, compactSpacing: CGFloat = 4, compactArrowWidth: CGFloat = 22
    private static let compactMeasureFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    init() {}

    init(band: CGSize, count: Int, style: ShelfStyle = .cards, compactWidths: [CGFloat] = []) {
        self.style = style
        self.count = max(count, 1)
        if style == .compact {
            let widths = compactWidths.count == self.count ? compactWidths : Array(repeating: CGFloat(104), count: self.count)
            self.compactWidths = widths
            self.cardHeight = Self.compactPillHeight
            self.cardWidth = max(1, widths.first ?? 104)

            let usable = max(1, band.width - 2 * (Self.compactPaddingX + Self.margin))
            let totalWidth = widths.reduce(0, +) + CGFloat(max(0, self.count - 1)) * Self.compactSpacing
            if totalWidth <= usable {
                self.compactPages = [0..<self.count]
                self.capacity = self.count
                self.rowWidth = max(1, totalWidth)
            } else {
                let reserved = 2 * (Self.compactArrowWidth + Self.compactSpacing)
                let avail = max(1, usable - reserved)
                var pages: [Range<Int>] = []
                var start = 0
                while start < self.count {
                    var end = start + 1
                    var w = widths[start]
                    while end < self.count {
                        let nextW = w + Self.compactSpacing + widths[end]
                        if nextW <= avail { w = nextW; end += 1 } else { break }
                    }
                    pages.append(start..<end)
                    start = end
                }
                self.compactPages = pages
                self.capacity = max(1, pages.map(\.count).max() ?? 1)
                let maxPageWidth = pages.map { range in
                    range.reduce(CGFloat(0)) { $0 + widths[$1] } + CGFloat(max(0, range.count - 1)) * Self.compactSpacing
                }.max() ?? avail
                self.rowWidth = max(1, min(avail, maxPageWidth))
            }
        } else {
            cardHeight = max(56, band.height - 2 * Self.padding - 2 * Self.margin).rounded(.down)
            let usable = max(1, band.width - 2 * (Self.padding + Self.margin)), step = 112 + Self.spacing
            let paged = self.count > max(1, Int((usable + Self.spacing) / step)), reserved = paged ? 2 * (Self.arrowWidth + Self.spacing) : 0
            capacity = paged ? max(1, Int((usable - reserved + Self.spacing) / step)) : self.count
            cardWidth = max(1, min(cardHeight * 1.9, (usable - reserved - CGFloat(capacity - 1) * Self.spacing) / CGFloat(capacity), 220)).rounded(.down)
            rowWidth = CGFloat(capacity) * cardWidth + CGFloat(capacity - 1) * Self.spacing
        }
    }

    static func compactPillWidth(label: String, appCount: Int, isActive: Bool = false) -> CGFloat {
        let rawLabelW = ceil((label as NSString).size(withAttributes: [.font: compactMeasureFont]).width)
        let labelW = min(96, max(22, rawLabelW))
        let dotAndGap: CGFloat = 7 + 6
        let iconsW: CGFloat = appCount == 0 ? 0 : (6 + 14 + CGFloat(min(appCount, 3) - 1) * 10 + (appCount > 3 ? 16 : 0))
        return min(172, max(64, ceil(18 + dotAndGap + labelW + iconsW)))
    }

    var isPaged: Bool { style == .compact ? compactPages.count > 1 : count > capacity }
    var pageCount: Int { style == .compact ? max(1, compactPages.count) : max(1, (count + capacity - 1) / capacity) }
    var pageInset: CGFloat { isPaged ? ((style == .compact ? Self.compactArrowWidth : Self.arrowWidth) + (style == .compact ? Self.compactSpacing : Self.spacing)) : 0 }
    var iconHeight: CGFloat { max(22, cardHeight - 2 * Self.cardPadding - Self.labelHeight - Self.labelSpacing) }
    var glassSize: CGSize {
        if style == .compact {
            return CGSize(width: rowWidth + 2 * pageInset + 2 * Self.compactPaddingX, height: Self.compactDockHeight)
        }
        return CGSize(width: rowWidth + 2 * pageInset + 2 * Self.padding, height: cardHeight + 2 * Self.padding)
    }
    var panelSize: CGSize { CGSize(width: glassSize.width + 2 * Self.margin, height: glassSize.height + 2 * Self.margin) }

    func pillWidth(at index: Int) -> CGFloat {
        compactWidths.indices.contains(index) ? compactWidths[index] : cardWidth
    }

    func pageRange(for page: Int) -> Range<Int> {
        if style == .compact {
            guard !compactPages.isEmpty else { return 0..<0 }
            let clamped = min(max(0, page), compactPages.count - 1)
            return compactPages[clamped]
        }
        let start = min(max(0, page), max(0, pageCount - 1)) * capacity
        return min(start, count)..<min(start + capacity, count)
    }

    func pageIndex(for cardIndex: Int) -> Int {
        if style == .compact {
            return compactPages.firstIndex(where: { $0.contains(cardIndex) }) ?? 0
        }
        return cardIndex / max(1, capacity)
    }

    func pageDirection(at point: CGPoint) -> Int {
        guard isPaged else { return 0 }
        let padX = style == .compact ? Self.compactPaddingX : Self.padding
        let padY = style == .compact ? Self.compactPaddingY : Self.padding
        let arrowW = style == .compact ? Self.compactArrowWidth : Self.arrowWidth
        let arrowH = style == .compact ? Self.compactPillHeight : cardHeight
        let gap = style == .compact ? Self.compactSpacing : Self.spacing
        let arrow = CGRect(x: Self.margin + padX, y: Self.margin + padY, width: arrowW, height: arrowH)
        return arrow.contains(point) ? -1 : (arrow.offsetBy(dx: pageInset + rowWidth + gap, dy: 0).contains(point) ? 1 : 0)
    }

    func cardRect(_ slot: Int) -> CGRect {
        CGRect(x: Self.margin + Self.padding + pageInset + CGFloat(slot) * (cardWidth + Self.spacing), y: Self.margin + Self.padding, width: cardWidth, height: cardHeight)
    }

    func pillRect(slot: Int, on page: Int) -> CGRect {
        guard style == .compact else { return cardRect(slot) }
        let range = pageRange(for: page)
        let targetIndex = range.lowerBound + slot
        guard range.contains(targetIndex) else { return .zero }
        let pageW = range.reduce(CGFloat(0)) { $0 + pillWidth(at: $1) } + CGFloat(max(0, range.count - 1)) * Self.compactSpacing
        let centerOffset = max(0, (rowWidth - pageW) / 2)
        var x = Self.margin + Self.compactPaddingX + pageInset + centerOffset
        for idx in range.lowerBound..<targetIndex {
            x += pillWidth(at: idx) + Self.compactSpacing
        }
        return CGRect(x: x, y: Self.margin + Self.compactPaddingY, width: pillWidth(at: targetIndex), height: Self.compactPillHeight)
    }
}

@MainActor @Observable
final class ShelfModel {
    enum Mode { case browse, drop }
    var visible = false
    var mode = Mode.browse
    var pinned = false
    var style = ShelfStyle.cards
    var hot: WorkspaceID?
    var bump: (id: WorkspaceID, token: Int)?
    var layout = ShelfLayout()
    var page = 0
    @ObservationIgnored var onSelect: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onMoveFocusedWindow: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var onHover: (Bool) -> Void = { _ in }
    func turnPage(by step: Int) { page = min(max(0, page + step), max(0, layout.pageCount - 1)); hot = nil }
}

struct ShelfView: View {
    let model: StageModel, shelf: ShelfModel; @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let shown = shelf.visible || shelf.pinned, layout = shelf.layout
        Group {
            if layout.style == .compact {
                compactDock(shown: shown, layout: layout)
            } else {
                cardsDock(shown: shown, layout: layout)
            }
        }
        .scaleEffect(shown || reduceMotion ? 1 : 0.96, anchor: .top).offset(y: shown || reduceMotion ? 0 : -12).opacity(shown ? 1 : 0)
        .animation(Motion.animation(Motion.drop), value: shown)
        .animation(Motion.animation(Motion.hover), value: shelf.mode)
        .animation(Motion.animation(Motion.hover), value: layout.style)
        .onHover { shelf.onHover($0) }
        .onChange(of: model.activeID, initial: true) { _, id in
            if let index = model.cards.firstIndex(where: { $0.id == id }) {
                shelf.page = shelf.layout.pageIndex(for: index)
            }
        }
        .padding(ShelfLayout.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func cardsDock(shown: Bool, layout: ShelfLayout) -> some View {
        let range = layout.pageRange(for: shelf.page)
        let slice = Array(model.cards[min(range.lowerBound, model.cards.count)..<min(range.upperBound, model.cards.count)])
        return HStack(spacing: ShelfLayout.spacing) {
            if layout.isPaged { pageButton(-1) }
            HStack(spacing: ShelfLayout.spacing) {
                ForEach(Array(slice.enumerated()), id: \.element.id) { offset, card in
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
    }

    private func compactDock(shown: Bool, layout: ShelfLayout) -> some View {
        let range = layout.pageRange(for: shelf.page)
        let slice = Array(model.cards[min(range.lowerBound, model.cards.count)..<min(range.upperBound, model.cards.count)])
        return HStack(spacing: ShelfLayout.compactSpacing) {
            if layout.isPaged { pageButton(-1) }
            HStack(spacing: ShelfLayout.compactSpacing) {
                ForEach(Array(slice.enumerated()), id: \.element.id) { offset, card in
                    let idx = range.lowerBound + offset
                    CompactShelfPill(card: card, model: model, shelf: shelf, width: layout.pillWidth(at: idx))
                }
            }.frame(width: layout.rowWidth, alignment: .center)
            if layout.isPaged { pageButton(1) }
        }
        .padding(.horizontal, ShelfLayout.compactPaddingX)
        .padding(.vertical, ShelfLayout.compactPaddingY)
        .frame(height: ShelfLayout.compactDockHeight)
        .stageSurface(.floatingDock(cornerRadius: ShelfLayout.compactDockHeight / 2, tint: shelf.mode == .drop ? .accentColor.opacity(0.20) : nil))
        .overlay {
            if shelf.mode == .drop {
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.50), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private func pageButton(_ step: Int) -> some View {
        let title = step < 0 ? tr("Previous page", "上一页") : tr("Next page", "下一页")
        let disabled = step < 0 ? shelf.page == 0 : shelf.page >= shelf.layout.pageCount - 1
        let isCompact = shelf.layout.style == .compact
        return ShelfPageButton(
            step: step, title: title,
            width: isCompact ? ShelfLayout.compactArrowWidth : ShelfLayout.arrowWidth,
            height: isCompact ? ShelfLayout.compactPillHeight : shelf.layout.cardHeight,
            isCompact: isCompact, disabled: disabled
        ) {
            shelf.turnPage(by: step)
        }
    }
}

private struct ShelfPageButton: View {
    let step: Int, title: String, width: CGFloat, height: CGFloat, isCompact: Bool, disabled: Bool, action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: isCompact ? 10.5 : 12, weight: .semibold))
                .foregroundStyle(disabled ? .tertiary : hovering ? .primary : .secondary)
                .frame(width: width, height: height)
                .background(hovering && !disabled ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: isCompact ? 11 : 9, style: .continuous))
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

private struct CompactShelfPill: View {
    let card: WorkspaceCard, model: StageModel, shelf: ShelfModel, width: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var bounce = 0
    private var isActive: Bool { card.id == model.activeID }
    private var isHot: Bool { shelf.hot == card.id }

    var body: some View {
        let isDark = colorScheme == .dark
        let isDropSource = shelf.mode == .drop && isActive
        let pids = card.appPIDs
        let shownPIDs = Array(pids.prefix(3))
        let tip = model.hotkeys[card.id].map { "\(card.label) · \(card.layout.title)  \($0)" } ?? "\(card.label) · \(card.layout.title)"

        HStack(spacing: 6) {
            if isHot {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 9, height: 9)
            } else if card.isEmpty && !isActive {
                Circle()
                    .strokeBorder(card.color.color, lineWidth: 1.5)
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .fill(card.color.color)
                    .frame(width: 7, height: 7)
                    .shadow(color: isActive ? card.color.color.opacity(0.70) : .clear, radius: 3)
            }

            Text(card.label)
                .font(.system(size: 12, weight: isActive || isHot ? .semibold : .medium))
                .foregroundStyle(isHot ? Color.white : Color.primary.opacity(isActive ? 1 : (isDark ? 0.88 : 0.86)))
                .lineLimit(1)

            if !pids.isEmpty && !isHot {
                HStack(spacing: -4) {
                    ForEach(shownPIDs, id: \.self) { pid in
                        if let icon = model.icon(pid) {
                            Image(decorative: icon, scale: 2)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 14, height: 14)
                                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder((isDark ? Color.black : .white).opacity(0.35), lineWidth: 0.6))
                                .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                        }
                    }
                    if pids.count > 3 {
                        Text("+\(pids.count - 3)")
                            .font(.system(size: 9, weight: .bold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.leading, 6)
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(width: width, height: ShelfLayout.compactPillHeight)
        .background {
            if isHot {
                Capsule().fill(card.color.color.gradient)
            } else {
                Capsule().fill(.primary.opacity(hovering && !isActive ? (isDark ? 0.10 : 0.07) : 0))
                if isActive {
                    Capsule().fill(card.color.color.opacity(isDark ? 0.24 : 0.16))
                }
            }
        }
        .overlay {
            if isHot {
                Capsule().strokeBorder(Color.white.opacity(isDark ? 0.85 : 0.65), lineWidth: 1.25)
            } else if isActive {
                Capsule().strokeBorder(card.color.color.opacity(isDark ? 0.56 : 0.46), lineWidth: 1)
            }
        }
        .overlay(alignment: .bottom) {
            if isActive && !isHot {
                Capsule()
                    .fill(card.color.color)
                    .frame(width: 12, height: 2)
                    .padding(.bottom, 2)
            }
        }
        .shadow(color: isHot ? card.color.color.opacity(0.45) : .clear, radius: 6, y: 1)
        .opacity(isDropSource ? 0.45 : 1)
        .scaleEffect(isHot ? 1.035 : (hovering && !isDropSource ? 1.02 : 1))
        .keyframeAnimator(initialValue: 1.0, trigger: bounce) { c, s in c.scaleEffect(s) } keyframes: { _ in SpringKeyframe(1.14, duration: 0.16); SpringKeyframe(1.0, duration: 0.28) }
        .animation(Motion.animation(Motion.hover), value: hovering)
        .animation(Motion.animation(Motion.hover), value: isHot)
        .animation(Motion.animation(Motion.select), value: isActive)
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onTapGesture { shelf.onSelect(card.id) }
        .contextMenu { Button(tr("Move Current Window Here", "将当前窗口移到这里")) { shelf.onMoveFocusedWindow(card.id) } }
        .onChange(of: shelf.bump?.token) { _, _ in if shelf.bump?.id == card.id { bounce += 1 } }
        .help(tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.label)
        .accessibilityValue(card.summary(current: isActive))
        .accessibilityAction { shelf.onSelect(card.id) }
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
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
        applyLayout(ShelfLayout(band: CGSize(width: band.width + 2 * ShelfLayout.margin, height: band.height + 2 * ShelfLayout.margin), count: count, style: .cards),
                    band: band, pinned: pinned, style: .cards, activeID: nil, cards: [])
    }

    func layout(band: CGRect, cards: [WorkspaceCard], pinned: Bool, style: ShelfStyle, activeID: WorkspaceID? = nil) {
        let widths = style == .compact ? cards.map { ShelfLayout.compactPillWidth(label: $0.label, appCount: $0.appPIDs.count) } : []
        let computed = ShelfLayout(band: CGSize(width: band.width + 2 * ShelfLayout.margin, height: band.height + 2 * ShelfLayout.margin),
                                   count: cards.count, style: style, compactWidths: widths)
        applyLayout(computed, band: band, pinned: pinned, style: style, activeID: activeID, cards: cards)
    }

    private func applyLayout(_ layout: ShelfLayout, band: CGRect, pinned: Bool, style: ShelfStyle, activeID: WorkspaceID?, cards: [WorkspaceCard]) {
        if shelf.style != style { shelf.style = style }
        if shelf.layout != layout {
            let oldStart = shelf.layout.pageRange(for: shelf.page).lowerBound
            shelf.layout = layout
            if let activeID, let idx = cards.firstIndex(where: { $0.id == activeID }) {
                shelf.page = layout.pageIndex(for: idx)
            } else {
                shelf.page = layout.pageIndex(for: min(oldStart, max(0, layout.count - 1)))
            }
        }
        let size = layout.panelSize
        frame = CGRect(x: band.midX - size.width / 2, y: band.minY - ShelfLayout.margin, width: size.width, height: size.height)
        panel.place(frame)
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
        let range = layout.pageRange(for: shelf.page)
        let dy: CGFloat = layout.style == .compact ? -8 : -5
        for slot in 0..<range.count {
            let idx = range.lowerBound + slot
            guard cards.indices.contains(idx), layout.pillRect(slot: slot, on: shelf.page).insetBy(dx: -5, dy: dy).contains(local) else { continue }
            return cards[idx].id
        }
        return nil
    }
    func contains(_ point: CGPoint) -> Bool { isVisible && frame.insetBy(dx: -8, dy: -8).contains(point) }
    func thumbFrame(of id: WorkspaceID, in cards: [WorkspaceCard]) -> CGRect? {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return nil }
        let range = shelf.layout.pageRange(for: shelf.page)
        guard range.contains(i) else { return nil }
        let r = shelf.layout.pillRect(slot: i - range.lowerBound, on: shelf.page)
        return CGRect(x: frame.minX + r.minX, y: frame.minY + r.minY, width: r.width, height: r.height)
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
