import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WorkspaceCore

@MainActor @Observable
final class SettingsModel {
    struct AppRuleRow: Equatable, Identifiable { var id: String { bundleID }; var bundleID: String, follow: Bool }
    struct WorkspaceRow: Equatable, Identifiable {
        var id: Int { index }; var index: Int, name: String, layout: LayoutMode?, color: StageColor, apps: [AppRuleRow], shortcut: String? = nil
    }
    struct FloatRow: Equatable, Identifiable { var id: String { bundleID + "|" + (title ?? "") }; var bundleID: String, title: String? }
    struct HotkeyRow: Equatable, Identifiable { var id: Command { command }; var command: Command, action: String, combos: [KeyCombo] }
    struct HotkeySection: Equatable, Identifiable { var id: String { title }; var title: String, rows: [HotkeyRow] }

    var language = Language.en
    var theme = Theme.system
    var style = InterfaceStyle.classic
    var containerStyle = ContainerStyle.glass
    var containerOpacity = 0.16
    var containerBlur = 1.0
    var overviewOn = true
    var fanOnHold = false
    var holdDelay = 1.0
    var shelfPinned = false
    var shelfHeight = 104.0
    var dimEnabled = false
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
        language = config.language; theme = config.theme; style = config.style
        containerStyle = config.container.style; containerOpacity = config.container.opacity; containerBlur = config.container.blur
        overviewOn = config.stage.overviewKey == .option; fanOnHold = config.stage.fanDeckOnHold; holdDelay = config.stage.holdDelay
        shelfPinned = config.stage.shelfPinned; shelfHeight = config.stage.shelfHeight
        dimEnabled = config.dim.enabled; dimAmount = config.dim.amount; outerGap = config.stage.gap; innerGap = config.layout.innerGap; defaultLayout = config.layout.defaultMode
        let combos = Dictionary(grouping: config.hotkeys, by: \.command).mapValues { $0.map(\.combo) }
        workspaces = config.workspaces.map { ws in
            let apps = config.appRules.filter { $0.value.workspace == ws.id }.map { AppRuleRow(bundleID: $0.key, follow: $0.value.follow) }.sorted { $0.bundleID < $1.bundleID }
            return WorkspaceRow(index: ws.index, name: ws.name ?? "", layout: ws.layout, color: ws.color, apps: apps, shortcut: combos[.switchTo(ws.id)]?.first?.description)
        }
        floatRules = config.floatRules.map { FloatRow(bundleID: $0.bundleID, title: $0.titleContains) }
        func sec(_ t: String, _ cmds: [Command]) -> HotkeySection {
            HotkeySection(title: t, rows: cmds.map { HotkeyRow(command: $0, action: hotkeyText($0), combos: combos[$0] ?? []) })
        }
        let ids = config.workspaces.map(\.id)
        hotkeySections = [
            sec(tr("Switching", "切换"), ids.map(Command.switchTo) + [.switchNext, .switchPrevious, .backAndForth]),
            sec(tr("Moving windows", "移动窗口"), ids.map(Command.moveWindow) + ids.map(Command.moveWindowAndFollow) + [.toggleFloat]),
            sec(tr("Deck", "牌组"), [.previousDeckApp, .nextDeckApp]),
            sec(tr("Focus and swap", "焦点与交换"), Direction.allCases.map(Command.focus) + Direction.allCases.map(Command.swap)),
            sec(tr("Layout", "布局"), [.toggleLayout] + LayoutMode.allCases.map(Command.setLayout) + [.resize(.grow), .resize(.shrink), .balance, .rotate]),
        ]
        self.warnings = warnings; launchAtLogin = LoginItem.isEnabled
    }
}

struct SettingsActions {
    var update: ((inout StoredSettings) -> Void) -> Void = { _ in }
    var previewContainer: (ContainerSettings) -> Void = { _ in }
    var commitContainer: (ContainerSettings) -> Void = { _ in }
    var writeWorkspaces: ([SettingsModel.WorkspaceRow]) -> Void = { _ in }
    var writeFloatRules: ([SettingsModel.FloatRow]) -> Void = { _ in }
    var setShortcuts: ([KeyCombo], Command) -> Void = { _, _ in }
    var removeAllShortcuts: () -> Void = {}, pauseShortcuts: (Bool) -> Void = { _ in }, toggleLaunchAtLogin: () -> Void = {}
}

