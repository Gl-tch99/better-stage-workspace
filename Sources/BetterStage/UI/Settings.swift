import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WorkspaceCore

/// What the settings window shows, read back from the resolved config after every change.
@MainActor
@Observable
final class SettingsModel {
    struct AppRuleRow: Equatable, Identifiable {
        var id: String { bundleID }
        var bundleID: String
        var follow: Bool
    }

    struct WorkspaceRow: Equatable, Identifiable {
        var id: Int { index }
        var index: Int
        var name: String
        /// nil follows the default layout.
        var layout: LayoutMode?
        var color: StageColor
        var apps: [AppRuleRow]
    }

    struct FloatRow: Equatable, Identifiable {
        var id: String { bundleID + "|" + (title ?? "") }
        var bundleID: String
        var title: String?
    }

    struct HotkeyRow: Equatable, Identifiable {
        var id: Command { command }
        var command: Command
        var action: String
        var combos: [KeyCombo]
    }

    struct HotkeySection: Equatable, Identifiable {
        var id: String { title }
        var title: String
        var rows: [HotkeyRow]
    }

    var language = Language.en
    var theme = Theme.system
    var overviewOn = true
    var fanOnHold = false
    var holdDelay = 1.0
    var shelfPinned = false
    var shelfHeight = 150.0
    var showsWallpaper = true
    var livePreview = true
    var previewFPS = 8.0
    var dimEnabled = true
    var dimAmount = 0.18
    var outerGap = 12.0
    var innerGap = 8.0
    var defaultLayout = LayoutMode.bsp
    var workspaces: [WorkspaceRow] = []
    var floatRules: [FloatRow] = []
    var hotkeySections: [HotkeySection] = []
    var warnings: [String] = []
    var launchAtLogin = false
    var isDemo = false

    func load(_ config: ResolvedConfig, warnings: [String], hotkeyText: (Command) -> String) {
        language = config.language
        theme = config.theme
        overviewOn = config.stage.overviewKey == .option
        fanOnHold = config.stage.fanDeckOnHold
        holdDelay = config.stage.holdDelay
        shelfPinned = config.stage.shelfPinned
        shelfHeight = config.stage.shelfHeight
        showsWallpaper = config.stage.showsWallpaper
        livePreview = config.stage.livePreview
        previewFPS = config.previewFramesPerSecond
        dimEnabled = config.dim.enabled
        dimAmount = config.dim.amount
        outerGap = config.stage.gap
        innerGap = config.layout.innerGap
        defaultLayout = config.layout.defaultMode
        workspaces = config.workspaces.map { ws in
            let apps = config.appRules.filter { $0.value.workspace == ws.id }
                .map { AppRuleRow(bundleID: $0.key, follow: $0.value.follow) }
                .sorted { $0.bundleID < $1.bundleID }
            return WorkspaceRow(index: ws.index, name: ws.name ?? "", layout: ws.layout, color: ws.color, apps: apps)
        }
        floatRules = config.floatRules.map { FloatRow(bundleID: $0.bundleID, title: $0.titleContains) }
        let combos = Dictionary(grouping: config.hotkeys, by: \.command).mapValues { $0.map(\.combo) }
        func section(_ title: String, _ commands: [Command]) -> HotkeySection {
            HotkeySection(title: title, rows: commands.map { HotkeyRow(command: $0, action: hotkeyText($0), combos: combos[$0] ?? []) })
        }
        let ids = config.workspaces.map(\.id)
        hotkeySections = [
            section(tr("Switching", "切换"), ids.map(Command.switchTo) + [.switchNext, .switchPrevious, .backAndForth]),
            section(tr("Moving windows", "移动窗口"), ids.map(Command.moveWindow) + ids.map(Command.moveWindowAndFollow) + [.toggleFloat]),
            section(tr("Focus and swap", "焦点与交换"), Direction.allCases.map(Command.focus) + Direction.allCases.map(Command.swap)),
            section(tr("Layout", "布局"), [.toggleLayout] + LayoutMode.allCases.map(Command.setLayout)
                    + [.resize(.grow), .resize(.shrink), .balance, .rotate]),
        ]
        self.warnings = warnings
        launchAtLogin = LoginItem.isEnabled
    }
}

