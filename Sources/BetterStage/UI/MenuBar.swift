import AppKit
import Observation
import SwiftUI
import WorkspaceCore

/// One dot per workspace in the menu bar: the current one stretches and glows, workspaces with
/// windows are solid, empty ones a ring.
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

    private var layers: [CALayer] = []
    private(set) var marks: [Mark] = []
    var onHover: (Bool) -> Void = { _ in }

    static func width(for marks: [Mark]) -> CGFloat {
        let widths = marks.map { $0.isActive ? pill : dot }
        return widths.reduce(0, +) + CGFloat(max(marks.count - 1, 0)) * spacing + 2 * inset
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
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
        apply(animated: false)
    }

    func update(_ marks: [Mark]) {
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
        var x = Self.inset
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
    var openConfig: () -> Void = {}
    var reloadConfig: () -> Void = {}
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
                    Button(tr("\(panel.warningCount) config warnings", "\(panel.warningCount) 条配置提示")) {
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

    func update(_ marks: [MarksView.Mark], label: String) {
        item.length = MarksView.width(for: marks)
        self.marks.update(marks)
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
        onPanelVisibilityChange()
    }

    func popoverDidClose(_ notification: Notification) {
        onPanelVisibilityChange()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: tr("Settings…", "设置…"), key: ",") { [weak self] in self?.actions.openSettings() })
        menu.addItem(ClosureMenuItem(title: tr("Open Config File", "打开配置文件")) { [weak self] in self?.actions.openConfig() })
        menu.addItem(ClosureMenuItem(title: tr("Reload Config", "重新加载配置")) { [weak self] in self?.actions.reloadConfig() })
        let warnings = actions.warnings()
        if !warnings.isEmpty {
            let entry = NSMenuItem(title: tr("Config Warnings (\(warnings.count))", "配置提示（\(warnings.count)）"), action: nil, keyEquivalent: "")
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