enum SettingsPane: Int, CaseIterable {
    case general, shelf, workspaces, windows, shortcuts, about
    var identifier: NSToolbarItem.Identifier { .init("settings.\(self)") }
    var title: String { switch self { case .general: tr("General", "通用"); case .shelf: tr("Shelf", "预览架"); case .workspaces: tr("Workspaces", "工作区"); case .windows: tr("Windows", "窗口"); case .shortcuts: tr("Shortcuts", "快捷键"); case .about: tr("About", "关于") } }
    var symbol: String { switch self { case .general: "gearshape"; case .shelf: "rectangle.on.rectangle"; case .workspaces: "square.grid.2x2"; case .windows: "macwindow"; case .shortcuts: "command"; case .about: "info.circle" } }
}

private struct SettingsPaneView: View {
    let pane: SettingsPane, model: SettingsModel, actions: SettingsActions, recorder: ShortcutRecorder
    static let size = CGSize(width: 600, height: 500)
    var body: some View {
        Group {
            switch pane {
            case .general: GeneralPane(model: model, actions: actions); case .shelf: ShelfPane(model: model, actions: actions)
            case .workspaces: WorkspacesPane(model: model, actions: actions); case .windows: WindowsPane(model: model, actions: actions)
            case .shortcuts: ShortcutsPane(model: model, actions: actions, recorder: recorder); case .about: AboutPane()
            }
        }.frame(width: Self.size.width, height: Self.size.height)
    }
}

private struct SliderRow: View {
    let title: String, detail: String?, value: Double, range: ClosedRange<Double>, step: Double, format: (Double) -> String, onPreview: ((Double) -> Void)?, commit: (Double) -> Void
    init(_ title: String, detail: String? = nil, value: Double, range: ClosedRange<Double>, step: Double, format: @escaping (Double) -> String, onPreview: ((Double) -> Void)? = nil, commit: @escaping (Double) -> Void) {
        self.title = title; self.detail = detail; self.value = value; self.range = range; self.step = step; self.format = format; self.onPreview = onPreview; self.commit = commit
    }
    var body: some View { LabeledContent { CommitSlider(value: value, range: range, step: step, format: format, onPreview: onPreview, commit: commit) } label: { Text(title); if let detail { Text(detail) } } }
}

private struct CommitTextField: View {
    let title: String, prompt: String, source: String, width: CGFloat, commit: (String) -> Void
    @State private var text = ""; @FocusState private var editing: Bool
    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder).frame(width: width).focused($editing)
            .onSubmit { commit(text) }.onChange(of: editing) { _, now in if !now { commit(text) } }.onChange(of: source) { _, v in text = v }.onAppear { text = source }
    }
}

private struct CommitSlider: View {
    let value: Double, range: ClosedRange<Double>, step: Double, format: (Double) -> String, onPreview: ((Double) -> Void)?, commit: (Double) -> Void
    @State private var current: Double?
    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { current ?? value }, set: {
                let s = snapped($0); let prev = current ?? value; current = s
                if s != prev { onPreview?(s) }
            }), in: range) { editing in
                if !editing, let current, current != value { commit(current) }
            }.frame(width: 180)
            Text(format(current ?? value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }.onChange(of: value) { _, _ in current = nil }
    }
    private func snapped(_ v: Double) -> Double { let p = (1 / step).rounded(); return step < 1 ? (v * p).rounded() / p : (v / step).rounded() * step }
}