struct SettingsActions {
    /// Changes the stored settings and applies them.
    var update: ((inout StoredSettings) -> Void) -> Void = { _ in }
    /// Writes the workspaces and app rules together, so rules follow renamed workspaces.
    var writeWorkspaces: ([SettingsModel.WorkspaceRow]) -> Void = { _ in }
    var writeFloatRules: ([SettingsModel.FloatRow]) -> Void = { _ in }
    /// Gives a command exactly these shortcuts, taking them from any other command.
    var setShortcuts: ([KeyCombo], Command) -> Void = { _, _ in }
    var removeAllShortcuts: () -> Void = {}
    /// Global shortcuts are off while one is recorded.
    var pauseShortcuts: (Bool) -> Void = { _ in }
    var toggleLaunchAtLogin: () -> Void = {}
}

/// The tabs of the settings window, in toolbar order.
enum SettingsPane: Int, CaseIterable {
    case general, previews, workspaces, windows, shortcuts, about

    var title: String {
        switch self {
        case .general: tr("General", "通用")
        case .previews: tr("Previews", "预览")
        case .workspaces: tr("Workspaces", "工作区")
        case .windows: tr("Windows", "窗口")
        case .shortcuts: tr("Shortcuts", "快捷键")
        case .about: tr("About", "关于")
        }
    }

    var identifier: NSToolbarItem.Identifier { .init("settings.\(self)") }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .previews: "rectangle.on.rectangle"
        case .workspaces: "square.grid.2x2"
        case .windows: "macwindow"
        case .shortcuts: "command"
        case .about: "info.circle"
        }
    }
}

/// One tab of the settings window. Every tab has the same size, so switching never resizes the window.
private struct SettingsPaneView: View {
    let pane: SettingsPane
    let model: SettingsModel
    let actions: SettingsActions
    let recorder: ShortcutRecorder

