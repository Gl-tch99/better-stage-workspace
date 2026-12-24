import AppKit
import Observation
import SwiftUI
import WorkspaceCore

final class MarksView: NSView {
    struct Mark: Equatable { var color: StageColor, isActive: Bool, isEmpty: Bool }
    static let dot: CGFloat = 7, pill: CGFloat = 22, spacing: CGFloat = 5, inset: CGFloat = 6, icon: CGFloat = 16, iconGap: CGFloat = 4, titleGap: CGFloat = 8, maxTitleWidth: CGFloat = 140
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium), titleHeight: CGFloat = 16
    private var layers: [CALayer] = []
    private(set) var marks: [Mark] = []
    private let iconView = NSImageView()
    private var title = "", titleWidth: CGFloat = 0, titleFrame: CGRect = .zero, layoutMode: LayoutMode?, isZoomed = false
    var onHover: (Bool) -> Void = { _ in }

    var fittingWidth: CGFloat { Self.inset * 2 + leadingWidth + marks.reduce(0) { $0 + ($1.isActive ? Self.pill : Self.dot) } + CGFloat(max(marks.count - 1, 0)) * Self.spacing }
    private var leadingWidth: CGFloat { let c = (layoutMode == nil ? 0 : Self.icon) + (layoutMode != nil && titleWidth > 0 ? Self.iconGap : 0) + titleWidth; return c > 0 ? c + Self.titleGap : 0 }

    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = false
        iconView.imageScaling = .scaleProportionallyDown; iconView.contentTintColor = .labelColor; addSubview(iconView)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTrackingArea(self) }
    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func layout() { super.layout(); layoutLeading(); apply(animated: false) }

    private func layoutLeading() {
        var x = Self.inset; iconView.isHidden = layoutMode == nil
        if layoutMode != nil { iconView.frame = CGRect(x: x, y: (bounds.height - Self.icon) / 2, width: Self.icon, height: Self.icon); x += Self.icon + Self.iconGap }
        let f = CGRect(x: x, y: (bounds.height - Self.titleHeight) / 2, width: titleWidth, height: Self.titleHeight); if f != titleFrame { titleFrame = f; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !title.isEmpty else { return }
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(with: titleFrame.insetBy(dx: 2, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
    }

    func update(_ marks: [Mark], title: String, layout: LayoutMode?, isZoomed: Bool = false) {
        if title != self.title || layout != layoutMode || isZoomed != self.isZoomed {
            if title != self.title { self.title = title; titleWidth = title.isEmpty ? 0 : min(ceil((title as NSString).size(withAttributes: [.font: Self.titleFont]).width) + 6, Self.maxTitleWidth); needsDisplay = true }
            if layout != layoutMode || isZoomed != self.isZoomed {
                layoutMode = layout; self.isZoomed = isZoomed
                let symbol = isZoomed ? "arrow.up.left.and.arrow.down.right" : layout?.symbolName
                let desc = isZoomed ? tr("Zoomed", "已放大") : layout?.title
                iconView.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: desc) }?.withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
            }
            layoutLeading(); apply(animated: false)
        }
        guard marks != self.marks else { return }
        let animated = marks.count == self.marks.count; self.marks = marks
        while layers.count < marks.count {
            let l = CALayer(); l.actions = ["position": SpringAction.stretch, "bounds": SpringAction.stretch, "backgroundColor": NSNull()]
            l.cornerCurve = .continuous; self.layer?.addSublayer(l); layers.append(l)
        }
        while layers.count > marks.count { layers.removeLast().removeFromSuperlayer() }
        apply(animated: animated)
    }

    private func apply(animated: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(!animated); var x = Self.inset + leadingWidth
        for (mark, layer) in zip(marks, layers) {
            let w = mark.isActive ? Self.pill : Self.dot
            layer.bounds = CGRect(x: 0, y: 0, width: w, height: Self.dot); layer.position = CGPoint(x: x + w / 2, y: bounds.midY); layer.cornerRadius = Self.dot / 2
            let c = mark.color.cgColor
            if mark.isEmpty && !mark.isActive { layer.backgroundColor = .clear; layer.borderColor = c; layer.borderWidth = 1.4 } else { layer.backgroundColor = c; layer.borderWidth = 0 }
            layer.opacity = mark.isActive ? 1 : 0.78; layer.shadowColor = c; layer.shadowOpacity = mark.isActive ? 0.9 : 0; layer.shadowRadius = 4; layer.shadowOffset = .zero; x += w + Self.spacing
        }
        CATransaction.commit()
    }
}