private struct GeneralPane: View {
    let model: SettingsModel, actions: SettingsActions
    var body: some View {
        Form {
            if !model.warnings.isEmpty {
                Section(tr("Warnings", "警告")) { ForEach(model.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) } }
            }
            Section {
                Picker(tr("Language", "语言"), selection: binding(model.language) { l in actions.update { $0.language = l.rawValue } }) {
                    ForEach(Language.allCases, id: \.self) { Text($0.nativeName).tag($0) }
                }
                Picker(tr("Appearance", "外观"), selection: binding(model.theme) { t in actions.update { $0.theme = t.rawValue } }) {
                    Text(tr("System", "跟随系统")).tag(Theme.system); Text(tr("Dark", "深色")).tag(Theme.dark); Text(tr("Light", "浅色")).tag(Theme.light)
                }
                Picker(tr("Interface Style", "界面风格"), selection: binding(model.style) { s in actions.update { $0.style = s.rawValue } }) {
                    Text(tr("Classic", "经典")).tag(InterfaceStyle.classic); Text(tr("Liquid Glass", "液态玻璃")).tag(InterfaceStyle.glass)
                }
            }
            Section {
                Picker(tr("Container Effect", "容器效果"), selection: binding(model.containerStyle) { s in
                    actions.commitContainer(ContainerSettings(style: s, opacity: model.containerOpacity, blur: model.containerBlur))
                }) {
                    Text(tr("Glass", "通透玻璃")).tag(ContainerStyle.glass)
                    Text(tr("Regular", "常规玻璃")).tag(ContainerStyle.regular)
                }
                SliderRow(
                    tr("Opacity", "不透明度"), value: model.containerOpacity, range: ConfigLoader.containerOpacityRange, step: 0.01,
                    format: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { o in actions.previewContainer(ContainerSettings(style: model.containerStyle, opacity: o, blur: model.containerBlur)) }
                ) { o in actions.commitContainer(ContainerSettings(style: model.containerStyle, opacity: o, blur: model.containerBlur)) }
                SliderRow(
                    tr("Depth", "质感深度"), value: model.containerBlur, range: ConfigLoader.containerBlurRange, step: 0.01,
                    format: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { b in actions.previewContainer(ContainerSettings(style: model.containerStyle, opacity: model.containerOpacity, blur: b)) }
                ) { b in actions.commitContainer(ContainerSettings(style: model.containerStyle, opacity: model.containerOpacity, blur: b)) }
                    .disabled(model.containerOpacity >= 0.999)
            } header: {
                Text(tr("Workspace Container", "工作区容器"))
            } footer: {
                Text(tr("Glass uses clear refraction; Regular uses frosted glass. Set both sliders to 0% for a fully transparent container, or Opacity to 100% for fully opaque.",
                        "通透玻璃提供清晰折射，常规玻璃提供柔和磨砂。两项均为 0% 时完全透明，不透明度为 100% 时完全不透明。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !model.isDemo {
                Section { Toggle(tr("Launch at login", "登录时启动"), isOn: binding(model.launchAtLogin) { _ in actions.toggleLaunchAtLogin() }).disabled(!LoginItem.isAvailable) }
            }
        }.formStyle(.grouped)
    }
}

private struct ShelfPane: View {
    let model: SettingsModel, actions: SettingsActions
    var body: some View {
        Form {
            Section(tr("Shelf", "预览架")) {
                Toggle(isOn: binding(model.shelfPinned) { on in actions.update { $0.shelf[orNew: .init()].pinned = on } }) {
                    Text(tr("Pin shelf to screen", "固定显示预览架")); Text(tr("Stays below the menu bar; windows tile underneath it", "常驻菜单栏下方，窗口在其下方排布"))
                }
                SliderRow(tr("Height", "高度"), value: model.shelfHeight, range: ConfigLoader.shelfHeightRange, step: 1, format: { "\(Int($0)) pt" }) { h in actions.update { $0.shelf[orNew: .init()].height = h } }
            }
        }.formStyle(.grouped)
    }
}

private struct WorkspacesPane: View {
    let model: SettingsModel, actions: SettingsActions
    var body: some View {
        Form {
            Section {
                ForEach(model.workspaces) { row in
                    WorkspaceRowView(row: row, defaultLayout: model.defaultLayout) { updated in
                        var rows = model.workspaces; if let i = rows.firstIndex(where: { $0.index == updated.index }) { rows[i] = updated }; actions.writeWorkspaces(rows)
                    }
                }
            } header: {
                HStack {
                    Text(tr("Drag apps onto a workspace to route their new windows.", "将 App 拖入工作区，即可指定其新窗口的打开位置。")).font(.callout).foregroundStyle(.secondary); Spacer()
                    Button { actions.writeWorkspaces(Array(model.workspaces.dropLast())) } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                        .accessibilityLabel(tr("Remove last workspace", "移除末尾工作区")).help(tr("Remove last workspace", "移除末尾工作区")).disabled(model.workspaces.count <= 1)
                    Button {
                        let i = model.workspaces.count + 1; actions.writeWorkspaces(model.workspaces + [.init(index: i, name: "", layout: nil, color: .default(forIndex: i), apps: [])])
                    } label: { Image(systemName: "plus").frame(width: 14, height: 14) }.accessibilityLabel(tr("Add workspace", "添加工作区")).help(tr("Add workspace", "添加工作区"))
                }.textCase(nil)
            } footer: { Text(tr("Click + to pick an app. Right-click an assigned app to follow new windows or remove it.", "点按 + 选择 App；右键已分配的 App 可设置跟随切换或移除。")).font(.callout).foregroundStyle(.secondary) }
        }.formStyle(.grouped)
    }
}

private struct WorkspaceRowView: View {
    let row: SettingsModel.WorkspaceRow, defaultLayout: LayoutMode, commit: (SettingsModel.WorkspaceRow) -> Void
    @State private var targeted = false
    var body: some View {
        HStack(spacing: 10) {
            ColorPicker(tr("Color of workspace \(row.index)", "工作区 \(row.index) 的颜色"), selection: Binding(get: { row.color.color }, set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                var u = row; u.color = StageColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent); commit(u)
            }), supportsOpacity: false).labelsHidden().controlSize(.small)
            CommitTextField(title: tr("Name of workspace \(row.index)", "工作区 \(row.index) 的名称"), prompt: tr("Workspace \(row.index)", "工作区 \(row.index)"), source: row.name, width: 146) { raw in
                let t = raw.trimmingCharacters(in: .whitespaces); guard t != row.name else { return }; var u = row; u.name = t; commit(u)
            }
            Button { add(pickApps()) } label: { Image(systemName: "plus.circle").font(.system(size: 15)).frame(width: 22, height: 22) }
                .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel(tr("Add app to workspace \(row.index)", "为工作区 \(row.index) 添加 App")).help(tr("Assign apps whose new windows open here", "添加新窗口在此打开的 App"))
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(row.apps) { app in
                        HStack(spacing: 4) {
                            Image(nsImage: AppInfo.icon(app.bundleID)).resizable().frame(width: 22, height: 22)
                            if app.follow { Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }
                        }.help(AppInfo.name(app.bundleID) + (app.follow ? tr(" — follows new windows", " — 新窗口打开时跟随切换") : ""))
                            .contextMenu {
                                Toggle(tr("Follow New Windows", "新窗口打开时跟随切换"), isOn: Binding(get: { app.follow }, set: { f in
                                    var u = row; if let i = u.apps.firstIndex(of: app) { u.apps[i].follow = f }; commit(u)
                                }))
                                Button(tr("Remove", "移除"), role: .destructive) { var u = row; u.apps.removeAll { $0 == app }; commit(u) }
                            }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let shortcut = row.shortcut { KeyCap(text: shortcut).fixedSize() }
            Picker(tr("Layout of workspace \(row.index)", "工作区 \(row.index) 的布局"), selection: Binding(get: { row.layout }, set: { var u = row; u.layout = $0; commit(u) })) {
                Text(tr("Default · \(defaultLayout.title)", "默认 · \(defaultLayout.title)")).tag(nil as LayoutMode?); Divider()
                ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }.labelsHidden().frame(width: 118, alignment: .trailing)
        }.padding(.vertical, 4).padding(.horizontal, 6).background {
            let s = RoundedRectangle(cornerRadius: 8, style: .continuous); s.fill(Color.accentColor.opacity(0.12)).overlay(s.strokeBorder(Color.accentColor, lineWidth: 1.5)).opacity(targeted ? 1 : 0)
        }.padding(.horizontal, -6).dropDestination(for: URL.self) { urls, _ in add(urls); return true } isTargeted: { targeted = $0 }.animation(Motion.hover, value: targeted)
    }