    var body: some View {
        Group {
            switch pane {
            case .general: GeneralPane(model: model, actions: actions)
            case .previews: PreviewsPane(model: model, actions: actions)
            case .workspaces: WorkspacesPane(model: model, actions: actions)
            case .windows: WindowsPane(model: model, actions: actions)
            case .shortcuts: ShortcutsPane(model: model, actions: actions, recorder: recorder)
            case .about: AboutPane()
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    static let size = CGSize(width: 600, height: 500)
}

private struct GeneralPane: View {
    let model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        Form {
            if !model.warnings.isEmpty {
                Section(tr("Warnings", "提示")) {
                    ForEach(model.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
            }
            Section {
                Picker(tr("Language", "语言"), selection: binding(model.language) { language in actions.update { $0.language = language.rawValue } }) {
                    ForEach(Language.allCases, id: \.self) { Text($0.nativeName).tag($0) }
                }
                Picker(tr("Appearance", "外观"), selection: binding(model.theme) { theme in actions.update { $0.theme = theme.rawValue } }) {
                    Text(tr("System", "跟随系统")).tag(Theme.system)
                    Text(tr("Dark", "深色")).tag(Theme.dark)
                    Text(tr("Light", "浅色")).tag(Theme.light)
                }
            }
            if !model.isDemo {
                Section {
                    Toggle(tr("Launch at login", "登录时启动"), isOn: Binding(get: { model.launchAtLogin }, set: { _ in actions.toggleLaunchAtLogin() }))
                        .disabled(!LoginItem.isAvailable)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The shelf and what previews show.
private struct PreviewsPane: View {
    let model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        Form {
            Section(tr("Shelf", "预览架")) {
                Toggle(isOn: binding(model.shelfPinned) { on in actions.update { $0.shelf[orNew: .init()].pinned = on } }) {
                    Text(tr("Keep the shelf on screen", "固定显示预览架"))
                    Text(tr("The shelf stays below the menu bar and windows start below it", "预览架常驻在菜单栏下方，窗口从它下面开始"))
                }
                LabeledContent(tr("Height", "高度")) {
                    CommitSlider(value: model.shelfHeight, range: ConfigLoader.shelfHeightRange, step: 1,
                                 format: { "\(Int($0)) pt" }) { height in
                        actions.update { $0.shelf[orNew: .init()].height = height }
                    }
                }
            }
            Section(tr("Pictures", "画面")) {
                Toggle(tr("Show the desktop picture in previews", "预览里显示桌面壁纸"),
                       isOn: binding(model.showsWallpaper) { on in actions.update { $0.shelf[orNew: .init()].showWallpaper = on } })
                Toggle(tr("Live previews of other workspaces", "实时预览其他工作区"),
                       isOn: binding(model.livePreview) { on in actions.update { $0.shelf[orNew: .init()].livePreview = on } })
                LabeledContent(tr("Frame rate", "帧率")) {
                    CommitSlider(value: model.previewFPS, range: ConfigLoader.previewRateRange, step: 1,
                                 format: { "\(Int($0)) fps" }) { fps in
                        actions.update { $0.previewFPS = fps }
                    }
                }
                .disabled(!model.livePreview)
            }
        }
        .formStyle(.grouped)
    }
}

private struct WorkspacesPane: View {
    let model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        Form {
            Section {
                ForEach(model.workspaces) { row in
                    WorkspaceRowView(row: row, defaultLayout: model.defaultLayout) { updated in
                        var rows = model.workspaces
                        if let i = rows.firstIndex(where: { $0.index == updated.index }) { rows[i] = updated }
                        actions.writeWorkspaces(rows)
                    }
                }
            } header: {
                Text(tr("Drop apps from the Dock or Finder on a workspace, or click +: their new windows open there.",
                        "把 Dock 或访达里的 App 拖到工作区上（或点 +），它的新窗口就会打开到那里。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            } footer: {
                HStack {
                    Text(tr("Right-click an app to have it follow its new windows.", "右键点按 App，可以让它在新窗口打开时跟过去。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        actions.writeWorkspaces(Array(model.workspaces.dropLast()))
                    } label: {
                        Image(systemName: "minus").frame(width: 14, height: 14)
                    }
                    .help(tr("Remove the last workspace", "移除最后一个工作区"))
                    .disabled(model.workspaces.count <= 1)
                    Button {
                        var rows = model.workspaces
                        let index = rows.count + 1
                        rows.append(.init(index: index, name: "", layout: nil, color: .default(forIndex: index), apps: []))
                        actions.writeWorkspaces(rows)
                    } label: {
                        Image(systemName: "plus").frame(width: 14, height: 14)
                    }
                    .help(tr("Add a workspace", "添加工作区"))
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct WorkspaceRowView: View {
    let row: SettingsModel.WorkspaceRow
    let defaultLayout: LayoutMode
    let commit: (SettingsModel.WorkspaceRow) -> Void
    @State private var name = ""
    @State private var targeted = false
    @FocusState private var editing: Bool

    /// One line: color, name, the apps whose new windows open here, ⌥N and the layout. Apps
    /// dropped anywhere on the line are added.
    var body: some View {
        HStack(spacing: 10) {
            ColorPicker("", selection: Binding(get: { row.color.color }, set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                var updated = row
                updated.color = StageColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
                commit(updated)
            }), supportsOpacity: false)
            .labelsHidden()
            .controlSize(.small)
            TextField("", text: $name, prompt: Text(tr("Workspace \(row.index)", "工作区 \(row.index)")))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 130)
                .focused($editing)
                .onSubmit { save() }
                .onChange(of: editing) { _, now in if !now { save() } }
                .onChange(of: row.name) { _, value in name = value }
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(row.apps) { app in
                        AppChip(app: app) { follow in
                            var updated = row
                            if let i = updated.apps.firstIndex(of: app) { updated.apps[i].follow = follow }
                            commit(updated)
                        } remove: {
                            var updated = row
                            updated.apps.removeAll { $0 == app }
                            commit(updated)
                        }
                    }
                    Button {
                        pickApp()
                    } label: {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 15))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(tr("Add an app whose new windows open here", "添加 App，它的新窗口会打开到这里"))
                }
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("⌥\(row.index)")
                .font(.system(.callout, design: .rounded).weight(.medium))
                .foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { row.layout ?? defaultLayout }, set: { mode in
                var updated = row
                updated.layout = mode
                commit(updated)
            })) {
                ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            shape.fill(Color.accentColor.opacity(0.12))
                .overlay(shape.strokeBorder(Color.accentColor, lineWidth: 1.5))
                .opacity(targeted ? 1 : 0)
        }
        .padding(.horizontal, -6)
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return true
        } isTargeted: { targeted = $0 }
        .animation(Motion.hover, value: targeted)
        .onAppear { name = row.name }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed != row.name else { return }
        var updated = row
        updated.name = trimmed
        commit(updated)
    }

    private func add(_ urls: [URL]) {
        var updated = row
        for id in bundleIDs(urls) where !updated.apps.contains(where: { $0.bundleID == id }) {
            updated.apps.append(.init(bundleID: id, follow: false))
        }
        if updated != row { commit(updated) }
    }

    private func pickApp() {
        add(pickApps())
    }
}

@MainActor
private func pickApps() -> [URL] {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowsMultipleSelection = true
    return panel.runModal() == .OK ? panel.urls : []
}

private func bundleIDs(_ urls: [URL]) -> [String] {
    urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
}

/// Names and icons of apps by bundle ID, looked up in Launch Services once instead of on every redraw.
@MainActor
private enum AppInfo {
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]

    static func name(_ bundleID: String) -> String {
        if let name = names[bundleID] { return name }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
        names[bundleID] = name
        return name
    }

    static func icon(_ bundleID: String) -> NSImage {
        if let icon = icons[bundleID] { return icon }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
        icons[bundleID] = icon
        return icon
    }
}

private struct AppChip: View {
    let app: SettingsModel.AppRuleRow
    let setFollow: (Bool) -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: AppInfo.icon(app.bundleID))
                .resizable()
                .frame(width: 22, height: 22)
            if app.follow {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .help(AppInfo.name(app.bundleID)
              + (app.follow ? tr(" — follows its new windows", "，新窗口打开时跟过去") : ""))
        .contextMenu {
            Toggle(tr("Follow New Windows", "新窗口打开时跟过去"), isOn: Binding(get: { app.follow }, set: setFollow))
            Button(tr("Remove", "移除"), role: .destructive, action: remove)
        }
    }
}

private struct WindowsPane: View {
    let model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        Form {
            Section(tr("Layout", "布局")) {
                Picker(tr("Layout of new workspaces", "工作区默认布局"),
                       selection: binding(model.defaultLayout) { mode in actions.update { $0.layout[orNew: .init()].defaultMode = mode.configName } }) {
                    ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent(tr("Margin around windows", "窗口外边距")) {
                    CommitSlider(value: model.outerGap, range: ConfigLoader.gapRange, step: 1, format: { "\(Int($0)) pt" }) { gap in
                        actions.update { $0.gaps[orNew: .init()].outer = gap }
                    }
                }
                LabeledContent(tr("Gap between tiles", "平铺窗口间距")) {
                    CommitSlider(value: model.innerGap, range: ConfigLoader.gapRange, step: 1, format: { "\(Int($0)) pt" }) { gap in
                        actions.update { $0.gaps[orNew: .init()].inner = gap }
                    }
                }
            }
            Section(tr("Focus", "专注")) {
                Toggle(tr("Dim other apps' windows", "调暗其他 App 的窗口"),
                       isOn: binding(model.dimEnabled) { on in actions.update { $0.dimInactiveWindows = on } })
                LabeledContent(tr("Dimming", "调暗程度")) {
                    CommitSlider(value: model.dimAmount, range: ConfigLoader.dimRange, step: 0.01,
                                 format: { "\(Int(($0 * 100).rounded()))%" }) { amount in
                        actions.update { $0.dimAmount = amount }
                    }
                }
                .disabled(!model.dimEnabled)
            }
            Section {
                if model.floatRules.isEmpty {
                    Text(tr("No apps float by rule", "没有按规则浮动的 App")).foregroundStyle(.secondary)
                }
                ForEach(Array(model.floatRules.enumerated()), id: \.offset) { offset, rule in
                    FloatRuleView(rule: rule) { updated in
                        var rows = model.floatRules
                        rows[offset] = updated
                        actions.writeFloatRules(rows)
                    } remove: {
                        var rows = model.floatRules
                        rows.remove(at: offset)
                        actions.writeFloatRules(rows)
                    }
                }
            } header: {
                Text(tr("Always float", "始终浮动"))
            } footer: {
                HStack {
                    Text(tr("Windows that cannot be resized float on their own.", "无法调整大小的窗口会自动浮动。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Add App…", "添加 App…")) { add(pickApps()) }
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                add(urls)
                return true
            }
        }
        .formStyle(.grouped)
    }

    private func add(_ urls: [URL]) {
        let added = bundleIDs(urls).filter { id in !model.floatRules.contains { $0.bundleID == id && $0.title == nil } }
        guard !added.isEmpty else { return }
        actions.writeFloatRules(model.floatRules + added.map { SettingsModel.FloatRow(bundleID: $0, title: nil) })
    }
}

/// An app whose windows float, optionally only those whose title contains a text.
private struct FloatRuleView: View {
    let rule: SettingsModel.FloatRow
    let commit: (SettingsModel.FloatRow) -> Void
    let remove: () -> Void
    @State private var title = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppInfo.icon(rule.bundleID))
                .resizable()
                .frame(width: 20, height: 20)
            Text(AppInfo.name(rule.bundleID))
                .help(rule.bundleID)
            Spacer()
            TextField("", text: $title, prompt: Text(tr("Any window title", "任意窗口标题")))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .help(tr("Only windows whose title contains this text float", "只有标题包含这段文字的窗口才浮动"))
                .focused($editing)
                .onSubmit { save() }
                .onChange(of: editing) { _, now in if !now { save() } }
                .onChange(of: rule.title) { _, value in title = value ?? "" }
            Button(action: remove) {
                Image(systemName: "minus.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(tr("Remove", "移除"))
        }
        .onAppear { title = rule.title ?? "" }
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let updated = SettingsModel.FloatRow(bundleID: rule.bundleID, title: trimmed.isEmpty ? nil : trimmed)
        if updated != rule { commit(updated) }
    }
}

/// Held keys, and a shortcut for every command. Only holding ⌥ is on by default; everything else
/// is a click until it is given a shortcut here.
private struct ShortcutsPane: View {
    let model: SettingsModel
    let actions: SettingsActions
    let recorder: ShortcutRecorder
    @State private var confirmingRemoval = false

    private var hasShortcuts: Bool {
        model.hotkeySections.contains { $0.rows.contains { !$0.combos.isEmpty } }
    }

    var body: some View {
        Form {
            Section(tr("Held keys", "按住按键")) {
                Toggle(isOn: binding(model.overviewOn) { on in actions.update { $0.overviewKey = (on ? OverviewKey.option : .off).rawValue } }) {
                    Text(tr("Hold ⌥ to see every workspace", "按住 ⌥ 显示所有工作区"))
                    Text(tr("Shortcuts with ⌥ still act at once", "带 ⌥ 的快捷键仍然立即生效"))
                }
                Toggle(isOn: binding(model.fanOnHold) { on in actions.update { $0.fanDeckOnHold = on } }) {
                    Text(tr("Hold ⌃⌥ to fan out a deck", "按住 ⌃⌥ 展开牌组"))
                    Text(tr("↑ ↓ look through it; letting go brings the card to the front. The menu bar panel fans it out too.",
                            "↑ ↓ 翻看，松开把这张放到最前。菜单栏面板里也能展开。"))
                }
                LabeledContent {
                    CommitSlider(value: model.holdDelay, range: ConfigLoader.holdDelayRange, step: 0.1,
                                 format: { tr(String(format: "%.1f s", $0), String(format: "%.1f 秒", $0)) }) { delay in
                        actions.update { $0.holdDelay = delay }
                    }
                } label: {
                    Text(tr("Hold delay", "按住延迟"))
                    Text(tr("So shortcuts of other apps that start with these keys do not set them off",
                            "避免其他 App 以这些键开头的快捷键误触"))
                }
                .disabled(!model.overviewOn && !model.fanOnHold)
            }
            Section {
                HStack {
                    Text(tr("No shortcuts are set at first. Click + to add one, or a shortcut to change it. Esc cancels.",
                            "默认没有快捷键。点按 + 添加，点按快捷键修改，按 Esc 取消。"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Remove All", "全部移除")) { confirmingRemoval = true }
                        .disabled(!hasShortcuts)
                        .confirmationDialog(tr("Remove every shortcut?", "移除所有快捷键？"), isPresented: $confirmingRemoval) {
                            Button(tr("Remove All", "全部移除"), role: .destructive, action: actions.removeAllShortcuts)
                        }
                }
            }
            ForEach(model.hotkeySections) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        LabeledContent(row.action) {
                            ShortcutField(row: row, recorder: recorder, set: actions.setShortcuts)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { recorder.stop() }
    }
}

/// The shortcuts of one command: click one to record a replacement, + to record another.
private struct ShortcutField: View {
    let row: SettingsModel.HotkeyRow
    let recorder: ShortcutRecorder
    let set: ([KeyCombo], Command) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(row.combos, id: \.self) { combo in
                if isRecording(combo) {
                    prompt
                } else {
                    HStack(spacing: 4) {
                        Button(combo.description) { record(replacing: combo) }
                            .buttonStyle(.plain)
                            .font(.system(.body, design: .rounded).weight(.medium))
                        Button {
                            set(row.combos.filter { $0 != combo }, row.command)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .help(tr("Remove this shortcut", "移除这个快捷键"))
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                }
            }
            if isRecording(nil) {
                prompt
            } else {
                Button { record(replacing: nil) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help(tr("Add a shortcut", "添加快捷键"))
            }
        }
    }

    private var prompt: some View {
        Text(tr("Type a shortcut…", "按下快捷键…"))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(Color.accentColor))
    }

    private func isRecording(_ combo: KeyCombo?) -> Bool {
        recorder.target == ShortcutRecorder.Target(command: row.command, replacing: combo)
    }

    private func record(replacing old: KeyCombo?) {
        let row = row, set = set
        recorder.start(.init(command: row.command, replacing: old)) { combo in
            var combos = row.combos
            if let old, let i = combos.firstIndex(of: old) { combos[i] = combo } else { combos.append(combo) }
            var seen = Set<KeyCombo>()
            set(combos.filter { seen.insert($0).inserted }, row.command)
        }
    }
}

/// Catches the next key pressed with modifiers in the settings window. Esc, a click or the
/// window losing focus cancels.
@MainActor
@Observable
final class ShortcutRecorder {
    struct Target: Equatable {
        let command: Command
        /// The shortcut being replaced; nil adds one.
        let replacing: KeyCombo?
    }

    private(set) var target: Target?
    @ObservationIgnored var onPause: (Bool) -> Void = { _ in }
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var commit: ((KeyCombo) -> Void)?

    func start(_ target: Target, commit: @escaping (KeyCombo) -> Void) {
        stop()
        self.target = target
        self.commit = commit
        onPause(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.consumes(event) ?? false }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        commit = nil
        guard target != nil else { return }
        target = nil
        onPause(false)
    }

    /// Whether the event is the shortcut, or a key that must not reach the window meanwhile.
    private func consumes(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            stop()
            return false
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers = Set<KeyModifier>()
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if event.keyCode == 53, modifiers.isEmpty {
            stop()
            return true
        }
        // A key without modifiers would take plain typing away from every app.
        guard let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: modifiers) else {
            NSSound.beep()
            return true
        }
        let commit = commit
        stop()
        commit?(combo)
        return true
    }
}

/// A slider that writes once the knob is let go, not on every step. It glides without tick marks
/// and snaps the value to `step`.
private struct CommitSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let commit: (Double) -> Void
    @State private var current: Double?

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { current ?? value }, set: { current = snapped($0) }), in: range) { editing in
                if !editing, let current, current != value { commit(current) }
            }
            .frame(width: 180)
            Text(format(current ?? value))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
        .onChange(of: value) { _, _ in current = nil }
    }

    private func snapped(_ v: Double) -> Double {
        // Divided by a whole number, so 0.7 stays 0.7 and not 0.7000000000000001.
        let perUnit = (1 / step).rounded()
        return step < 1 ? (v * perUnit).rounded() / perUnit : (v / step).rounded() * step
    }
}

/// The app, its version and where it comes from.
private struct AboutPane: View {
    private static let repository = URL(string: "https://github.com/nicholasxjy/better-stage-workspace")!
    private static let author = URL(string: "https://github.com/nicholasxjy")!

    /// From the bundle; a bare `swift run` binary has none.
    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return tr("Development build", "开发版本") }
        let full = (info?["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short
        return tr("Version \(full)", "版本 \(full)")
    }

    var body: some View {
        Form {
            Section {
                LabeledContent(tr("Author", "作者")) {
                    Link("nicholasxjy", destination: Self.author)
                }
                LabeledContent(tr("Source code", "源代码")) {
                    Link("github.com/nicholasxjy/better-stage-workspace", destination: Self.repository)
                }
                LabeledContent(tr("License", "许可证")) {
                    Link("GPL-3.0", destination: Self.repository.appending(path: "blob/main/LICENSE"))
                }
            } header: {
                hero
            }
            Section {
                LabeledContent(tr("Found a bug or have an idea?", "遇到问题或有想法？")) {
                    Link(tr("Open an issue", "提交 Issue"), destination: Self.repository.appending(path: "issues"))
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            Text("Better Stage").font(.title.bold()).foregroundStyle(.primary)
            Text(tr("A macOS workspace manager that leaves the screen to your windows.",
                    "把屏幕留给窗口的 macOS 工作区管理器。"))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            // The menu bar at rest: the current workspace glows, the others are dots.
            HStack(spacing: 7) {
                ForEach(Array(StageColor.palette.prefix(5).enumerated()), id: \.offset) { index, color in
                    Circle()
                        .fill(color.color.gradient)
                        .frame(width: 8, height: 8)
                        .shadow(color: index == 0 ? color.color : .clear, radius: 4)
                        .opacity(index == 0 ? 1 : 0.55)
                }
            }
            .padding(.top, 2)
            Text(version)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: Capsule())
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }
}

@MainActor
private func binding<T>(_ value: T, _ set: @escaping (T) -> Void) -> Binding<T> {
    Binding(get: { value }, set: set)
}

/// Toolbar tabs, the standard Mac settings window. A tab is built the first time it shows and then
/// only hidden while another one shows: taking a SwiftUI form out of the window and putting it back
/// lays out every row again, which made each switch stutter.
private final class SettingsTabsController: NSViewController, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "BetterStageSettings")
    private(set) var pane: SettingsPane
    var didSelect: (SettingsPane) -> Void = { _ in }
    private let make: (SettingsPane) -> NSView
    private var built: [SettingsPane: NSView] = [:]

    init(pane: SettingsPane, make: @escaping (SettingsPane) -> NSView) {
        self.pane = pane
        self.make = make
        super.init(nibName: nil, bundle: nil)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: SettingsPaneView.size))
        show(pane)
    }

    func show(_ pane: SettingsPane) {
        self.pane = pane
        build(pane)
        for (other, paneView) in built { paneView.isHidden = other != pane }
        toolbar.selectedItemIdentifier = pane.identifier
        title = pane.title
        view.window?.title = pane.title
        didSelect(pane)
    }

    /// Builds the tabs not shown yet, one per turn of the run loop, so even the first switch to
    /// one is instant.
    func buildRest() {
        guard let next = SettingsPane.allCases.first(where: { built[$0] == nil }) else { return }
        build(next)
        built[next]?.isHidden = true
        view.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in self?.buildRest() }
    }

    private func build(_ pane: SettingsPane) {
        guard built[pane] == nil else { return }
        let paneView = make(pane)
        paneView.frame = view.bounds
        paneView.autoresizingMask = [.width, .height]
        view.addSubview(paneView)
        built[pane] = paneView
    }

    @objc private func pick(_ item: NSToolbarItem) {
        if let pane = SettingsPane.allCases.first(where: { $0.identifier == item.itemIdentifier }), pane != self.pane { show(pane) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.identifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.identifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.identifier)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = SettingsPane.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(pick(_:))
        return item
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model = SettingsModel()
    var actions = SettingsActions()
    let recorder = ShortcutRecorder()
    /// `--demo` covers the screen with its desktop; settings go above it.
    var level = NSWindow.Level.normal
    private var window: NSWindow?
    /// Kept while the window is closed and across a rebuild.
    private var pane = SettingsPane.general

    func show() {
        recorder.onPause = actions.pauseShortcuts
        if window == nil {
            let tabs = makeTabs()
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbar = tabs.toolbar
            window.toolbarStyle = .preference
            window.title = tabs.pane.title
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.level = level
            self.window = window
            buildRestSoon(tabs)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Rebuilt so every text is drawn again in a new language.
    func rebuild() {
        guard let window, window.isVisible else {
            self.window = nil
            return
        }
        let tabs = makeTabs()
        window.contentViewController = tabs
        window.toolbar = tabs.toolbar
        window.title = tabs.pane.title
        buildRestSoon(tabs)
    }

    /// After the window has opened, not while it animates in.
    private func buildRestSoon(_ tabs: SettingsTabsController) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tabs] in tabs?.buildRest() }
    }

    private func makeTabs() -> SettingsTabsController {
        let tabs = SettingsTabsController(pane: pane) { [model, actions, recorder] pane in
            NSHostingView(rootView: SettingsPaneView(pane: pane, model: model, actions: actions, recorder: recorder))
        }
        tabs.didSelect = { [weak self] pane in
            self?.pane = pane
            self?.recorder.stop()
        }
        return tabs
    }

    func windowDidResignKey(_ notification: Notification) {
        recorder.stop()
    }

    func windowWillClose(_ notification: Notification) {
        recorder.stop()
        // Back to a menu bar app without a Dock icon.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }
}

// MARK: First launch

@MainActor
@Observable
final class OnboardingModel {
    var accessibility = false
    var screenRecording = false
    var stageManagerOff = true
    var allDone: Bool { accessibility && screenRecording && stageManagerOff }
}

private struct OnboardingView: View {
    let model: OnboardingModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("Welcome to Better Stage", "欢迎使用 Better Stage")).font(.title2.bold())
                Text(tr("Three things, and your screen belongs to your windows.", "完成三件事，屏幕就交给你的窗口。"))
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                step(1, done: model.accessibility, title: tr("Accessibility", "辅助功能"),
                     detail: tr("To move and arrange windows", "用来移动和排列窗口"),
                     action: tr("Allow…", "授权…")) { Permissions.askForAccessibility() }
                Divider()
                step(2, done: model.screenRecording, title: tr("Screen Recording", "屏幕录制"),
                     detail: tr("For live previews. Reopen Better Stage after allowing it",
                                "用于实时预览，授权后需重新打开 Better Stage"),
                     action: tr("Allow…", "授权…")) { Permissions.askForScreenRecording() }
                Divider()
                step(3, done: model.stageManagerOff, title: tr("Turn off Stage Manager", "关闭系统的台前调度"),
                     detail: tr("Both at once get in each other's way", "两者同时开启会互相干扰"),
                     action: tr("Open Desktop & Dock", "打开桌面与程序坞")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }
            .padding(.horizontal, 14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                Text(model.allDone ? tr("All set. This window closes by itself.", "全部完成，这个窗口会自动关闭。")
                     : tr("This window closes by itself once all three are done.", "三步都完成后，这个窗口会自动关闭。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("Later", "稍后"), action: close)
            }
        }
        .padding(24)
        .frame(width: 500)
        .animation(Motion.select, value: model.allDone)
    }

    private func step(_ n: Int, done: Bool, title: String, detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(.quaternary))
                if done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Text("\(n)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if done {
                Text(tr("Done", "已完成")).font(.callout).foregroundStyle(.green)
            } else {
                Button(action, action: perform)
            }
        }
        .padding(.vertical, 12)
        .animation(Motion.select, value: done)
    }
}

/// Shown at launch while a permission is missing or the system Stage Manager is on; checks
/// every second and closes itself once everything is in order.
@MainActor
final class OnboardingController: NSObject, NSWindowDelegate {
    private let model = OnboardingModel()
    private var window: NSWindow?
    private var timer: Timer?

    var isNeeded: Bool {
        check()
        return !model.allDone
    }

    func show() {
        check()
        guard !model.allDone else { return }
        if window == nil {
            let host = NSHostingController(rootView: OnboardingView(model: model) { [weak self] in self?.close() })
            let window = NSWindow(contentViewController: host)
            window.title = "Better Stage"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        // At launch macOS may turn down the activation, which would leave the window behind others.
        window?.orderFrontRegardless()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.check()
                if self.model.allDone {
                    self.timer?.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.close() }
                }
            }
        }
    }

    private func check() {
        model.accessibility = Permissions.hasAccessibility
        model.screenRecording = Permissions.hasScreenRecording
        model.stageManagerOff = !Permissions.systemStageManagerEnabled
    }

    private func close() {
        timer?.invalidate()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }
}
