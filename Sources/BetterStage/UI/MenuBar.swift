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
    private var title = "", titleWidth: CGFloat = 0, titleFrame: CGRect = .zero, layoutMode: LayoutMode?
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

    func update(_ marks: [Mark], title: String, layout: LayoutMode?) {
        if title != self.title || layout != layoutMode {
            if title != self.title { self.title = title; titleWidth = title.isEmpty ? 0 : min(ceil((title as NSString).size(withAttributes: [.font: Self.titleFont]).width) + 6, Self.maxTitleWidth); needsDisplay = true }
            if layout != layoutMode { layoutMode = layout; iconView.image = layout.flatMap { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: $0.title) }?.withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium)) }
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
    var warningCount = 0
    var canFan = false
}

struct MenuBarActions {
    var select: (WorkspaceID) -> Void = { _ in }, setLayout: (LayoutMode) -> Void = { _ in }, setDim: (Bool) -> Void = { _ in }
    var fanDeck: () -> Void = {}, notice: (String) -> Void = { _ in }, openSettings: () -> Void = {}, toggleLaunchAtLogin: () -> Void = {}, warnings: () -> [String] = { [] }, quit: () -> Void = {}
}

struct PanelView: View {
    let model: StageModel, panel: PanelState, actions: MenuBarActions, dismiss: () -> Void, resize: (CGSize) -> Void
    @State private var visibleCard: WorkspaceID?
    var body: some View {
        let dimTitle = tr("Dim other apps' windows", "调暗其他 App 窗口")
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) { Text(tr("Workspaces", "工作区")).font(.headline); workspaceGrid }
            if !panel.notices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(panel.notices) { n in
                        Button { actions.notice(n.action) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Image(systemName: n.symbol).foregroundStyle(.orange); Text(n.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }.font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity, alignment: .leading).padding(9).background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }.buttonStyle(PressableStyle(scale: 0.98))
                    }
                }
            }
            if let layout = panel.currentLayout, let current = model.card(model.activeID) {
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) { Text(tr("Layout", "布局")).font(.body); Text(current.label).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(minLength: 0)
                    Picker(tr("Workspace layout", "工作区布局"), selection: Binding(get: { layout }, set: { actions.setLayout($0) })) {
                        ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if panel.canFan { Button(tr("Fan Out Deck…", "展开牌组…")) { dismiss(); actions.fanDeck() }.buttonStyle(.link).font(.system(size: 12)) }
            }
            Toggle(isOn: Binding(get: { panel.dimEnabled }, set: { actions.setDim($0) })) { Text(dimTitle).frame(maxWidth: .infinity, alignment: .leading) }
                .toggleStyle(.switch).controlSize(.small).accessibilityLabel(dimTitle)
            Divider()
            HStack {
                Button(tr("Settings…", "设置…")) { dismiss(); actions.openSettings() }.keyboardShortcut(",", modifiers: .command)
                if panel.warningCount > 0 {
                    Button(panel.warningCount == 1 ? tr("1 warning", "1 条警告") : tr("\(panel.warningCount) warnings", "\(panel.warningCount) 条警告")) { dismiss(); actions.openSettings() }.foregroundStyle(.orange)
                }
                Spacer(); Button(tr("Quit and Restore Windows", "退出并恢复窗口")) { actions.quit() }
            }.buttonStyle(.borderless).font(.system(size: 12))
        }.padding(16).frame(width: 384).fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGSize.self, of: \.size, action: resize)
    }

    private var workspaceGrid: some View {
        let rows = min(3, (model.cards.count + 2) / 3)
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(model.cards) { card in PanelCard(card: card, model: model) { dismiss(); actions.select(card.id) } }
            }.scrollTargetLayout().padding(3)
        }.scrollPosition(id: $visibleCard, anchor: .center).scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: model.cards.count > 9)
            .frame(height: CGFloat(rows) * PanelCard.height + CGFloat(max(0, rows - 1)) * 8 + 6).onAppear { visibleCard = model.activeID }.onChange(of: model.activeID) { _, id in visibleCard = id }
    }
}

private struct PanelCard: View {
    let card: WorkspaceCard, model: StageModel, action: () -> Void; static let height: CGFloat = 66; @State private var hovering = false
    var body: some View {
        let isActive = card.id == model.activeID, shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                WorkspaceIcons(card: card, model: model, width: 82, height: 32); Text(card.label).font(.callout.weight(isActive ? .semibold : .medium)).lineLimit(1)
            }.padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: Self.height)
                .background { shape.fill(.primary.opacity(isActive ? 0.10 : hovering ? 0.08 : 0.045)); if isActive { shape.fill(card.color.color.opacity(0.14)) } }
                .overlay { shape.strokeBorder(isActive ? card.color.color : .primary.opacity(0.12), lineWidth: isActive ? 1.5 : 0.75) }
                .overlay(alignment: .topTrailing) { if isActive { Image(systemName: "checkmark").font(.caption2.bold()).padding(6).accessibilityHidden(true) } }.contentShape(shape)
        }.buttonStyle(PressableStyle(scale: 0.96)).onHover { hovering = $0 }.animation(Motion.animation(Motion.hover), value: hovering)
            .accessibilityLabel(card.label).accessibilityValue(card.summary(current: isActive))
            .accessibilityAddTraits(isActive ? .isSelected : []).help(model.hotkeys[card.id].map { "\(card.label)  \($0)" } ?? card.label)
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

    func update(_ marks: [MarksView.Mark], label: String, layout: LayoutMode?) {
        self.marks.update(marks, title: label, layout: layout); let length = self.marks.fittingWidth; if item.length != length { item.length = length }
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
        if panelContentSize == .zero, let host { let f = host.fittingSize; panelContentSize = CGSize(width: max(384, f.width - 2 * Self.shadowMargin), height: max(220, f.height - 2 * Self.shadowMargin)) }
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
        let w = max(panelContentSize.width, 384), h = max(panelContentSize.height, 220)
        let vis = (item.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first).map { ScreenSpace.toAX($0.visibleFrame) } ?? CGRect(x: 0, y: 30, width: 1440, height: 870)
        let anchor = marksFrame, minX = vis.minX + 8
        let x = min(max((anchor?.midX ?? vis.midX) - w / 2, minX), max(minX, vis.maxX - w - 8)), y = max(vis.minY + 4, (anchor?.maxY ?? vis.minY) + 6)
        panelWindow.place(CGRect(x: x - Self.shadowMargin, y: y - Self.shadowMargin, width: w + 2 * Self.shadowMargin, height: h + 2 * Self.shadowMargin))
    }

    @objc private func statusItemMoved(_ notification: Notification) { if panelShown { repositionPanel() } }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu(); menu.addItem(ClosureMenuItem(title: tr("Settings…", "设置…"), key: ",") { [weak self] in self?.actions.openSettings() })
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

final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void
    init(title: String, key: String = "", handler: @escaping @MainActor () -> Void) { self.handler = handler; super.init(title: title, action: #selector(run), keyEquivalent: key); target = self }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func run() { MainActor.assumeIsolated { handler() } }
}