    private func add(_ urls: [URL]) {
        var u = row; for id in bundleIDs(urls) where !u.apps.contains(where: { $0.bundleID == id }) { u.apps.append(.init(bundleID: id, follow: false)) }
        if u != row { commit(u) }
    }
}

@MainActor private func pickApps() -> [URL] {
    let p = NSOpenPanel(); p.allowedContentTypes = [.application]; p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowsMultipleSelection = true; return p.runModal() == .OK ? p.urls : []
}
private func bundleIDs(_ urls: [URL]) -> [String] { urls.compactMap { Bundle(url: $0)?.bundleIdentifier } }

@MainActor private enum AppInfo {
    private static var names: [String: String] = [:], icons: [String: NSImage] = [:]
    static func name(_ id: String) -> String {
        names[id] ?? { let n = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id; names[id] = n; return n }()
    }
    static func icon(_ id: String) -> NSImage {
        icons[id] ?? { let i = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!; icons[id] = i; return i }()
    }
}

private struct WindowsPane: View {
    let model: SettingsModel, actions: SettingsActions
    var body: some View {
        Form {
            Section(tr("Layout", "布局")) {
                Picker(tr("Default layout", "默认布局"), selection: binding(model.defaultLayout) { m in actions.update { $0.layout[orNew: .init()].defaultMode = m.configName } }) {
                    ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SliderRow(tr("Outer margin", "窗口外边距"), value: model.outerGap, range: ConfigLoader.gapRange, step: 1, format: { "\(Int($0)) pt" }) { g in actions.update { $0.gaps[orNew: .init()].outer = g } }
                SliderRow(tr("Tile gap", "平铺窗口间距"), value: model.innerGap, range: ConfigLoader.gapRange, step: 1, format: { "\(Int($0)) pt" }) { g in actions.update { $0.gaps[orNew: .init()].inner = g } }
            }
            Section(tr("Focus", "专注")) {
                Toggle(tr("Dim other apps' windows", "调暗其他 App 窗口"), isOn: binding(model.dimEnabled) { on in actions.update { $0.dimInactiveWindows = on } })
                SliderRow(tr("Dimming", "调暗程度"), value: model.dimAmount, range: ConfigLoader.dimRange, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" }) { a in actions.update { $0.dimAmount = a } }.disabled(!model.dimEnabled)
            }
            Section {
                if model.floatRules.isEmpty { Text(tr("No floating rules", "暂无浮动规则")).foregroundStyle(.secondary) }
                ForEach(Array(model.floatRules.enumerated()), id: \.offset) { offset, rule in
                    HStack(spacing: 8) {
                        Image(nsImage: AppInfo.icon(rule.bundleID)).resizable().frame(width: 20, height: 20); Text(AppInfo.name(rule.bundleID)).help(rule.bundleID); Spacer()
                        CommitTextField(title: "", prompt: tr("Any window title", "任意窗口标题"), source: rule.title ?? "", width: 200) { raw in
                            let t = raw.trimmingCharacters(in: .whitespaces), u = SettingsModel.FloatRow(bundleID: rule.bundleID, title: t.isEmpty ? nil : t)
                            if u != rule { var rows = model.floatRules; rows[offset] = u; actions.writeFloatRules(rows) }
                        }.help(tr("Float only windows whose title contains this text", "仅对标题包含此文本的窗口生效"))
                        Button { var rows = model.floatRules; rows.remove(at: offset); actions.writeFloatRules(rows) } label: { Image(systemName: "minus.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary).help(tr("Remove", "移除"))
                    }
                }
            } header: { Text(tr("Always float", "始终浮动")) } footer: {
                HStack { Text(tr("Non-resizable windows float automatically.", "不可调整大小的窗口会自动浮动。")).font(.callout).foregroundStyle(.secondary); Spacer(); Button(tr("Add App…", "添加 App…")) { add(pickApps()) } }
            }.dropDestination(for: URL.self) { urls, _ in add(urls); return true }
        }.formStyle(.grouped)
    }

    private func add(_ urls: [URL]) {
        let added = bundleIDs(urls).filter { id in !model.floatRules.contains { $0.bundleID == id && $0.title == nil } }
        if !added.isEmpty { actions.writeFloatRules(model.floatRules + added.map { .init(bundleID: $0, title: nil) }) }
    }
}

private struct ShortcutsPane: View {
    let model: SettingsModel, actions: SettingsActions, recorder: ShortcutRecorder
    @State private var confirmingRemoval = false
    var body: some View {
        Form {
            Section(tr("Hold keys", "长按按键")) {
                Toggle(isOn: binding(model.overviewOn) { on in actions.update { $0.overviewKey = (on ? OverviewKey.option : .off).rawValue } }) {
                    Text(tr("Hold ⌥ for Overview", "长按 ⌥ 打开总览")); Text(tr("Shortcuts using ⌥ still trigger immediately", "组合快捷键中的 ⌥ 仍立即生效"))
                }
                Toggle(isOn: binding(model.fanOnHold) { on in actions.update { $0.fanDeckOnHold = on } }) {
                    Text(tr("Hold ⌃⌥ to fan out Deck", "长按 ⌃⌥ 展开牌组")); Text(tr("Use ↑ ↓ to browse and release to focus. Also available from the menu bar panel.", "按 ↑ ↓ 翻看，松开即可置前；也可从菜单栏面板展开。"))
                }
                SliderRow(tr("Hold delay", "长按延迟"), detail: tr("Prevents accidental triggers from other apps' shortcuts", "避免误触其他 App 的快捷键"), value: model.holdDelay, range: ConfigLoader.holdDelayRange, step: 0.1,
                          format: { tr(String(format: "%.1f s", $0), String(format: "%.1f 秒", $0)) }) { d in actions.update { $0.holdDelay = d } }.disabled(!model.overviewOn && !model.fanOnHold)
            }
            Section {
                HStack {
                    Text(tr("No shortcuts are set by default. Click + to add, click a shortcut to replace, or Esc to cancel.", "默认无快捷键。点按 + 添加，点按已有快捷键修改，按 Esc 取消。")).foregroundStyle(.secondary); Spacer()
                    Button(tr("Remove All", "全部移除")) { confirmingRemoval = true }.disabled(!model.hotkeySections.contains { $0.rows.contains { !$0.combos.isEmpty } })
                        .confirmationDialog(tr("Remove all shortcuts?", "移除全部快捷键？"), isPresented: $confirmingRemoval) { Button(tr("Remove All", "全部移除"), role: .destructive, action: actions.removeAllShortcuts) }
                }
            }
            ForEach(model.hotkeySections) { section in
                Section(section.title) { ForEach(section.rows) { row in LabeledContent(row.action) { ShortcutField(row: row, recorder: recorder, set: actions.setShortcuts) } } }
            }
        }.formStyle(.grouped).onDisappear { recorder.stop() }
    }
}

private struct ShortcutField: View {
    let row: SettingsModel.HotkeyRow, recorder: ShortcutRecorder, set: ([KeyCombo], Command) -> Void
    var body: some View {
        HStack(spacing: 6) {
            ForEach(row.combos, id: \.self) { combo in
                if isRec(combo) { prompt } else {
                    HStack(spacing: 4) {
                        Button(combo.description) { rec(combo) }.buttonStyle(.plain).font(.system(.body, design: .rounded).weight(.medium))
                        Button { set(row.combos.filter { $0 != combo }, row.command) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.tertiary).help(tr("Remove shortcut", "移除此快捷键"))
                    }.padding(.leading, 8).padding(.trailing, 5).padding(.vertical, 2).background(.quaternary, in: Capsule())
                }
            }
            if isRec(nil) { prompt } else { Button { rec(nil) } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help(tr("Add shortcut", "添加快捷键")) }
        }
    }
    private var prompt: some View { Text(tr("Press shortcut…", "按下快捷键…")).foregroundStyle(Color.accentColor).padding(.horizontal, 8).padding(.vertical, 2).overlay(Capsule().strokeBorder(Color.accentColor)) }
    private func isRec(_ c: KeyCombo?) -> Bool { recorder.target == ShortcutRecorder.Target(command: row.command, replacing: c) }
    private func rec(_ old: KeyCombo?) {
        let row = row, set = set
        recorder.start(.init(command: row.command, replacing: old)) { combo in
            var c = row.combos; if let old, let i = c.firstIndex(of: old) { c[i] = combo } else { c.append(combo) }
            var seen = Set<KeyCombo>(); set(c.filter { seen.insert($0).inserted }, row.command)
        }
    }
}

@MainActor @Observable
final class ShortcutRecorder {
    struct Target: Equatable { let command: Command, replacing: KeyCombo? }
    private(set) var target: Target?
    @ObservationIgnored var onPause: (Bool) -> Void = { _ in }
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var commit: ((KeyCombo) -> Void)?

    func start(_ target: Target, commit: @escaping (KeyCombo) -> Void) {
        stop(); self.target = target; self.commit = commit; onPause(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in MainActor.assumeIsolated { self?.consumes(e) ?? false } ? nil : e }
    }
    func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; commit = nil; if target != nil { target = nil; onPause(false) } }
    private func consumes(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { stop(); return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask); var mods = Set<KeyModifier>()
        for (flag, mod): (NSEvent.ModifierFlags, KeyModifier) in [(.control, .control), (.option, .option), (.shift, .shift), (.command, .command)] where flags.contains(flag) { mods.insert(mod) }
        if event.keyCode == 53, mods.isEmpty { stop(); return true }
        guard let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods) else { NSSound.beep(); return true }
        let commit = commit; stop(); commit?(combo); return true
    }
}

private struct AboutPane: View {
    private static let repo = URL(string: "https://github.com/nicholasxjy/better-stage-workspace")!, author = URL(string: "https://github.com/nicholasxjy")!
    private var version: String {
        guard let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return tr("Development build", "开发版本") }
        let full = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short; return tr("Version \(full)", "版本 \(full)")
    }
    var body: some View {
        Form {
            Section {
                LabeledContent(tr("Author", "作者")) { Link("nicholasxjy", destination: Self.author) }
                LabeledContent(tr("Source code", "源代码")) { Link("github.com/nicholasxjy/better-stage-workspace", destination: Self.repo) }
                LabeledContent(tr("License", "许可证")) { Link("GPL-3.0", destination: Self.repo.appending(path: "blob/main/LICENSE")) }
            } header: {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    Text("Better Stage").font(.title.bold()).foregroundStyle(.primary)
                    Text(tr("A macOS workspace manager that leaves the screen to your windows.", "把屏幕留给窗口的 macOS 工作区管理器。")).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 7) {
                        ForEach(Array(StageColor.palette.prefix(5).enumerated()), id: \.offset) { i, c in
                            Circle().fill(c.color.gradient).frame(width: 8, height: 8).shadow(color: i == 0 ? c.color : .clear, radius: 4).opacity(i == 0 ? 1 : 0.55)
                        }
                    }.padding(.top, 2)
                    Text(version).font(.callout.monospacedDigit()).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 3).background(.quaternary.opacity(0.6), in: Capsule()).textSelection(.enabled)
                }.frame(maxWidth: .infinity).padding(.top, 12).padding(.bottom, 16)
            }
            Section { LabeledContent(tr("Bugs or suggestions?", "遇到问题或有建议？")) { Link(tr("Open an Issue", "提交 Issue"), destination: Self.repo.appending(path: "issues")) } }
        }.formStyle(.grouped).scrollDisabled(true)
    }
}