@MainActor @Observable
final class PanelState {
    struct Notice: Equatable, Identifiable { var id: String { text }; var text: String, symbol: String, action: String }
    var notices: [Notice] = []
    var currentLayout: LayoutMode?
    var dimEnabled = false
    var shelfPinned = false
    var fanOnHold = false
    var warningCount = 0
    var canFan = false
    var canZoom = false
    var isZoomed = false
    var tuckedCount = 0
    var zoomHotkey: String? = nil
    var presets: [WorkspacePreset] = []
}

struct MenuBarActions {
    var select: (WorkspaceID) -> Void = { _ in }, setLayout: (LayoutMode) -> Void = { _ in }, setDim: (Bool) -> Void = { _ in }
    var setShelfPinned: (Bool) -> Void = { _ in }, moveFocusedWindow: (WorkspaceID) -> Void = { _ in }, openOverview: () -> Void = {}
    var fanDeck: () -> Void = {}, toggleZoom: () -> Void = {}, notice: (String) -> Void = { _ in }, openSettings: () -> Void = {}, toggleLaunchAtLogin: () -> Void = {}, warnings: () -> [String] = { [] }, quit: () -> Void = {}
    var saveWorkspacePreset: () -> Void = {}
    var restoreWorkspacePreset: () -> Void = {}
    var deleteWorkspacePreset: () -> Void = {}
    var restoreWorkspacePresetByID: (UUID) -> Void = { _ in }
    var deleteWorkspacePresetByID: (UUID) -> Void = { _ in }
}

struct PanelView: View {
    let model: StageModel, panel: PanelState, actions: MenuBarActions, dismiss: () -> Void, resize: (CGSize) -> Void
    @State private var visibleCard: WorkspaceID?
    @State private var hoveringOverview = false
    @State private var hoveringQuit = false
    @Environment(\.colorScheme) private var colorScheme

    static let panelWidth: CGFloat = 404

