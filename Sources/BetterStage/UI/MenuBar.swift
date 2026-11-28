import AppKit
import Observation
import SwiftUI
import WorkspaceCore

/// The current workspace's layout icon and name, then one dot per workspace: the current one
/// stretches and glows, workspaces with windows are solid, empty ones a ring.
final class MarksView: NSView {
    struct Mark: Equatable {
        var color: StageColor
        var isActive: Bool
        var isEmpty: Bool
    }

    static let dot: CGFloat = 7
    static let pill: CGFloat = 22
    static let spacing: CGFloat = 5
    static let inset: CGFloat = 6
    static let icon: CGFloat = 16
    static let iconGap: CGFloat = 4
    static let titleGap: CGFloat = 8
    static let maxTitleWidth: CGFloat = 140

    private var layers: [CALayer] = []
    private(set) var marks: [Mark] = []
    private let iconView = NSImageView()
    /// The name is drawn rather than shown in an NSTextField: a text field inside a status item
    /// makes macOS snapshot the item for the menu bar again on every frame, at a steady CPU cost.
    private var title = ""
    /// Measured when the name changes, not on every layout.
    private var titleWidth: CGFloat = 0
    private var titleFrame: CGRect = .zero
    private var layoutMode: LayoutMode?
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let titleHeight: CGFloat = 16
    var onHover: (Bool) -> Void = { _ in }

    /// The width the status item needs.
    var fittingWidth: CGFloat {
        let dots = marks.map { $0.isActive ? Self.pill : Self.dot }.reduce(0, +) + CGFloat(max(marks.count - 1, 0)) * Self.spacing
        return Self.inset + leadingWidth + dots + Self.inset
    }

    private static func width(of title: String) -> CGFloat {
        guard !title.isEmpty else { return 0 }
        // The text is drawn a few points in from either side.
        return min(ceil((title as NSString).size(withAttributes: [.font: titleFont]).width) + 6, maxTitleWidth)
    }