@MainActor private func binding<T: Sendable>(_ value: T, _ set: @escaping @MainActor @Sendable (T) -> Void) -> Binding<T> { Binding(get: { value }, set: { next in MainActor.assumeIsolated { set(next) } }) }

private final class SettingsTabsController: NSViewController, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "BetterStageSettings"); private(set) var pane: SettingsPane; var didSelect: (SettingsPane) -> Void = { _ in }
    private let make: (SettingsPane) -> NSView; private var built: [SettingsPane: NSView] = [:]
    init(pane: SettingsPane, make: @escaping (SettingsPane) -> NSView) {
        self.pane = pane; self.make = make; super.init(nibName: nil, bundle: nil)
        toolbar.delegate = self; toolbar.displayMode = .iconAndLabel; toolbar.allowsUserCustomization = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() { view = NSView(frame: NSRect(origin: .zero, size: SettingsPaneView.size)); show(pane) }
    func show(_ pane: SettingsPane) {
        self.pane = pane; build(pane); for (o, v) in built { v.isHidden = o != pane }; toolbar.selectedItemIdentifier = pane.identifier; title = pane.title; view.window?.title = pane.title; didSelect(pane)
    }
    func buildRest() {
        guard let next = SettingsPane.allCases.first(where: { built[$0] == nil }) else { return }
        build(next); built[next]?.isHidden = true; view.layoutSubtreeIfNeeded(); DispatchQueue.main.async { [weak self] in self?.buildRest() }
    }
    private func build(_ pane: SettingsPane) { guard built[pane] == nil else { return }; let v = make(pane); v.frame = view.bounds; v.autoresizingMask = [.width, .height]; view.addSubview(v); built[pane] = v }
    @objc private func pick(_ item: NSToolbarItem) { if let p = SettingsPane.allCases.first(where: { $0.identifier == item.itemIdentifier }), p != pane { show(p) } }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPane.allCases.map(\.identifier) }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPane.allCases.map(\.identifier) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPane.allCases.map(\.identifier) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let p = SettingsPane.allCases.first(where: { $0.identifier == id }) else { return nil }
        let i = NSToolbarItem(itemIdentifier: id); i.label = p.title; i.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: p.title); i.target = self; i.action = #selector(pick(_:)); return i
    }
}