    var body: some View {
        let isDark = colorScheme == .dark
        let current = model.card(model.activeID)
        let dimTitle = tr("Dim other apps' windows", "调暗其他 App 窗口")
        let pinTitle = tr("Pin shelf to screen", "固定显示预览架")

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                if let current {
                    Circle()
                        .fill(current.color.color)
                        .frame(width: 8, height: 8)
                        .shadow(color: current.color.color.opacity(0.65), radius: 3)
                    Text(current.label)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(current.isEmpty ? tr("Empty", "空") : tr("\(current.windowCount)", "\(current.windowCount)"))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                } else {
                    Text(tr("Workspaces", "工作区")).font(.system(size: 14, weight: .semibold))
                }
                Spacer(minLength: 8)
                Button {
                    dismiss()
                    actions.openOverview()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .semibold))
                        Text(tr("Overview", "总览")).font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.primary.opacity(hoveringOverview ? 1 : 0.82))
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .background(.primary.opacity(hoveringOverview ? (isDark ? 0.14 : 0.10) : (isDark ? 0.08 : 0.05)), in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(isDark ? 0.14 : 0.10), lineWidth: 0.5))
                }
                .buttonStyle(PressableStyle(scale: 0.96))
                .onHover { hoveringOverview = $0 }
                .help(tr("Open Overview (Hold ⌥)", "打开总览（长按 ⌥）"))
            }

            workspaceGrid

            // Workspace Presets
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(tr("Workspace Presets", "工作区预设"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        actions.saveWorkspacePreset()
                    } label: {
                        Label(
                            tr("Save Preset", "保存预设"),
                            systemImage: "plus"
                        )
                        .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                }

                if panel.presets.isEmpty {
                    Text(tr(
                        "No saved presets yet. Save your current layout to get started.",
                        "尚无保存的预设。保存当前布局以开始使用。"
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                } else {
                    ForEach(panel.presets) { preset in
                        HStack(spacing: 8) {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)

                            Text(preset.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            Button {
                                dismiss()
                                actions.restoreWorkspacePresetByID(preset.id)
                            } label: {
                                Text(tr("Restore", "恢复"))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.borderless)

                            Button {
                                actions.deleteWorkspacePresetByID(preset.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                            .help(tr("Delete preset", "删除预设"))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            .primary.opacity(isDark ? 0.07 : 0.045),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                    }
                }
            }
            .padding(.top, 2)

            Divider().opacity(0.6)

            if !panel.notices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(panel.notices) { n in
                        Button { actions.notice(n.action) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: n.symbol)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.orange)
                                    .frame(width: 24, height: 24)
                                    .background(.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                Text(n.text)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                if !n.action.isEmpty {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.orange.opacity(0.8))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(.orange.opacity(isDark ? 0.13 : 0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.orange.opacity(0.28), lineWidth: 0.75))
                        }.buttonStyle(PressableStyle(scale: 0.985))
                    }
                }
            }

            // Control Deck Card
            VStack(alignment: .leading, spacing: 10) {
                if let layout = panel.currentLayout, let current {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(tr("Layout", "布局")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 4) {
                                Circle().fill(current.color.color).frame(width: 5.5, height: 5.5)
                                Text(current.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        HStack(spacing: 4) {
                            ForEach(LayoutMode.allCases, id: \.self) { mode in
                                let selected = mode == layout
                                Button { actions.setLayout(mode) } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: mode.symbolName).font(.system(size: 11, weight: .semibold))
                                        Text(mode.title).font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    }
                                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background {
                                        if selected {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(current.color.color.opacity(isDark ? 0.22 : 0.15))
                                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(current.color.color.opacity(isDark ? 0.55 : 0.45), lineWidth: 1))
                                        }
                                    }
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(PressableStyle(scale: 0.97))
                            }
                        }
                        .padding(3)
                        .background(.primary.opacity(isDark ? 0.07 : 0.05), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .animation(Motion.animation(Motion.hover), value: layout)

                        if panel.canFan {
                            Button {
                                dismiss()
                                actions.fanDeck()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "rectangle.stack").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(current.color.color)
                                    Text(tr("Fan Out Deck", "展开牌组")).font(.system(size: 12, weight: .medium))
                                    Spacer()
                                    if panel.fanOnHold { KeyCap(text: "⌃⌥", size: 9.5) }
                                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6.5)
                                .background(.primary.opacity(isDark ? 0.08 : 0.055), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(.primary.opacity(isDark ? 0.10 : 0.08), lineWidth: 0.5))
                            }.buttonStyle(PressableStyle(scale: 0.98))
                        }
                        if panel.canZoom || panel.isZoomed {
                            Button {
                                dismiss()
                                actions.toggleZoom()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: panel.isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(current.color.color)
                                    Text(panel.isZoomed
                                        ? tr("Restore Tiled Layout (\(panel.tuckedCount) tucked)", "恢复平铺布局（已暂存 \(panel.tuckedCount) 个窗口）")
                                        : tr("Zoom Current Window", "全屏放大当前窗口"))
                                        .font(.system(size: 12, weight: panel.isZoomed ? .semibold : .medium))
                                    Spacer()
                                    if let hk = panel.zoomHotkey, !hk.isEmpty { KeyCap(text: hk, size: 9.5) }
                                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6.5)
                                .background(panel.isZoomed ? current.color.color.opacity(isDark ? 0.22 : 0.15) : .primary.opacity(isDark ? 0.08 : 0.055),
                                            in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .strokeBorder(panel.isZoomed ? current.color.color.opacity(isDark ? 0.55 : 0.45) : .primary.opacity(isDark ? 0.10 : 0.08),
                                                  lineWidth: panel.isZoomed ? 1 : 0.5))
                            }.buttonStyle(PressableStyle(scale: 0.98))
                        }
                    }
                    Divider().opacity(0.6)
                }

                VStack(spacing: 8) {
                    quickToggleRow(icon: "rectangle.topthird.inset.filled", title: pinTitle, isOn: Binding(get: { panel.shelfPinned }, set: { actions.setShelfPinned($0) }))
                    quickToggleRow(icon: "circle.lefthalf.filled", title: dimTitle, isOn: Binding(get: { panel.dimEnabled }, set: { actions.setDim($0) }))
                }
            }
            .padding(11)
            .background(.primary.opacity(isDark ? 0.05 : 0.038), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(isDark ? 0.09 : 0.07), lineWidth: 0.5))

            // Footer
            HStack(spacing: 8) {
                Button {
                    dismiss()
                    actions.openSettings()
                } label: {
                    Label(tr("Settings…", "设置…"), systemImage: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.primary.opacity(isDark ? 0.07 : 0.05), in: Capsule())
                }
                .keyboardShortcut(",", modifiers: .command)

                if panel.warningCount > 0 {
                    Button {
                        dismiss()
                        actions.openSettings()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5))
                            Text(panel.warningCount == 1 ? tr("1 warning", "1 条警告") : tr("\(panel.warningCount) warnings", "\(panel.warningCount) 条警告"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.orange.opacity(0.14), in: Capsule())
                    }
                }

                Spacer()

                Button { actions.quit() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "power").font(.system(size: 10.5, weight: .semibold))
                        Text(tr("Quit", "退出")).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(hoveringQuit ? Color.red : Color.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(hoveringQuit ? Color.red.opacity(0.12) : Color.clear, in: Capsule())
                }
                .onHover { hoveringQuit = $0 }
                .help(tr("Quit and Restore Windows", "退出并恢复窗口"))
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: Self.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: \.size, action: resize)
    }

    private func quickToggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(title).font(.system(size: 12))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityLabel(title)
    }

    private var workspaceGrid: some View {
        let rows = min(3, max(1, (model.cards.count + 2) / 3))
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(model.cards) { card in
                    PanelCard(card: card, model: model, select: {
                        dismiss()
                        actions.select(card.id)
                    }, moveHere: {
                        dismiss()
                        actions.moveFocusedWindow(card.id)
                    })
                }
            }.scrollTargetLayout().padding(3)
        }
        .scrollPosition(id: $visibleCard, anchor: .center)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: model.cards.count > 9)
        .frame(height: CGFloat(rows) * PanelCard.height + CGFloat(max(0, rows - 1)) * 8 + 6)
        .onAppear { visibleCard = model.activeID }
        .onChange(of: model.activeID) { _, id in visibleCard = id }
    }
}