    /// Icon and name, with the gap before the dots.
    private var leadingWidth: CGFloat {
        let content = (layoutMode == nil ? 0 : Self.icon) + (layoutMode != nil && titleWidth > 0 ? Self.iconGap : 0) + titleWidth
        return content > 0 ? content + Self.titleGap : 0
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .labelColor
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func layout() {
        super.layout()
        layoutLeading()
        apply(animated: false)
    }

    private func layoutLeading() {
        var x = Self.inset
        iconView.isHidden = layoutMode == nil
        if layoutMode != nil {
            iconView.frame = CGRect(x: x, y: (bounds.height - Self.icon) / 2, width: Self.icon, height: Self.icon)
            x += Self.icon + Self.iconGap
        }
        let frame = CGRect(x: x, y: (bounds.height - Self.titleHeight) / 2, width: titleWidth, height: Self.titleHeight)
        if frame != titleFrame {
            titleFrame = frame
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !title.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        // Where a label's cell would put it; label color resolves for the menu bar's appearance.
        (title as NSString).draw(with: titleFrame.insetBy(dx: 2, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func update(_ marks: [Mark], title: String, layout: LayoutMode?) {
        if title != self.title || layout != layoutMode {
            if title != self.title {
                self.title = title
                titleWidth = Self.width(of: title)
                needsDisplay = true
            }
            if layout != layoutMode {
                layoutMode = layout
                iconView.image = layout.flatMap { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: $0.title) }?
                    .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
            }
            layoutLeading()
            apply(animated: false)
        }
        guard marks != self.marks else { return }
        let animated = marks.count == self.marks.count
        self.marks = marks
        while layers.count < marks.count {
            let layer = CALayer()
            layer.actions = ["position": SpringAction.stretch, "bounds": SpringAction.stretch, "backgroundColor": NSNull()]
            layer.cornerCurve = .continuous
            self.layer?.addSublayer(layer)
            layers.append(layer)
        }
        while layers.count > marks.count { layers.removeLast().removeFromSuperlayer() }
        apply(animated: animated)
    }

    private func apply(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        var x = Self.inset + leadingWidth
        let midY = bounds.midY
        for (mark, layer) in zip(marks, layers) {
            let width = mark.isActive ? Self.pill : Self.dot
            layer.bounds = CGRect(x: 0, y: 0, width: width, height: Self.dot)
            layer.position = CGPoint(x: x + width / 2, y: midY)
            layer.cornerRadius = Self.dot / 2
            let color = mark.color.cgColor
            if mark.isEmpty && !mark.isActive {
                layer.backgroundColor = .clear
                layer.borderColor = color
                layer.borderWidth = 1.4
            } else {
                layer.backgroundColor = color
                layer.borderWidth = 0
            }
            layer.opacity = mark.isActive ? 1 : 0.78
            layer.shadowColor = color
            layer.shadowOpacity = mark.isActive ? 0.9 : 0
            layer.shadowRadius = 4
            layer.shadowOffset = .zero
            x += width + Self.spacing
        }
        CATransaction.commit()
    }
}

/// What the menu bar panel shows besides the workspaces.
@MainActor
@Observable
final class PanelState {
    struct Notice: Equatable, Identifiable {
        var id: String { text }
        var text: String
        var symbol: String
        var action: String
    }

    var notices: [Notice] = []
    var currentLayout: LayoutMode?
    var dimEnabled = true
    var warningCount = 0
    /// The current workspace is a deck with cards behind the front one.
    var canFan = false
}

struct MenuBarActions {
    var select: (WorkspaceID) -> Void = { _ in }
    var setLayout: (LayoutMode) -> Void = { _ in }
    var setDim: (Bool) -> Void = { _ in }
    var fanDeck: () -> Void = {}
    var notice: (String) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var toggleLaunchAtLogin: () -> Void = {}
    var warnings: () -> [String] = { [] }
    var quit: () -> Void = {}
}

/// The glass panel under the menu bar marks.
struct PanelView: View {
    let model: StageModel
    let panel: PanelState
    let actions: MenuBarActions
    let dismiss: () -> Void
    let resize: (CGSize) -> Void
    @State private var visibleCard: WorkspaceID?

    var body: some View {
        let dimTitle = tr("Dim other apps' windows", "调暗其他 App 窗口")
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("Workspaces", "工作区")).font(.headline)
                workspaceGrid
            }
            if !panel.notices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(panel.notices) { notice in
                        Button { actions.notice(notice.action) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Image(systemName: notice.symbol).foregroundStyle(.orange)
                                Text(notice.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(PressableStyle(scale: 0.98))
                    }
                }
            }
            if let layout = panel.currentLayout, let current = model.card(model.activeID) {
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Layout", "布局")).font(.body)
                        Text(current.label).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Picker(tr("Workspace layout", "工作区布局"), selection: Binding(get: { layout }, set: { actions.setLayout($0) })) {
                        ForEach(LayoutMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if panel.canFan {
                    Button(tr("Fan Out Deck…", "展开牌组…")) {
                        dismiss()
                        actions.fanDeck()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }
            }
            Toggle(isOn: Binding(get: { panel.dimEnabled }, set: { actions.setDim($0) })) {
                Text(dimTitle).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel(dimTitle)
            Divider()
            HStack {
                Button(tr("Settings…", "设置…")) {
                    dismiss()
                    actions.openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                if panel.warningCount > 0 {
                    Button(panel.warningCount == 1 ? tr("1 warning", "1 条警告")
                           : tr("\(panel.warningCount) warnings", "\(panel.warningCount) 条警告")) {
                        dismiss()
                        actions.openSettings()
                    }
                    .foregroundStyle(.orange)
                }
                Spacer()
                Button(tr("Quit and Restore Windows", "退出并恢复窗口")) { actions.quit() }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
        }
        .padding(16)
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: \.size, action: resize)
    }

    private var workspaceGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        let rows = min(3, (model.cards.count + 2) / 3)
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(model.cards) { card in
                    PanelCard(card: card, model: model) {
                        dismiss()
                        actions.select(card.id)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(3)
        }
        .scrollPosition(id: $visibleCard, anchor: .center)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: model.cards.count > 9)
        .frame(height: CGFloat(rows) * PanelCard.height + CGFloat(max(0, rows - 1)) * 8 + 6)
        .onAppear { visibleCard = model.activeID }
        .onChange(of: model.activeID) { _, id in visibleCard = id }
    }
}

private struct PanelCard: View {
    let card: WorkspaceCard
    let model: StageModel
    let action: () -> Void
    static let height: CGFloat = 66
    @State private var hovering = false

    var body: some View {
        let isActive = card.id == model.activeID
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                WorkspaceIcons(card: card, model: model, width: 82, height: 32)
                Text(card.label)
                    .font(.callout.weight(isActive ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background {
                shape.fill(.primary.opacity(isActive ? 0.1 : hovering ? 0.06 : 0.04))
                if isActive { shape.fill(card.color.color.opacity(0.12)) }
            }
            .overlay {
                shape.strokeBorder(isActive ? card.color.color : .primary.opacity(0.08), lineWidth: isActive ? 1.5 : 0.5)
            }
            .overlay(alignment: .topTrailing) {
                if isActive {
                    Image(systemName: "checkmark").font(.caption2.bold())
                        .padding(6).accessibilityHidden(true)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle(scale: 0.96))
        .onHover { hovering = $0 }
        .animation(Motion.animation(Motion.hover), value: hovering)
        .accessibilityLabel(card.label)
        .accessibilityValue(card.summary(current: isActive))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(model.hotkeys[card.id].map { "\(card.label)  \($0)" } ?? card.label)
    }
}

/// The status item: marks in the menu bar, the glass panel on click, a classic menu on right-click.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let marks = MarksView(frame: .zero)
    private let popover = NSPopover()
    /// Closes the panel on a click in another app, which a transient popover misses while
    /// Better Stage is not the active app.
    private var outsideClickMonitor: Any?
    let panel = PanelState()
    var actions = MenuBarActions()
    var onHover: (Bool) -> Void = { _ in }
    var onPanelVisibilityChange: () -> Void = {}

    init(model: StageModel) {
        super.init()
        guard let button = item.button else { return }
        button.image = nil
        button.title = ""
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("Better Stage")
        marks.frame = button.bounds
        marks.autoresizingMask = [.width, .height]
        marks.onHover = { [weak self] in self?.onHover($0) }
        button.addSubview(marks)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: panelView(model))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        self.host = host
        self.model = model
    }

    private var host: NSHostingController<PanelView>?
    private weak var model: StageModel?

    private func panelView(_ model: StageModel) -> PanelView {
        PanelView(model: model, panel: panel, actions: actions, dismiss: { [weak popover] in
            popover?.performClose(nil)
        }, resize: { [weak popover] size in
            // AppKit reuses contentSize when a workspace switch moves the status item.
            guard let popover, popover.contentSize != size else { return }
            popover.contentSize = size
        })
    }

    var isPanelShown: Bool { popover.isShown }

    func update(_ marks: [MarksView.Mark], label: String, layout: LayoutMode?) {
        self.marks.update(marks, title: label, layout: layout)
        // Every change to the item has it drawn again for the menu bar; most refreshes change nothing.
        let length = self.marks.fittingWidth
        if item.length != length { item.length = length }
        let accessibilityLabel = tr("Better Stage: \(label)", "Better Stage：\(label)")
        if item.button?.accessibilityLabel() != accessibilityLabel { item.button?.setAccessibilityLabel(accessibilityLabel) }
    }

    /// The marks' frame in AX coordinates, where the shelf hangs from.
    var marksFrame: CGRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return ScreenSpace.toAX(window.convertToScreen(button.convert(button.bounds, to: nil)))
    }

    @objc private func clicked() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            item.menu = makeMenu()
            button.performClick(nil)
            item.menu = nil
            return
        }
        if popover.isShown { popover.performClose(nil) } else { showPanel() }
    }

    func showPanel() {
        guard let button = item.button, !popover.isShown else { return }
        if let model { host?.rootView = panelView(model) }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard popover.isShown, let window = button.window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(statusItemMoved(_:)),
                                               name: NSWindow.didMoveNotification, object: window)
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.popover.performClose(nil) }
            }
        }
        onPanelVisibilityChange()
    }

    @objc private func statusItemMoved(_ notification: Notification) {
        if let button = item.button { popover.positioningRect = button.bounds }
    }

    func popoverDidClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        onPanelVisibilityChange()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: tr("Settings…", "设置…"), key: ",") { [weak self] in self?.actions.openSettings() })
        let warnings = actions.warnings()
        if !warnings.isEmpty {
            let entry = NSMenuItem(title: tr("Warnings (\(warnings.count))", "警告（\(warnings.count)）"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            warnings.forEach { sub.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }
            entry.submenu = sub
            menu.addItem(entry)
        }
        let login = ClosureMenuItem(title: LoginItem.isAvailable ? tr("Launch at Login", "登录时启动")
                                    : tr("Launch at Login (requires .app)", "登录时启动（需运行 .app）")) { [weak self] in
            self?.actions.toggleLaunchAtLogin()
        }
        login.state = LoginItem.isEnabled ? .on : LoginItem.needsApproval ? .mixed : .off
        menu.addItem(login)
        menu.addItem(.separator())
        // Quitting always puts parked windows back (see AppDelegate); the title says so.
        menu.addItem(NSMenuItem(title: tr("Quit and Restore Windows", "退出并恢复窗口"),
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, key: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() {
        MainActor.assumeIsolated { handler() }
    }
}