@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model = SettingsModel(), recorder = ShortcutRecorder(); var actions = SettingsActions(), level = NSWindow.Level.normal
    private var window: NSWindow?, pane = SettingsPane.general
    var isVisible: Bool { window?.isVisible == true }
    func show() {
        recorder.onPause = actions.pauseShortcuts
        if window == nil {
            let tabs = makeTabs(), w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable, .miniaturizable]; w.toolbar = tabs.toolbar; w.toolbarStyle = .preference
            w.autorecalculatesKeyViewLoop = true; w.title = tabs.pane.title; w.isReleasedWhenClosed = false; w.delegate = self; w.center(); w.level = level; window = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tabs] in tabs?.buildRest() }
        }
        NSApp.setActivationPolicy(.regular); NSApp.activate(); window?.makeKeyAndOrderFront(nil)
    }
    func rebuild() {
        guard let window, window.isVisible else { self.window = nil; return }; let tabs = makeTabs()
        window.contentViewController = tabs; window.toolbar = tabs.toolbar; window.title = tabs.pane.title
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tabs] in tabs?.buildRest() }
    }
    private func makeTabs() -> SettingsTabsController {
        let tabs = SettingsTabsController(pane: pane) { [model, actions, recorder] p in NSHostingView(rootView: SettingsPaneView(pane: p, model: model, actions: actions, recorder: recorder)) }
        tabs.didSelect = { [weak self] in self?.pane = $0; self?.recorder.stop() }; return tabs
    }
    func windowDidResignKey(_ notification: Notification) { recorder.stop() }
    func windowWillClose(_ notification: Notification) { recorder.stop(); DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) } }
}

