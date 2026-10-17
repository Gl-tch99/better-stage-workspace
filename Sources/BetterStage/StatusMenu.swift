import AppKit
import WorkspaceCore

/// Menu bar entry showing the current workspace and its layout; the menu holds the workspace
/// overview, layout, recovery and configuration actions.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let coordinator: Coordinator
    private let menu = NSMenu()
    /// Symbol and title on the button now; refreshes follow every UI update, most change nothing.
    private var shownTitle: (symbol: String, title: String)?

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        super.init()
        item.button?.imagePosition = .imageLeading
        menu.delegate = self
        item.menu = menu
        coordinator.onChange = { [weak self] in self?.refreshTitle() }
        refreshTitle()
    }

    /// "代码 · BSP" for the active workspace of the display with keyboard focus.
    func refreshTitle() {
        let state = coordinator.state
        guard let button = item.button else { return }
        guard let ws = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }).flatMap(state.workspace) else {
            let symbol = "square.stack.3d.up.fill"
            guard shownTitle?.symbol != symbol || shownTitle?.title != "" else { return }
            shownTitle = (symbol, "")
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Better Stage")
            button.title = ""
            return
        }
        let symbol = ws.layout.symbolName
        let title = " \(ws.label) · \(ws.layout.title)"
        guard shownTitle?.symbol != symbol || shownTitle?.title != title else { return }
        shownTitle = (symbol, title)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.title = title
        button.setAccessibilityLabel("Better Stage：当前工作区 \(ws.label)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = coordinator.state
        let shortcuts = Dictionary(coordinator.config.hotkeys.map { ($0.command, $0.combo) }, uniquingKeysWith: { a, _ in a })

        for display in state.displays {
            for ws in state.workspaces(on: display.id).sorted(by: { $0.index < $1.index }) {
                let count = ws.windowOrder.count
                let title = Self.menuTitle(of: ws) + (count > 0 ? "  ·  \(count)" : "")
                let entry = action(title) { [weak coordinator] in coordinator?.select(ws.id) }
                entry.state = state.activeWorkspace[display.id] == ws.id ? .on : .off
                if let combo = shortcuts[.switchTo(ws.id)] { entry.toolTip = combo.description }
                menu.addItem(entry)
            }
        }

        menu.addItem(.separator())
        if let ws = state.operationDisplay.flatMap({ state.activeWorkspace[$0] }).flatMap(state.workspace) {
            let layout = NSMenuItem(title: "当前工作区布局", action: nil, keyEquivalent: "")
            let layouts = NSMenu()
            for (mode, title) in [(LayoutMode.bsp, "BSP 平铺"), (.stack, "层叠"), (.float, "浮动")] {
                let choice = action(title) { [weak coordinator] in coordinator?.perform(.setLayout(mode)) }
                choice.state = ws.layout == mode ? .on : .off
                if let combo = shortcuts[.setLayout(mode)] { choice.toolTip = combo.description }
                layouts.addItem(choice)
            }
            layout.submenu = layouts
            menu.addItem(layout)
        }
        let live = action("实时预览") { [weak coordinator] in
            guard let coordinator else { return }
            coordinator.setLivePreview(!coordinator.state.strip.livePreview)
        }
        live.state = state.strip.livePreview ? .on : .off
        live.toolTip = "关闭后，其他工作区的预览停在离开时的画面"
        live.isEnabled = coordinator.demo == nil
        menu.addItem(live)
        let dim = action("调暗其他应用的窗口") { [weak coordinator] in
            guard let coordinator else { return }
            coordinator.setDimInactiveWindows(!coordinator.config.dim.enabled)
        }
        dim.state = coordinator.config.dim.enabled ? .on : .off
        dim.toolTip = "只有当前聚焦的应用保持明亮"
        menu.addItem(dim)
        let theme = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let themes = NSMenu()
        for (value, title) in [(Theme.system, "跟随系统"), (.dark, "深色"), (.light, "浅色")] {
            let choice = action(title) { [weak coordinator] in coordinator?.setTheme(value) }
            choice.state = coordinator.config.theme == value ? .on : .off
            themes.addItem(choice)
        }
        theme.submenu = themes
        menu.addItem(theme)
        let login = action(LoginItem.isAvailable ? "登录时启动" : "登录时启动（需从 .app 运行）") { [weak coordinator] in
            coordinator?.toggleLaunchAtLogin()
        }
        login.state = LoginItem.isEnabled ? .on : LoginItem.needsApproval ? .mixed : .off
        if LoginItem.needsApproval { login.toolTip = "请在“系统设置 › 通用 › 登录项与扩展”中允许" }
        menu.addItem(login)
        let move = NSMenuItem(title: "将当前窗口移到", action: nil, keyEquivalent: "")
        let moveMenu = NSMenu()
        for ws in state.workspaces.sorted(by: { $0.index < $1.index }) {
            moveMenu.addItem(action(Self.menuTitle(of: ws)) { [weak coordinator] in
                coordinator?.perform(.moveWindow(ws.id))
            })
        }
        move.submenu = moveMenu
        move.isEnabled = state.focusedWindow != nil
        menu.addItem(move)

        menu.addItem(.separator())
        if coordinator.demo == nil {
            if !Permissions.hasAccessibility {
                menu.addItem(action("授予“辅助功能”权限…") { Permissions.openAccessibilitySettings() })
            }
            if !Permissions.hasScreenRecording {
                menu.addItem(action("授予“屏幕录制”权限…") { Permissions.openScreenRecordingSettings() })
            }
        }
        menu.addItem(action("打开配置文件") { ConfigStore.reveal() })
        menu.addItem(action("重新加载配置") { [weak coordinator] in coordinator?.reloadConfig() })
        if !coordinator.warnings.isEmpty {
            let warnings = NSMenuItem(title: "配置提示（\(coordinator.warnings.count)）", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            coordinator.warnings.forEach { sub.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }
            warnings.submenu = sub
            menu.addItem(warnings)
        }
        menu.addItem(.separator())
        // Quitting always puts parked windows back (see AppDelegate); the title says so.
        menu.addItem(NSMenuItem(title: "退出并恢复所有窗口", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// "1  代码" for a named workspace, "工作区 2" otherwise.
    private static func menuTitle(of ws: Workspace) -> String {
        ws.name.map { "\(ws.index)  \($0)" } ?? "工作区 \(ws.index)"
    }

    private func action(_ title: String, _ handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, handler: handler)
        return item
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() {
        MainActor.assumeIsolated { handler() }
    }
}
