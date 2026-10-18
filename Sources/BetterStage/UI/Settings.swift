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
    var resetShortcuts: () -> Void = {}
    /// Global shortcuts are off while one is recorded.
    var pauseShortcuts: (Bool) -> Void = { _ in }
    var toggleLaunchAtLogin: () -> Void = {}
}

struct SettingsView: View {
    let model: SettingsModel
    let actions: SettingsActions
    let recorder: ShortcutRecorder

    var body: some View {
        TabView {
            GeneralPane(model: model, actions: actions)
                .tabItem { Label(tr("General", "通用"), systemImage: "gearshape") }
            WorkspacesPane(model: model, actions: actions)
                .tabItem { Label(tr("Workspaces", "工作区"), systemImage: "square.grid.2x2") }
            WindowsPane(model: model, actions: actions)
                .tabItem { Label(tr("Windows", "窗口"), systemImage: "macwindow.on.rectangle") }
            ShortcutsPane(model: model, actions: actions, recorder: recorder)
                .tabItem { Label(tr("Shortcuts", "快捷键"), systemImage: "command") }
        }
        .frame(width: 640, height: 520)
    }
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
                if !model.isDemo {
                    Toggle(tr("Launch at login", "登录时启动"), isOn: Binding(get: { model.launchAtLogin }, set: { _ in actions.toggleLaunchAtLogin() }))
                        .disabled(!LoginItem.isAvailable)
                }
            }
            Section(tr("Seeing your workspaces", "查看工作区")) {
                Toggle(isOn: binding(model.overviewOn) { on in actions.update { $0.overviewKey = (on ? OverviewKey.option : .off).rawValue } }) {
                    Text(tr("Hold ⌥ to see every workspace", "按住 ⌥ 显示所有工作区"))
                    Text(tr("A quick ⌥1–⌥9 still switches directly", "快速按 ⌥1–⌥9 仍然直接切换"))
                }
                LabeledContent {
                    CommitSlider(value: model.holdDelay, range: ConfigLoader.holdDelayRange, step: 0.1) { delay in
                        actions.update { $0.holdDelay = (delay * 10).rounded() / 10 }
                    }
                } label: {
                    Text(tr("Hold delay", "按住延迟"))
                    Text(tr("Seconds ⌥ or ⌃⌥ is held before the overview or the deck fan opens",
                            "按住 ⌥ 或 ⌃⌥ 多少秒后显示总览或展开牌组"))
                }
                Toggle(isOn: binding(model.shelfPinned) { on in actions.update { $0.shelf[orNew: .init()].pinned = on } }) {
                    Text(tr("Keep the shelf on screen", "固定显示预览架"))
                    Text(tr("The shelf stays below the menu bar and windows start below it", "预览架常驻在菜单栏下方，窗口从它下面开始"))
                }
                LabeledContent(tr("Shelf height", "预览架高度")) {
                    CommitSlider(value: model.shelfHeight, range: ConfigLoader.shelfHeightRange, step: 1) { height in
                        actions.update { $0.shelf[orNew: .init()].height = height.rounded() }
                    }
                }
                Toggle(tr("Show the desktop picture in previews", "预览里显示桌面壁纸"),
                       isOn: binding(model.showsWallpaper) { on in actions.update { $0.shelf[orNew: .init()].showWallpaper = on } })
                Toggle(tr("Live previews of other workspaces", "实时预览其他工作区"),
                       isOn: binding(model.livePreview) { on in actions.update { $0.shelf[orNew: .init()].livePreview = on } })
                LabeledContent(tr("Preview frames per second", "预览每秒帧数")) {
                    CommitSlider(value: model.previewFPS, range: ConfigLoader.previewRateRange, step: 1) { fps in
                        actions.update { $0.previewFPS = fps.rounded() }
                    }
                }
                .disabled(!model.livePreview)
            }
            Section(tr("Focus", "专注")) {
                Toggle(tr("Dim other apps' windows", "调暗其他 App 的窗口"),
                       isOn: binding(model.dimEnabled) { on in actions.update { $0.dimInactiveWindows = on } })
                LabeledContent(tr("Dimming", "调暗程度")) {
                    CommitSlider(value: model.dimAmount, range: ConfigLoader.dimRange, step: 0.01) { amount in
                        actions.update { $0.dimAmount = (amount * 100).rounded() / 100 }
                    }
                }
                .disabled(!model.dimEnabled)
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
                Text(tr("Drop apps from the Dock or Finder on a workspace: their new windows open there.",
                        "把 Dock 或访达里的 App 拖到工作区上，它的新窗口就会打开到那里。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            } footer: {
                HStack {
                    Button(tr("Add Workspace", "添加工作区")) {
                        var rows = model.workspaces
                        let index = rows.count + 1
                        rows.append(.init(index: index, name: "", layout: nil, color: .default(forIndex: index), apps: []))
                        actions.writeWorkspaces(rows)
                    }
                    Button(tr("Remove Last", "移除最后一个")) {
                        actions.writeWorkspaces(Array(model.workspaces.dropLast()))
                    }
                    .disabled(model.workspaces.count <= 1)
                    Spacer()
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ColorPicker("", selection: Binding(get: { row.color.color }, set: { color in
                    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                    var updated = row
                    updated.color = StageColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
                    commit(updated)
                }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 28)
                Text("⌥\(row.index)").font(.system(.body, design: .rounded).weight(.semibold)).foregroundStyle(.secondary)
                TextField(tr("Workspace \(row.index)", "工作区 \(row.index)"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { save() }
                    .onChange(of: row.name) { _, value in name = value }
                Picker("", selection: Binding(get: { row.layout ?? defaultLayout }, set: { mode in
                    var updated = row
                    updated.layout = mode
                    commit(updated)
                })) {
                    ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
            }
            HStack(spacing: 6) {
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
                if row.apps.isEmpty {
                    Text(tr("Drop apps here", "把 App 拖到这里"))
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Button {
                    pickApp()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help(tr("Add an app", "添加 App"))
            }
            .padding(8)
            .frame(minHeight: 40)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: targeted ? [] : [5, 4]))
                    .background(targeted ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 10))
            }
            .dropDestination(for: URL.self) { urls, _ in
                add(urls)
                return true
            } isTargeted: { targeted = $0 }
            .animation(Motion.hover, value: targeted)
        }
        .padding(.vertical, 4)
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

@MainActor
private func appName(_ bundleID: String) -> String {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
}

@MainActor
private func appIcon(_ bundleID: String) -> NSImage {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
}

private struct AppChip: View {
    let app: SettingsModel.AppRuleRow
    let setFollow: (Bool) -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: appIcon(app.bundleID))
                .resizable()
                .frame(width: 22, height: 22)
            if app.follow {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .help(appName(app.bundleID)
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
            Section {
                Picker(tr("Layout of new workspaces", "工作区默认布局"),
                       selection: binding(model.defaultLayout) { mode in actions.update { $0.layout[orNew: .init()].defaultMode = mode.configName } }) {
                    ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent(tr("Margin around windows", "窗口外边距")) {
                    CommitSlider(value: model.outerGap, range: ConfigLoader.gapRange, step: 1) { gap in
                        actions.update { $0.gaps[orNew: .init()].outer = gap.rounded() }
                    }
                }
                LabeledContent(tr("Gap between tiles", "平铺窗口间距")) {
                    CommitSlider(value: model.innerGap, range: ConfigLoader.gapRange, step: 1) { gap in
                        actions.update { $0.gaps[orNew: .init()].inner = gap.rounded() }
                    }
                }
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
                    Button(tr("Add App…", "添加 App…")) { add(pickApps()) }
                    Spacer()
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

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: appIcon(rule.bundleID))
                .resizable()
                .frame(width: 20, height: 20)
            Text(appName(rule.bundleID))
                .help(rule.bundleID)
            Spacer()
            TextField(tr("Any window title", "任意窗口标题"), text: $title)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .help(tr("Only windows whose title contains this text float", "只有标题包含这段文字的窗口才浮动"))
                .onSubmit { save() }
                .onChange(of: rule.title) { _, value in title = value ?? "" }
            Button(tr("Remove", "移除"), action: remove)
                .buttonStyle(.borderless)
        }
        .onAppear { title = rule.title ?? "" }
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let updated = SettingsModel.FloatRow(bundleID: rule.bundleID, title: trimmed.isEmpty ? nil : trimmed)
        if updated != rule { commit(updated) }
    }
}

private struct ShortcutsPane: View {
    let model: SettingsModel
    let actions: SettingsActions
    let recorder: ShortcutRecorder

    var body: some View {
        Form {
            ForEach(model.hotkeySections) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        LabeledContent(row.action) {
                            ShortcutField(row: row, recorder: recorder, set: actions.setShortcuts)
                        }
                    }
                }
            }
            Section {
                HStack {
                    Text(tr("Click a shortcut to change it, or + to add one. Esc cancels.",
                            "点按快捷键可以修改，点按 + 可以添加，按 Esc 取消。"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Restore Defaults", "恢复默认"), action: actions.resetShortcuts)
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

/// A slider that writes once the knob is let go, not on every step.
private struct CommitSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let commit: (Double) -> Void
    @State private var current: Double?

    var body: some View {
        HStack {
            Slider(value: Binding(get: { current ?? value }, set: { current = $0 }), in: range, step: step) { editing in
                if !editing, let current { commit(current) }
            }
            .frame(width: 200)
            Text(format(current ?? value))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
        .onChange(of: value) { _, _ in current = nil }
    }

    private func format(_ v: Double) -> String { step < 1 ? String(format: "%.2f", v) : String(Int(v)) }
}

@MainActor
private func binding<T>(_ value: T, _ set: @escaping (T) -> Void) -> Binding<T> {
    Binding(get: { value }, set: set)
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model = SettingsModel()
    var actions = SettingsActions()
    let recorder = ShortcutRecorder()
    /// `--demo` covers the screen with its desktop; settings go above it.
    var level = NSWindow.Level.normal
    private var window: NSWindow?

    func show() {
        recorder.onPause = actions.pauseShortcuts
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, actions: actions, recorder: recorder))
            let window = NSWindow(contentViewController: host)
            window.title = tr("Better Stage Settings", "Better Stage 设置")
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.level = level
            self.window = window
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
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model, actions: actions, recorder: recorder))
        window.title = tr("Better Stage Settings", "Better Stage 设置")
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
                     action: tr("Open System Settings", "打开系统设置")) { Permissions.openAccessibilitySettings() }
                Divider()
                step(2, done: model.screenRecording, title: tr("Screen Recording", "屏幕录制"),
                     detail: tr("For live previews. Reopen Better Stage after allowing it",
                                "用于实时预览，授权后需重新打开 Better Stage"),
                     action: tr("Open System Settings", "打开系统设置")) { Permissions.openScreenRecordingSettings() }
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