@MainActor @Observable
final class OnboardingModel {
    var accessibility = false
    var stageManagerOff = true
    var allDone: Bool { accessibility && stageManagerOff }
}

private struct OnboardingView: View {
    let model: OnboardingModel, close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("Welcome to Better Stage", "欢迎使用 Better Stage")).font(.title2.bold()); Text(tr("Two steps to get started.", "完成以下两步即可开始。")).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                step(1, done: model.accessibility, title: tr("Accessibility", "辅助功能"), detail: tr("Required to move and arrange windows", "用于移动和排列窗口"), action: tr("Allow…", "授权…")) { Permissions.askForAccessibility() }
                Divider()
                step(2, done: model.stageManagerOff, title: tr("Turn off Stage Manager", "关闭台前调度"), detail: tr("Avoids conflicts with Better Stage", "避免与 Better Stage 冲突"), action: tr("Open Desktop & Dock", "打开桌面与程序坞")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }.padding(.horizontal, 14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                Text(model.allDone ? tr("All set. Closing automatically…", "设置完成，窗口将自动关闭。") : tr("Closes automatically once both steps are done.", "两步完成后将自动关闭。")).font(.callout).foregroundStyle(.secondary)
                Spacer(); Button(tr("Later", "稍后"), action: close)
            }
        }.padding(24).frame(width: 500).animation(Motion.select, value: model.allDone)
    }
    private func step(_ n: Int, done: Bool, title: String, detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(.quaternary))
                if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).transition(.scale.combined(with: .opacity)) }
                else { Text("\(n)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary) }
            }.frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) { Text(title).fontWeight(.semibold); Text(detail).font(.callout).foregroundStyle(.secondary) }
            Spacer(); if done { Text(tr("Done", "已完成")).font(.callout).foregroundStyle(.green) } else { Button(action, action: perform) }
        }.padding(.vertical, 12).animation(Motion.select, value: done)
    }
}

@MainActor final class OnboardingController: NSObject, NSWindowDelegate {
    private let model = OnboardingModel(); private var window: NSWindow?, timer: Timer?
    var isNeeded: Bool { check(); return !model.allDone }
    func show() {
        check(); guard !model.allDone else { return }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView(model: model) { [weak self] in self?.close() }))
            w.title = "Better Stage"; w.styleMask = [.titled, .closable, .fullSizeContentView]; w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false; w.delegate = self; w.center(); window = w
        }
        NSApp.setActivationPolicy(.regular); NSApp.activate(); window?.makeKeyAndOrderFront(nil); window?.orderFrontRegardless()
        timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.check(); if self.model.allDone { self.timer?.invalidate(); DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.close() } } }
        }
    }
    private func check() { model.accessibility = Permissions.hasAccessibility; model.stageManagerOff = !Permissions.systemStageManagerEnabled }
    private func close() { timer?.invalidate(); window?.close() }
    func windowWillClose(_ notification: Notification) { timer?.invalidate(); DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) } }
}
