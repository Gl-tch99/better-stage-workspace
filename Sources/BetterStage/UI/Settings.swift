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
        var id: String { combo }
        var combo: String
        var action: String
    }

    var language = Language.en
    var theme = Theme.system
    var overviewOn = true
    var shelfPinned = false
    var showsWallpaper = true
    var livePreview = true
    var dimEnabled = true
    var dimAmount = 0.18
    var outerGap = 12.0
    var innerGap = 8.0
    var defaultLayout = LayoutMode.bsp
    var workspaces: [WorkspaceRow] = []
    var floatRules: [FloatRow] = []
    var hotkeys: [HotkeyRow] = []
    var warnings: [String] = []
    var launchAtLogin = false
    var isDemo = false

    func load(_ config: ResolvedConfig, warnings: [String], hotkeyText: (Command) -> String) {
        language = config.language
        theme = config.theme
        overviewOn = config.stage.overviewKey == .option
        shelfPinned = config.stage.shelfPinned
        showsWallpaper = config.stage.showsWallpaper
        livePreview = config.stage.livePreview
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
        hotkeys = config.hotkeys.map { HotkeyRow(combo: $0.combo.description, action: hotkeyText($0.command)) }
            .sorted { $0.action == $1.action ? $0.combo < $1.combo : $0.action < $1.action }
        self.warnings = warnings
        launchAtLogin = LoginItem.isEnabled
    }
}

struct SettingsActions {
    /// Writes one value at a config key path.
    var write: ([String], ConfigValue) -> Void = { _, _ in }
    /// Writes the workspaces and app rules together, so rules follow renamed workspaces.
    var writeWorkspaces: ([SettingsModel.WorkspaceRow]) -> Void = { _ in }
    var writeFloatRules: ([SettingsModel.FloatRow]) -> Void = { _ in }
    var toggleLaunchAtLogin: () -> Void = {}
    var openConfig: () -> Void = {}
}

struct SettingsView: View {
    let model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        TabView {
            GeneralPane(model: model, actions: actions)
                .tabItem { Label(tr("General", "通用"), systemImage: "gearshape") }
            WorkspacesPane(model: model, actions: actions)
                .tabItem { Label(tr("Workspaces", "工作区"), systemImage: "square.grid.2x2") }
            WindowsPane(model: model, actions: actions)
                .tabItem { Label(tr("Windows", "窗口"), systemImage: "macwindow.on.rectangle") }
            ShortcutsPane(model: model, actions: actions)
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
                Section(tr("Config warnings", "配置提示")) {
                    ForEach(model.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
            }
            Section {
                Picker(tr("Language", "语言"), selection: binding(model.language) { actions.write(["language"], .string($0.rawValue)) }) {
                    ForEach(Language.allCases, id: \.self) { Text($0.nativeName).tag($0) }
                }
                Picker(tr("Appearance", "外观"), selection: binding(model.theme) { actions.write(["theme"], .string($0.rawValue)) }) {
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
                Toggle(isOn: binding(model.overviewOn) { actions.write(["overviewKey"], .string($0 ? "option" : "off")) }) {
                    Text(tr("Hold ⌥ to see every workspace", "按住 ⌥ 显示所有工作区"))
                    Text(tr("A quick ⌥1–⌥9 still switches directly", "快速按 ⌥1–⌥9 仍然直接切换"))
                }
                Toggle(isOn: binding(model.shelfPinned) { actions.write(["shelf", "pinned"], .bool($0)) }) {
                    Text(tr("Keep the shelf on screen", "固定显示预览架"))
                    Text(tr("The shelf stays below the menu bar and windows start below it", "预览架常驻在菜单栏下方，窗口从它下面开始"))
                }
                Toggle(tr("Show the desktop picture in previews", "预览里显示桌面壁纸"),
                       isOn: binding(model.showsWallpaper) { actions.write(["shelf", "showWallpaper"], .bool($0)) })
                Toggle(tr("Live previews of other workspaces", "实时预览其他工作区"),
                       isOn: binding(model.livePreview) { actions.write(["shelf", "livePreview"], .bool($0)) })
            }
            Section(tr("Focus", "专注")) {
                Toggle(tr("Dim other apps' windows", "调暗其他 App 的窗口"),
                       isOn: binding(model.dimEnabled) { actions.write(["dimInactiveWindows"], .bool($0)) })
                LabeledContent(tr("Dimming", "调暗程度")) {
                    CommitSlider(value: model.dimAmount, range: ConfigLoader.dimRange, step: 0.01) {
                        actions.write(["dimAmount"], .number(($0 * 100).rounded() / 100))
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
        for url in urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !updated.apps.contains(where: { $0.bundleID == id }) else { continue }
            updated.apps.append(.init(bundleID: id, follow: false))
        }
        if updated != row { commit(updated) }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { add(panel.urls) }
    }
}

private struct AppChip: View {
    let app: SettingsModel.AppRuleRow
    let setFollow: (Bool) -> Void
    let remove: () -> Void

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
        HStack(spacing: 4) {
            Image(nsImage: url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!)
                .resizable()
                .frame(width: 22, height: 22)
            if app.follow {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .help((url.map { FileManager.default.displayName(atPath: $0.path) } ?? app.bundleID)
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
                       selection: binding(model.defaultLayout) { actions.write(["layout", "default"], .string($0.configName)) }) {
                    ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent(tr("Margin around windows", "窗口外边距")) {
                    CommitSlider(value: model.outerGap, range: ConfigLoader.gapRange, step: 1) {
                        actions.write(["gaps", "outer"], .number($0.rounded()))
                    }
                }
                LabeledContent(tr("Gap between tiles", "平铺窗口间距")) {
                    CommitSlider(value: model.innerGap, range: ConfigLoader.gapRange, step: 1) {
                        actions.write(["gaps", "inner"], .number($0.rounded()))
                    }
                }
            }
            Section(tr("Always float", "始终浮动")) {
                if model.floatRules.isEmpty {
                    Text(tr("No apps float by rule", "没有按规则浮动的 App")).foregroundStyle(.secondary)
                }
                ForEach(model.floatRules) { rule in
                    HStack {
                        Text(rule.bundleID)
                        if let title = rule.title { Text(tr("title contains “\(title)”", "标题含“\(title)”")).foregroundStyle(.secondary) }
                        Spacer()
                        Button(tr("Remove", "移除")) {
                            actions.writeFloatRules(model.floatRules.filter { $0 != rule })
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            Section {
                Button(tr("Edit Rules in the Config File…", "在配置文件中编辑规则…"), action: actions.openConfig)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutsPane: View {
    let model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        Form {
            Section {
                ForEach(model.hotkeys) { row in
                    LabeledContent(row.action) {
                        Text(row.combo).font(.system(.body, design: .rounded).weight(.medium)).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                HStack {
                    Text(tr("Shortcuts are set in the config file under \"hotkeys\".", "快捷键在配置文件的 \"hotkeys\" 中设置。"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Open Config File", "打开配置文件"), action: actions.openConfig)
                }
            }
        }
        .formStyle(.grouped)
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
    /// `--demo` covers the screen with its desktop; settings go above it.
    var level = NSWindow.Level.normal
    private var window: NSWindow?

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, actions: actions))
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
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model, actions: actions))
        window.title = tr("Better Stage Settings", "Better Stage 设置")
    }

    func windowWillClose(_ notification: Notification) {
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
                     detail: tr("For live previews and smooth switching. Reopen Better Stage after allowing it",
                                "用于实时预览和流畅切换，授权后需重新打开 Better Stage"),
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
