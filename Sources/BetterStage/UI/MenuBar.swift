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
    private let titleField = NSTextField(labelWithString: "")
    private var layoutMode: LayoutMode?
    var onHover: (Bool) -> Void = { _ in }

    /// The width the status item needs.
    var fittingWidth: CGFloat {
        let dots = marks.map { $0.isActive ? Self.pill : Self.dot }.reduce(0, +) + CGFloat(max(marks.count - 1, 0)) * Self.spacing
        return Self.inset + leadingWidth + dots + Self.inset
    }

    private var titleWidth: CGFloat {
        let title = titleField.stringValue
        guard !title.isEmpty, let font = titleField.font else { return 0 }
        // The label cell draws its text a few points in from either side.
        return min(ceil((title as NSString).size(withAttributes: [.font: font]).width) + 6, Self.maxTitleWidth)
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
        titleField.font = .systemFont(ofSize: 13, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.cell?.truncatesLastVisibleLine = true
        addSubview(iconView)
        addSubview(titleField)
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
        let height = titleField.intrinsicContentSize.height
        titleField.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: titleWidth, height: height)
    }

    func update(_ marks: [Mark], title: String, layout: LayoutMode?) {
        if title != titleField.stringValue || layout != layoutMode {
            titleField.stringValue = title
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
    var livePreview = true
    var isDemo = false
    var warningCount = 0
    /// The current workspace is a deck with cards behind the front one.
    var canFan = false
}

struct MenuBarActions {
    var select: (WorkspaceID) -> Void = { _ in }
    var setLayout: (LayoutMode) -> Void = { _ in }
    var setDim: (Bool) -> Void = { _ in }
    var setLivePreview: (Bool) -> Void = { _ in }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header(tr("Workspaces", "工作区"))
            HStack(alignment: .top, spacing: 8) {
                ForEach(model.cards) { card in
                    PanelCard(card: card, model: model) {
                        dismiss()
                        actions.select(card.id)
                    }
                }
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
                header(tr("Current: \(current.label)", "当前：\(current.label)"))
                Picker("", selection: Binding(get: { layout }, set: { actions.setLayout($0) })) {
                    ForEach(LayoutMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if panel.canFan {
                    Button(tr("Look Through the Deck…", "翻看牌组…")) {
                        dismiss()
                        actions.fanDeck()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }
            }
            VStack(spacing: 8) {
                switchRow(tr("Dim other apps' windows", "调暗其他 App 的窗口"),
                          Binding(get: { panel.dimEnabled }, set: { actions.setDim($0) }))
                switchRow(tr("Live previews of other workspaces", "实时预览其他工作区"),
                          Binding(get: { panel.livePreview }, set: { actions.setLivePreview($0) }))
                    .disabled(panel.isDemo)
            }
            Divider()
            HStack {
                Button(tr("Settings…", "设置…")) {
                    dismiss()
                    actions.openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                if panel.warningCount > 0 {
                    Button(tr("\(panel.warningCount) warnings", "\(panel.warningCount) 条提示")) {
                        dismiss()
                        actions.openSettings()
                    }
                    .foregroundStyle(.orange)
                }
                Spacer()
                Button(tr("Quit and Restore Windows", "退出并恢复所有窗口")) { actions.quit() }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
        }
        .padding(16)
        .frame(width: max(340, CGFloat(model.cards.count) * 74 + 32))
    }

    private func switchRow(_ title: String, _ isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5))
            Spacer(minLength: 12)
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
    }
}

private struct PanelCard: View {
    let card: WorkspaceCard
    let model: StageModel
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let isActive = card.id == model.activeID
        Button(action: action) {
            VStack(spacing: 5) {
                WorkspaceThumb(card: card, model: model, width: 66, corner: 6)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isActive ? card.color.color : .primary.opacity(0.1), lineWidth: isActive ? 2 : 0.5)
                    }
                    .shadow(color: isActive ? card.color.color.opacity(0.45) : .clear, radius: 6)
                Text(card.label)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(card.isNamed || isActive ? 0.92 : 0.6))
                    .lineLimit(1)
                    .frame(width: 66)
            }
            .scaleEffect(hovering ? 1.05 : 1)
        }
        .buttonStyle(PressableStyle(scale: 0.96))
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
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
        let host = NSHostingController(rootView: PanelView(model: model, panel: panel, actions: actions) { [weak self] in
            self?.popover.performClose(nil)
        })
        popover.contentViewController = host
        self.host = host
        self.model = model
    }

    private var host: NSHostingController<PanelView>?
    private weak var model: StageModel?

    var isPanelShown: Bool { popover.isShown }

    func update(_ marks: [MarksView.Mark], label: String, layout: LayoutMode?) {
        self.marks.update(marks, title: label, layout: layout)
        item.length = self.marks.fittingWidth
        item.button?.setAccessibilityLabel(tr("Better Stage: \(label)", "Better Stage：\(label)"))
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
        if let model { host?.rootView = PanelView(model: model, panel: panel, actions: actions) { [weak self] in self?.popover.performClose(nil) } }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.popover.performClose(nil) }
            }
        }
        onPanelVisibilityChange()
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        onPanelVisibilityChange()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: tr("Settings…", "设置…"), key: ",") { [weak self] in self?.actions.openSettings() })
        let warnings = actions.warnings()
        if !warnings.isEmpty {
            let entry = NSMenuItem(title: tr("Warnings (\(warnings.count))", "提示（\(warnings.count)）"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            warnings.forEach { sub.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }
            entry.submenu = sub
            menu.addItem(entry)
        }
        let login = ClosureMenuItem(title: LoginItem.isAvailable ? tr("Launch at Login", "登录时启动")
                                    : tr("Launch at Login (requires the .app)", "登录时启动（需从 .app 运行）")) { [weak self] in
            self?.actions.toggleLaunchAtLogin()
        }
        login.state = LoginItem.isEnabled ? .on : LoginItem.needsApproval ? .mixed : .off
        menu.addItem(login)
        menu.addItem(.separator())
        // Quitting always puts parked windows back (see AppDelegate); the title says so.
        menu.addItem(NSMenuItem(title: tr("Quit and Restore All Windows", "退出并恢复所有窗口"),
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