struct PanelCard: View {
    let card: WorkspaceCard, model: StageModel, select: () -> Void, moveHere: () -> Void
    static let height: CGFloat = 82
    static let layoutHeaderHeight: CGFloat = 12
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let isActive = card.id == model.activeID
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        Button(action: select) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Image(systemName: card.isZoomed ? "arrow.up.left.and.arrow.down.right" : card.layout.symbolName)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(card.isZoomed ? AnyShapeStyle(card.color.color) : AnyShapeStyle(.secondary))
                }
                .frame(height: Self.layoutHeaderHeight)
                .padding(.horizontal, 2)

                WorkspaceIcons(card: card, model: model, width: 102, height: 38)
                    .padding(.top, 2)
                    .padding(.bottom, 4)

                HStack(spacing: 4.5) {
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(card.color.color)
                    } else {
                        Circle().fill(card.color.color).frame(width: 5.5, height: 5.5)
                    }
                    Text(card.label)
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if !card.isEmpty {
                        Text("\(card.windowCount)")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4.5).padding(.vertical, 1)
                            .background(.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                    }
                }
                .padding(.horizontal, 2)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .frame(maxWidth: .infinity).frame(height: Self.height)
            .background {
                shape.fill(.primary.opacity(isActive ? 0.09 : hovering ? 0.075 : 0.04))
                if isActive { shape.fill(card.color.color.opacity(isDark ? 0.16 : 0.12)) }
            }
            .overlay {
                shape.strokeBorder(isActive ? card.color.color : .primary.opacity(hovering ? 0.20 : 0.10), lineWidth: isActive ? 1.5 : 0.75)
            }
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle(scale: 0.96))
        .onHover { hovering = $0 }
        .animation(Motion.animation(Motion.hover), value: hovering)
        .contextMenu {
            Button(tr("Move Current Window Here", "将当前窗口移到这里"), action: moveHere).disabled(isActive)
        }
        .accessibilityLabel(card.label)
        .accessibilityValue(card.summary(current: isActive))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(card.label)
    }
}

@MainActor
final class MenuBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength), marks = MarksView(frame: .zero), panelWindow = OverlayPanel(level: StageLevel.overlay), appearance: StageAppearance
    private static let shadowMargin: CGFloat = 16; private var panelShown = false, monitors: [Any] = [], host: NSHostingView<AnyView>?; private weak var model: StageModel?
    let panel = PanelState(); var actions = MenuBarActions(), onHover: (Bool) -> Void = { _ in }, onPanelVisibilityChange: () -> Void = {}
    private(set) var panelContentSize: CGSize = .zero; var panelFrame: CGRect { panelWindow.frame }; var isPanelShown: Bool { panelShown }

    init(model: StageModel, appearance: StageAppearance? = nil) {
        self.appearance = appearance ?? .shared; super.init(); guard let button = item.button else { return }
        button.image = nil; button.title = ""; button.target = self; button.action = #selector(clicked); button.sendAction(on: [.leftMouseUp, .rightMouseUp]); button.setAccessibilityLabel("Better Stage")
        marks.frame = button.bounds; marks.autoresizingMask = [.width, .height]; marks.onHover = { [weak self] in self?.onHover($0) }; button.addSubview(marks)
        self.model = model; self.host = panelWindow.host(hostedPanel(model), appearance: self.appearance)
    }

    private func hostedPanel(_ model: StageModel) -> some View {
        PanelView(model: model, panel: panel, actions: actions, dismiss: { [weak self] in self?.closePanel() }, resize: { [weak self] size in
            guard let self, self.panelContentSize != size else { return }; self.panelContentSize = size; if self.panelShown { self.repositionPanel() }
        }).stageSurface(.popoverPanel(cornerRadius: 16)).padding(Self.shadowMargin)
    }

    func update(_ marks: [MarksView.Mark], label: String, layout: LayoutMode?, isZoomed: Bool = false) {
        self.marks.update(marks, title: label, layout: layout, isZoomed: isZoomed); let length = self.marks.fittingWidth; if item.length != length { item.length = length }
        let acc = tr("Better Stage: \(label)", "Better Stage：\(label)"); if item.button?.accessibilityLabel() != acc { item.button?.setAccessibilityLabel(acc) }
        if panelShown { repositionPanel() }
    }

    var marksFrame: CGRect? { guard let b = item.button, let w = b.window else { return nil }; return ScreenSpace.toAX(w.convertToScreen(b.convert(b.bounds, to: nil))) }

    @objc private func clicked() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true { closePanel(); item.menu = makeMenu(); button.performClick(nil); item.menu = nil; return }
        if panelShown { closePanel() } else { showPanel() }
    }

    func showPanel() {
        guard let button = item.button, !panelShown else { return }
        if let model { host?.rootView = AnyView(hostedPanel(model).environment(appearance)) }
        if panelContentSize == .zero, let host { let f = host.fittingSize; panelContentSize = CGSize(width: max(PanelView.panelWidth, f.width - 2 * Self.shadowMargin), height: max(220, f.height - 2 * Self.shadowMargin)) }
        panelShown = true; repositionPanel(); panelWindow.ignoresMouseEvents = false; panelWindow.alphaValue = 0; panelWindow.orderFrontRegardless(); panelWindow.fade(to: 1, duration: 0.16)
        if let window = button.window { NotificationCenter.default.addObserver(self, selector: #selector(statusItemMoved(_:)), name: NSWindow.didMoveNotification, object: window) }
        if monitors.isEmpty {
            let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            monitors = [
                NSEvent.addGlobalMonitorForEvents(matching: mouse) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.panelShown, !self.panelWindow.frame.contains(NSEvent.mouseLocation), self.item.button?.window?.frame.contains(NSEvent.mouseLocation) != true else { return }
                        self.closePanel()
                    }
                },
                NSEvent.addLocalMonitorForEvents(matching: mouse) { [weak self] e in if let self, self.panelShown, e.window !== self.panelWindow, e.window !== self.item.button?.window { self.closePanel() }; return e },
                NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in guard let self, self.panelShown, e.keyCode == 53 else { return e }; self.closePanel(); return nil },
            ].compactMap { $0 }
        }
        onPanelVisibilityChange()
    }

    func closePanel() {
        guard panelShown else { return }; panelShown = false; NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        monitors.forEach(NSEvent.removeMonitor); monitors.removeAll(); onPanelVisibilityChange(); panelWindow.dismissFadeOut(duration: 0.12) { [weak self] in self?.panelShown == false }
    }

    private func repositionPanel() {
        let w = max(panelContentSize.width, PanelView.panelWidth), h = max(panelContentSize.height, 220)
        let vis = (item.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first).map { ScreenSpace.toAX($0.visibleFrame) } ?? CGRect(x: 0, y: 30, width: 1440, height: 870)
        let anchor = marksFrame, minX = vis.minX + 8
        let x = min(max((anchor?.midX ?? vis.midX) - w / 2, minX), max(minX, vis.maxX - w - 8)), y = max(vis.minY + 4, (anchor?.maxY ?? vis.minY) + 6)
        panelWindow.place(CGRect(x: x - Self.shadowMargin, y: y - Self.shadowMargin, width: w + 2 * Self.shadowMargin, height: h + 2 * Self.shadowMargin))
    }

    @objc private func statusItemMoved(_ notification: Notification) { if panelShown { repositionPanel() } }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu(); menu.addItem(ClosureMenuItem(title: tr("Settings…", "设置…"), key: ",") { [weak self] in self?.actions.openSettings() })
        menu.addItem(ClosureMenuItem(
            title: tr("Save Workspace Preset…", "保存工作区预设…")
        ) { [weak self] in
            self?.actions.saveWorkspacePreset()
        })
        menu.addItem(ClosureMenuItem(
            title: tr("Restore Workspace Preset…", "恢复工作区预设…")
        ) { [weak self] in
            self?.actions.restoreWorkspacePreset()
        })
        menu.addItem(ClosureMenuItem(
            title: tr("Delete Workspace Preset…", "删除工作区预设…")
        ) { [weak self] in
            self?.actions.deleteWorkspacePreset()
        })
        let warnings = actions.warnings()
        if !warnings.isEmpty {
            let entry = NSMenuItem(title: tr("Warnings (\(warnings.count))", "警告（\(warnings.count)）"), action: nil, keyEquivalent: "")
            let sub = NSMenu(); warnings.forEach { sub.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }; entry.submenu = sub; menu.addItem(entry)
        }
        let login = ClosureMenuItem(title: LoginItem.isAvailable ? tr("Launch at Login", "登录时启动") : tr("Launch at Login (requires .app)", "登录时启动（需运行 .app）")) { [weak self] in self?.actions.toggleLaunchAtLogin() }
        login.state = LoginItem.isEnabled ? .on : LoginItem.needsApproval ? .mixed : .off; menu.addItem(login); menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: tr("Quit and Restore Windows", "退出并恢复窗口"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")); return menu
    }
}

@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @Sendable @MainActor () -> Void
    init(title: String, key: String = "", handler: @escaping @Sendable @MainActor () -> Void) { self.handler = handler; super.init(title: title, action: #selector(run), keyEquivalent: key); target = self }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func run() { MainActor.assumeIsolated { handler() } }
}
