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
    var shelfStyle = ShelfStyle.cards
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
        shelfPinned = config.stage.shelfPinned; shelfHeight = config.stage.shelfHeight; shelfStyle = config.stage.shelfStyle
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

enum SettingsPane: Int, CaseIterable, Identifiable {
    case general, shelf, workspaces, windows, shortcuts, about
    var id: Int { rawValue }
    var identifier: NSToolbarItem.Identifier { .init("settings.\(self)") }
    var title: String { switch self { case .general: tr("General", "通用"); case .shelf: tr("Shelf", "预览架"); case .workspaces: tr("Workspaces", "工作区"); case .windows: tr("Windows", "窗口"); case .shortcuts: tr("Shortcuts", "快捷键"); case .about: tr("About", "关于") } }
    var subtitle: String {
        switch self {
        case .general: tr("Appearance, workspace container glass, and language", "外观风格、工作区容器质感与语言设置")
        case .shelf: tr("Top workspace shelf pinning and height", "顶部工作区预览架的固定与高度")
        case .workspaces: tr("Names, colors, default layouts, and app routing", "名称、颜色、默认布局与 App 分配")
        case .windows: tr("Default layout, gaps, focus dimming, and floating rules", "默认布局、边距间距、专注调暗与浮动规则")
        case .shortcuts: tr("Hold gestures and global keyboard commands", "长按手势与全局键盘快捷键")
        case .about: tr("Version information, source code, and feedback", "版本信息、源代码与问题反馈")
        }
    }
    var symbol: String { switch self { case .general: "gearshape"; case .shelf: "rectangle.on.rectangle"; case .workspaces: "square.grid.2x2"; case .windows: "macwindow"; case .shortcuts: "command"; case .about: "info.circle" } }
    var badgeColor: Color {
        switch self {
        case .general: Color(red: 0.34, green: 0.52, blue: 0.94)
        case .shelf: Color(red: 0.39, green: 0.40, blue: 0.92)
        case .workspaces: Color(red: 0.56, green: 0.42, blue: 0.92)
        case .windows: Color(red: 0.16, green: 0.68, blue: 0.78)
        case .shortcuts: Color(red: 0.92, green: 0.56, blue: 0.18)
        case .about: Color(white: 0.48)
        }
    }
}

struct SettingsRootView: View {
    let model: SettingsModel, actions: SettingsActions, recorder: ShortcutRecorder
    @State private var selectedPane: SettingsPane
    var onSelectPane: (SettingsPane) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme

    static let size = CGSize(width: 740, height: 540)

    init(model: SettingsModel, actions: SettingsActions, recorder: ShortcutRecorder, initialPane: SettingsPane = .general, onSelectPane: @escaping (SettingsPane) -> Void = { _ in }) {
        self.model = model
        self.actions = actions
        self.recorder = recorder
        self._selectedPane = State(initialValue: initialPane)
        self.onSelectPane = onSelectPane
    }

    private var shortVersion: String {
        if model.isDemo { return tr("Demo Mode", "演示模式") }
        guard let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return tr("Dev Build", "开发版") }
        return "v\(short)"
    }

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 0) {
            // Sidebar
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 28, height: 28)
                        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Better Stage").font(.system(size: 13.5, weight: .bold)).lineLimit(1)
                        Text(shortVersion).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 34)
                .padding(.bottom, 16)

                VStack(spacing: 3) {
                    ForEach(SettingsPane.allCases) { pane in
                        sidebarRow(pane, isDark: isDark)
                    }
                }
                .padding(.horizontal, 10)

                Spacer()
            }
            .frame(width: 196)
            .frame(maxHeight: .infinity)
            .background(.regularMaterial)

            Rectangle()
                .fill(.primary.opacity(isDark ? 0.12 : 0.09))
                .frame(width: 1)

            // Detail
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: selectedPane.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(selectedPane.badgeColor.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(selectedPane.title).font(.system(size: 16, weight: .semibold))
                        Text(selectedPane.subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 12)

                Divider().opacity(0.6)

                Group {
                    switch selectedPane {
                    case .general: GeneralPane(model: model, actions: actions)
                    case .shelf: ShelfPane(model: model, actions: actions)
                    case .workspaces: WorkspacesPane(model: model, actions: actions)
                    case .windows: WindowsPane(model: model, actions: actions)
                    case .shortcuts: ShortcutsPane(model: model, actions: actions, recorder: recorder)
                    case .about: AboutPane()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isDark ? Color(white: 0.115) : Color(NSColor.windowBackgroundColor))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: selectedPane) { _, next in
            recorder.stop()
            onSelectPane(next)
        }
    }

    private func sidebarRow(_ pane: SettingsPane, isDark: Bool) -> some View {
        let active = selectedPane == pane
        return Button {
            selectedPane = pane
        } label: {
            HStack(spacing: 9) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(active ? .white : pane.badgeColor)
                    .frame(width: 22, height: 22)
                    .background(active ? AnyShapeStyle(pane.badgeColor.gradient) : AnyShapeStyle(pane.badgeColor.opacity(isDark ? 0.18 : 0.13)), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(pane.title)
                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.84))
                Spacer()
                if pane == .general, !model.warnings.isEmpty {
                    Text("\(model.warnings.count)")
                        .font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Color.orange, in: Capsule())
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Color.primary.opacity(isDark ? 0.12 : 0.08) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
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
    @State private var previewContainer: ContainerSettings?
    @Environment(\.colorScheme) private var colorScheme

    private var activeContainer: ContainerSettings {
        previewContainer ?? ContainerSettings(style: model.containerStyle, opacity: model.containerOpacity, blur: model.containerBlur)
    }

    var body: some View {
        let isDark = colorScheme == .dark
        Form {
            if !model.warnings.isEmpty {
                Section(tr("Warnings", "警告")) {
                    ForEach(model.warnings, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                    }
                }
            }

            Section(tr("Appearance & Style", "外观与界面风格")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("Appearance", "外观")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        themeCard(.system, title: tr("System", "跟随系统"), isDark: isDark)
                        themeCard(.dark, title: tr("Dark", "深色"), isDark: isDark)
                        themeCard(.light, title: tr("Light", "浅色"), isDark: isDark)
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("Interface Style", "界面风格")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        styleCard(.classic, title: tr("Classic", "经典"), subtitle: tr("Frosted blur & crisp hairline", "柔和磨砂与精致高光描边"), isDark: isDark)
                        styleCard(.glass, title: tr("Liquid Glass", "液态玻璃"), subtitle: tr("Refractive macOS glass chrome", "原生通透折射液态玻璃"), isDark: isDark)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                containerPreviewBanner(activeContainer, isDark: isDark)
                    .padding(.vertical, 4)

                HStack(spacing: 6) {
                    Text(tr("Presets", "快捷预设")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    presetButton(tr("Clear Glass", "通透玻璃"), .init(style: .glass, opacity: 0.16, blur: 1.0), isDark: isDark)
                    presetButton(tr("Soft Frost", "柔和磨砂"), .init(style: .regular, opacity: 0.24, blur: 0.85), isDark: isDark)
                    presetButton(tr("Solid", "纯色实底"), .init(style: .regular, opacity: 1.0, blur: 0.0), isDark: isDark)
                    presetButton(tr("Hidden", "完全隐藏"), .init(style: .glass, opacity: 0.0, blur: 0.0), isDark: isDark)
                }

                Picker(tr("Container Effect", "容器效果"), selection: binding(model.containerStyle) { s in
                    previewContainer = nil
                    actions.commitContainer(ContainerSettings(style: s, opacity: model.containerOpacity, blur: model.containerBlur))
                }) {
                    Text(tr("Glass", "通透玻璃")).tag(ContainerStyle.glass)
                    Text(tr("Regular", "常规玻璃")).tag(ContainerStyle.regular)
                }
                SliderRow(
                    tr("Opacity", "不透明度"), value: model.containerOpacity, range: ConfigLoader.containerOpacityRange, step: 0.01,
                    format: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { o in
                        let c = ContainerSettings(style: model.containerStyle, opacity: o, blur: model.containerBlur)
                        previewContainer = c
                        actions.previewContainer(c)
                    }
                ) { o in
                    previewContainer = nil
                    actions.commitContainer(ContainerSettings(style: model.containerStyle, opacity: o, blur: model.containerBlur))
                }
                SliderRow(
                    tr("Depth", "质感深度"), value: model.containerBlur, range: ConfigLoader.containerBlurRange, step: 0.01,
                    format: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { b in
                        let c = ContainerSettings(style: model.containerStyle, opacity: model.containerOpacity, blur: b)
                        previewContainer = c
                        actions.previewContainer(c)
                    }
                ) { b in
                    previewContainer = nil
                    actions.commitContainer(ContainerSettings(style: model.containerStyle, opacity: model.containerOpacity, blur: b))
                }
                .disabled(model.containerOpacity >= 0.999)
            } header: {
                Text(tr("Workspace Container", "工作区容器"))
            } footer: {
                Text(tr("Glass uses clear refraction; Regular uses frosted glass. Set both sliders to 0% for a fully transparent container, or Opacity to 100% for fully opaque.",
                        "通透玻璃提供清晰折射，常规玻璃提供柔和磨砂。两项均为 0% 时完全透明，不透明度为 100% 时完全不透明。"))
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section(tr("System", "系统")) {
                Picker(tr("Language", "语言"), selection: binding(model.language) { l in actions.update { $0.language = l.rawValue } }) {
                    ForEach(Language.allCases, id: \.self) { Text($0.nativeName).tag($0) }
                }
                if !model.isDemo {
                    Toggle(tr("Launch at login", "登录时启动"), isOn: binding(model.launchAtLogin) { _ in actions.toggleLaunchAtLogin() }).disabled(!LoginItem.isAvailable)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.containerOpacity) { _, _ in previewContainer = nil }
        .onChange(of: model.containerBlur) { _, _ in previewContainer = nil }
        .onChange(of: model.containerStyle) { _, _ in previewContainer = nil }
    }

    private func themeCard(_ theme: Theme, title: String, isDark: Bool) -> some View {
        let selected = model.theme == theme
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            actions.update { $0.theme = theme.rawValue }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    if theme == .system {
                        HStack(spacing: 0) {
                            miniDesktopSwatch(dark: false)
                            miniDesktopSwatch(dark: true)
                        }
                    } else {
                        miniDesktopSwatch(dark: theme == .dark)
                    }
                }
                .frame(height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 0.75))

                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 10.5)).foregroundStyle(Color.accentColor) }
                    Text(title).font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(isDark ? 0.16 : 0.10) : Color.primary.opacity(isDark ? 0.04 : 0.03), in: shape)
            .overlay(shape.strokeBorder(selected ? Color.accentColor : .primary.opacity(0.10), lineWidth: selected ? 1.5 : 0.75))
        }
        .buttonStyle(PressableStyle(scale: 0.97))
    }

    private func miniDesktopSwatch(dark: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: dark ? [Color(red: 0.14, green: 0.18, blue: 0.30), Color(red: 0.08, green: 0.10, blue: 0.18)] : [Color(red: 0.72, green: 0.86, blue: 0.98), Color(red: 0.88, green: 0.93, blue: 0.99)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(dark ? Color(white: 0.22) : .white)
                .frame(width: 34, height: 24)
                .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
        }
    }

    private func styleCard(_ style: InterfaceStyle, title: String, subtitle: String, isDark: Bool) -> some View {
        let selected = model.style == style
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            actions.update { $0.style = style.rawValue }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(style == .glass
                              ? LinearGradient(colors: [Color.cyan.opacity(0.45), Color.blue.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                              : LinearGradient(colors: [Color.primary.opacity(0.16), Color.primary.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(style == .glass ? 0.65 : 0.25), lineWidth: 0.75))
                    Image(systemName: style == .glass ? "sparkles" : "square.stack.3d.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Color.accentColor)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(isDark ? 0.16 : 0.10) : Color.primary.opacity(isDark ? 0.04 : 0.03), in: shape)
            .overlay(shape.strokeBorder(selected ? Color.accentColor : .primary.opacity(0.10), lineWidth: selected ? 1.5 : 0.75))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
    }

    private func containerPreviewBanner(_ cfg: ContainerSettings, isDark: Bool) -> some View {
        let clamped = cfg.clamped
        let wsTint = StageColor.palette[0].color
        return ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.14, green: 0.24, blue: 0.42), Color(red: 0.28, green: 0.18, blue: 0.44), Color(red: 0.10, green: 0.30, blue: 0.36)]
                    : [Color(red: 0.46, green: 0.74, blue: 0.96), Color(red: 0.68, green: 0.60, blue: 0.95), Color(red: 0.44, green: 0.84, blue: 0.78)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            // Subtle wallpaper pattern
            HStack(spacing: 14) {
                Circle().fill(.white.opacity(0.18)).frame(width: 58, height: 58).offset(x: -24, y: -14)
                Spacer()
                Circle().fill(.yellow.opacity(0.20)).frame(width: 72, height: 72).offset(x: 18, y: 16)
            }

            if !clamped.isTransparent {
                let containerShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                let fillOpacity = clamped.isOpaque ? 0.96 : max(0.04, clamped.opacity * 0.78 + clamped.blur * 0.10)
                containerShape
                    .fill((isDark ? Color(white: 0.14) : Color(white: 0.96)).opacity(fillOpacity))
                    .overlay(containerShape.fill(wsTint.opacity(clamped.isOpaque ? 0.08 : clamped.opacity * 0.22)))
                    .overlay(containerShape.strokeBorder(.white.opacity(clamped.style == .glass ? 0.50 : 0.28), lineWidth: clamped.style == .glass ? 1 : 0.75))
                    .padding(10)
            }

            HStack(spacing: 8) {
                miniWindow(title: "Editor", isDark: isDark)
                miniWindow(title: "Terminal", isDark: isDark)
            }
            .padding(18)
        }
        .frame(height: 92)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.75))
    }

    private func miniWindow(title: String, isDark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                Circle().fill(Color.red.opacity(0.75)).frame(width: 4.5, height: 4.5)
                Circle().fill(Color.yellow.opacity(0.75)).frame(width: 4.5, height: 4.5)
                Circle().fill(Color.green.opacity(0.75)).frame(width: 4.5, height: 4.5)
                Spacer()
            }
            RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(0.16)).frame(width: 44, height: 4)
            RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(0.10)).frame(width: 62, height: 4)
            Spacer(minLength: 0)
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDark ? Color(white: 0.17) : Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
    }

    private func presetButton(_ title: String, _ target: ContainerSettings, isDark: Bool) -> some View {
        let active = activeContainer.style == target.style
            && abs(activeContainer.opacity - target.opacity) < 0.02
            && abs(activeContainer.blur - target.blur) < 0.02
        return Button {
            previewContainer = nil
            actions.commitContainer(target)
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .padding(.horizontal, 8).padding(.vertical, 3.5)
                .background(active ? Color.accentColor.opacity(isDark ? 0.25 : 0.16) : Color.primary.opacity(isDark ? 0.08 : 0.055), in: Capsule())
                .overlay(Capsule().strokeBorder(active ? Color.accentColor : .primary.opacity(0.10), lineWidth: active ? 1 : 0.5))
        }
        .buttonStyle(.plain)
    }
}

private struct ShelfPane: View {
    let model: SettingsModel, actions: SettingsActions
    @State private var previewHeight: Double?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let isCompact = model.shelfStyle == .compact
        let effectiveHeight = previewHeight ?? model.shelfHeight
        let ratio = (effectiveHeight - ConfigLoader.shelfHeightRange.lowerBound) / (ConfigLoader.shelfHeightRange.upperBound - ConfigLoader.shelfHeightRange.lowerBound)
        let schematicShelfH: CGFloat = isCompact ? 17 : (20 + ratio * 22)

        Form {
            Section {
                VStack(spacing: isCompact ? 5 : 6) {
                    // Simulated macOS menu bar
                    HStack(spacing: 4) {
                        Spacer()
                        Circle().fill(StageColor.palette[0].color).frame(width: 5, height: 5)
                        Capsule().fill(.primary.opacity(0.45)).frame(width: 12, height: 4)
                        Circle().fill(StageColor.palette[1].color.opacity(0.6)).frame(width: 4, height: 4)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 11)
                    .background(.primary.opacity(isDark ? 0.12 : 0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                    // Simulated Shelf bar (Cards vs Compact)
                    Group {
                        if isCompact {
                            HStack(spacing: 5) {
                                ForEach(0..<4, id: \.self) { i in
                                    HStack(spacing: 3) {
                                        Circle().fill(StageColor.palette[i].color).frame(width: 4.5, height: 4.5)
                                        Capsule().fill(.primary.opacity(i == 0 ? 0.65 : 0.35)).frame(width: i == 0 ? 22 : 16, height: 3.5)
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(height: 11)
                                    .background(i == 0 ? StageColor.palette[0].color.opacity(isDark ? 0.28 : 0.20) : Color.clear, in: Capsule())
                                    .overlay(Capsule().strokeBorder(i == 0 ? StageColor.palette[0].color.opacity(0.70) : .clear, lineWidth: 0.75))
                                }
                            }
                            .padding(.horizontal, 5)
                            .frame(height: schematicShelfH)
                            .background(.primary.opacity(model.shelfPinned ? (isDark ? 0.14 : 0.09) : 0.05), in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(model.shelfPinned ? Color.accentColor.opacity(0.65) : .primary.opacity(0.24), style: StrokeStyle(lineWidth: 1, dash: model.shelfPinned ? [] : [4, 3]))
                            }
                        } else {
                            HStack(spacing: 6) {
                                ForEach(0..<4, id: \.self) { i in
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(StageColor.palette[i].color.opacity(i == 0 ? 0.35 : 0.18))
                                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(StageColor.palette[i].color.opacity(i == 0 ? 0.85 : 0.35), lineWidth: 0.75))
                                }
                            }
                            .padding(5)
                            .frame(height: schematicShelfH)
                            .background(.primary.opacity(model.shelfPinned ? (isDark ? 0.12 : 0.08) : 0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(model.shelfPinned ? Color.accentColor.opacity(0.65) : .primary.opacity(0.24), style: StrokeStyle(lineWidth: 1, dash: model.shelfPinned ? [] : [4, 3]))
                            }
                        }
                    }

                    // Simulated Tiled Windows underneath
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.primary.opacity(isDark ? 0.10 : 0.06))
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.primary.opacity(isDark ? 0.10 : 0.06))
                    }
                    .frame(maxHeight: .infinity)
                }
                .padding(10)
                .frame(height: 118)
                .background(
                    LinearGradient(colors: isDark ? [Color(white: 0.16), Color(white: 0.12)] : [Color(white: 0.94), Color(white: 0.89)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.10), lineWidth: 0.75))
                .animation(Motion.animation(Motion.hover), value: model.shelfPinned)
                .animation(Motion.animation(Motion.hover), value: model.shelfStyle)
                .padding(.vertical, 4)

                HStack(spacing: 10) {
                    shelfStyleCard(.cards, title: tr("Cards", "卡片"), subtitle: tr("Thumbnails of open windows", "缩略预览各区窗口排布"), isDark: isDark)
                    shelfStyleCard(.compact, title: tr("Compact", "精简"), subtitle: tr("Slim pill bar matching taskbar", "细条胶囊栏，呼应底部任务栏"), isDark: isDark)
                }
                .padding(.vertical, 4)

                Toggle(isOn: binding(model.shelfPinned) { on in actions.update { $0.shelf[orNew: .init()].pinned = on } }) {
                    Text(tr("Pin shelf to screen", "固定显示预览架"))
                    Text(tr("Stays below the menu bar; windows tile underneath it", "常驻菜单栏下方，窗口在其下方排布"))
                }
                SliderRow(
                    tr("Height", "高度"), value: model.shelfHeight, range: ConfigLoader.shelfHeightRange, step: 1,
                    format: { "\(Int($0)) pt" },
                    onPreview: { previewHeight = $0 }
                ) { h in
                    previewHeight = nil
                    actions.update { $0.shelf[orNew: .init()].height = h }
                }
                .disabled(isCompact)
            } header: {
                Text(tr("Shelf", "预览架"))
            } footer: {
                if isCompact {
                    Text(tr("Height applies to Cards layout; Compact uses a fixed slim bar.", "高度仅适用于卡片样式，精简样式采用固定细条高度。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.shelfHeight) { _, _ in previewHeight = nil }
    }

    private func shelfStyleCard(_ style: ShelfStyle, title: String, subtitle: String, isDark: Bool) -> some View {
        let selected = model.shelfStyle == style
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            actions.update { $0.shelf[orNew: .init()].style = style.rawValue }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(isDark ? 0.06 : 0.04))
                    if style == .compact {
                        HStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { i in
                                HStack(spacing: 2.5) {
                                    Circle().fill((selected ? Color.accentColor : Color.primary).opacity(i == 0 ? 0.85 : 0.40)).frame(width: 4, height: 4)
                                    Capsule().fill((selected ? Color.accentColor : Color.primary).opacity(i == 0 ? 0.55 : 0.25)).frame(width: 14, height: 3.5)
                                }
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background((selected ? Color.accentColor : Color.primary).opacity(i == 0 ? 0.18 : 0.05), in: Capsule())
                            }
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.primary.opacity(isDark ? 0.08 : 0.05), in: Capsule())
                    } else {
                        HStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill((selected ? Color.accentColor : Color.primary).opacity(i == 0 ? 0.28 : 0.14))
                                    .frame(height: 24)
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                }
                .frame(height: 40)

                HStack(spacing: 5) {
                    Image(systemName: style == .compact ? "capsule" : "rectangle.on.rectangle")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color.accentColor)
                    }
                }
                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(selected ? Color.accentColor.opacity(isDark ? 0.16 : 0.10) : Color.primary.opacity(isDark ? 0.04 : 0.03), in: shape)
            .overlay(shape.strokeBorder(selected ? Color.accentColor : .primary.opacity(0.10), lineWidth: selected ? 1.5 : 0.75))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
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
                    Text(tr("\(model.workspaces.count) workspaces · Drag apps here to route new windows.", "共 \(model.workspaces.count) 个工作区 · 拖入 App 可指定其新窗口的打开位置。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { actions.writeWorkspaces(Array(model.workspaces.dropLast())) } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                        .accessibilityLabel(tr("Remove last workspace", "移除末尾工作区")).help(tr("Remove last workspace", "移除末尾工作区")).disabled(model.workspaces.count <= 1)
                    Button {
                        let i = model.workspaces.count + 1; actions.writeWorkspaces(model.workspaces + [.init(index: i, name: "", layout: nil, color: .default(forIndex: i), apps: [])])
                    } label: { Image(systemName: "plus").frame(width: 14, height: 14) }.accessibilityLabel(tr("Add workspace", "添加工作区")).help(tr("Add workspace", "添加工作区"))
                }.textCase(nil)
            } footer: { Text(tr("Click the color dot to pick a palette tint, + to pick an app, or right-click an assigned app for options.", "点按色块可选择工作区颜色，点按 + 添加 App，右键已分配的 App 可设置跟随切换或移除。")).font(.callout).foregroundStyle(.secondary) }
        }.formStyle(.grouped)
    }
}

private struct WorkspaceRowView: View {
    let row: SettingsModel.WorkspaceRow, defaultLayout: LayoutMode, commit: (SettingsModel.WorkspaceRow) -> Void
    @State private var targeted = false
    @State private var pickingColor = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    pickingColor.toggle()
                } label: {
                    ZStack {
                        Circle().fill(row.color.color).frame(width: 16, height: 16)
                        Circle().strokeBorder(.white.opacity(isDark ? 0.35 : 0.70), lineWidth: 1).frame(width: 16, height: 16)
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Color of workspace \(row.index)", "工作区 \(row.index) 的颜色"))
                .popover(isPresented: $pickingColor, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 8), count: 5), spacing: 8) {
                            ForEach(StageColor.palette, id: \.self) { color in
                                let selected = color == row.color
                                Button {
                                    var u = row; u.color = color; commit(u); pickingColor = false
                                } label: {
                                    Circle().fill(color.color).frame(width: 20, height: 20)
                                        .overlay {
                                            if selected {
                                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Divider()
                        ColorPicker(tr("Custom…", "自定义…"), selection: Binding(get: { row.color.color }, set: { color in
                            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                            var u = row; u.color = StageColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent); commit(u)
                        }), supportsOpacity: false)
                        .font(.system(size: 11.5))
                    }
                    .padding(12)
                }

                Text("\(row.index)")
                    .font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(.primary.opacity(isDark ? 0.08 : 0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                CommitTextField(title: tr("Name of workspace \(row.index)", "工作区 \(row.index) 的名称"), prompt: tr("Workspace \(row.index)", "工作区 \(row.index)"), source: row.name, width: 150) { raw in
                    let t = raw.trimmingCharacters(in: .whitespaces); guard t != row.name else { return }; var u = row; u.name = t; commit(u)
                }

                Spacer(minLength: 4)

                if let shortcut = row.shortcut { KeyCap(text: shortcut).fixedSize() }

                Picker(tr("Layout of workspace \(row.index)", "工作区 \(row.index) 的布局"), selection: Binding(get: { row.layout }, set: { var u = row; u.layout = $0; commit(u) })) {
                    Text(tr("Default · \(defaultLayout.title)", "默认 · \(defaultLayout.title)")).tag(nil as LayoutMode?); Divider()
                    ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.labelsHidden().frame(width: 120, alignment: .trailing)
            }

            HStack(spacing: 6) {
                Button { add(pickApps()) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                        Text(tr("App", "添加 App")).font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.primary.opacity(isDark ? 0.07 : 0.05), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Add app to workspace \(row.index)", "为工作区 \(row.index) 添加 App"))
                .help(tr("Assign apps whose new windows open here", "添加新窗口在此打开的 App"))

                if row.apps.isEmpty {
                    Text(tr("No routed apps — drop .app here", "暂无绑定 App — 可拖入 .app"))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(row.apps) { app in
                                HStack(spacing: 5) {
                                    Image(nsImage: AppInfo.icon(app.bundleID)).resizable().frame(width: 16, height: 16)
                                    Text(AppInfo.name(app.bundleID)).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                    Button {
                                        var u = row; if let i = u.apps.firstIndex(of: app) { u.apps[i].follow.toggle() }; commit(u)
                                    } label: {
                                        Image(systemName: "arrow.turn.down.right")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(app.follow ? row.color.color : .secondary.opacity(0.45))
                                    }
                                    .buttonStyle(.plain)
                                    .help(tr("Toggle follow new windows", "切换：新窗口打开时跟随切换"))
                                    Button {
                                        var u = row; u.apps.removeAll { $0 == app }; commit(u)
                                    } label: {
                                        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(tr("Remove", "移除"))
                                }
                                .padding(.horizontal, 7).padding(.vertical, 3.5)
                                .background(.primary.opacity(isDark ? 0.08 : 0.055), in: Capsule())
                                .overlay(Capsule().strokeBorder(app.follow ? row.color.color.opacity(0.5) : .clear, lineWidth: 0.75))
                                .help(AppInfo.name(app.bundleID) + (app.follow ? tr(" — follows new windows", " — 新窗口打开时跟随切换") : ""))
                                .contextMenu {
                                    Toggle(tr("Follow New Windows", "新窗口打开时跟随切换"), isOn: Binding(get: { app.follow }, set: { f in
                                        var u = row; if let i = u.apps.firstIndex(of: app) { u.apps[i].follow = f }; commit(u)
                                    }))
                                    Button(tr("Remove", "移除"), role: .destructive) { var u = row; u.apps.removeAll { $0 == app }; commit(u) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background {
            let s = RoundedRectangle(cornerRadius: 8, style: .continuous)
            s.fill(Color.accentColor.opacity(0.12)).overlay(s.strokeBorder(Color.accentColor, lineWidth: 1.5)).opacity(targeted ? 1 : 0)
        }
        .padding(.horizontal, -6)
        .dropDestination(for: URL.self) { urls, _ in add(urls); return true } isTargeted: { targeted = $0 }
        .animation(Motion.hover, value: targeted)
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
    @State private var previewOuter: Double?
    @State private var previewInner: Double?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let outer = previewOuter ?? model.outerGap
        let inner = previewInner ?? model.innerGap

        Form {
            Section(tr("Default Layout", "默认布局")) {
                HStack(spacing: 10) {
                    ForEach(LayoutMode.allCases, id: \.self) { mode in
                        layoutCard(mode, isDark: isDark)
                    }
                }
                .padding(.vertical, 4)
            }

            Section(tr("Spacing", "窗口边距与间距")) {
                HStack(spacing: 16) {
                    gapSchematic(outer: outer, inner: inner, isDark: isDark)
                    VStack(spacing: 12) {
                        SliderRow(
                            tr("Outer margin", "窗口外边距"), value: model.outerGap, range: ConfigLoader.gapRange, step: 1,
                            format: { "\(Int($0)) pt" }, onPreview: { previewOuter = $0 }
                        ) { g in previewOuter = nil; actions.update { $0.gaps[orNew: .init()].outer = g } }
                        SliderRow(
                            tr("Tile gap", "平铺窗口间距"), value: model.innerGap, range: ConfigLoader.gapRange, step: 1,
                            format: { "\(Int($0)) pt" }, onPreview: { previewInner = $0 }
                        ) { g in previewInner = nil; actions.update { $0.gaps[orNew: .init()].inner = g } }
                    }
                }
                .padding(.vertical, 4)
            }

            Section(tr("Focus", "专注")) {
                Toggle(tr("Dim other apps' windows", "调暗其他 App 窗口"), isOn: binding(model.dimEnabled) { on in actions.update { $0.dimInactiveWindows = on } })
                SliderRow(tr("Dimming", "调暗程度"), value: model.dimAmount, range: ConfigLoader.dimRange, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" }) { a in actions.update { $0.dimAmount = a } }.disabled(!model.dimEnabled)
            }

            Section {
                if model.floatRules.isEmpty { Text(tr("No floating rules", "暂无浮动规则")).foregroundStyle(.secondary) }
                ForEach(Array(model.floatRules.enumerated()), id: \.offset) { offset, rule in
                    HStack(spacing: 8) {
                        Image(nsImage: AppInfo.icon(rule.bundleID)).resizable().frame(width: 20, height: 20)
                        Text(AppInfo.name(rule.bundleID)).font(.system(size: 12.5, weight: .medium)).help(rule.bundleID)
                        Spacer()
                        CommitTextField(title: "", prompt: tr("Any window title", "任意窗口标题"), source: rule.title ?? "", width: 190) { raw in
                            let t = raw.trimmingCharacters(in: .whitespaces), u = SettingsModel.FloatRow(bundleID: rule.bundleID, title: t.isEmpty ? nil : t)
                            if u != rule { var rows = model.floatRules; rows[offset] = u; actions.writeFloatRules(rows) }
                        }.help(tr("Float only windows whose title contains this text", "仅对标题包含此文本的窗口生效"))
                        Button { var rows = model.floatRules; rows.remove(at: offset); actions.writeFloatRules(rows) } label: { Image(systemName: "minus.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary).help(tr("Remove", "移除"))
                    }
                }
            } header: { Text(tr("Always float", "始终浮动")) } footer: {
                HStack { Text(tr("Non-resizable windows float automatically.", "不可调整大小的窗口会自动浮动。")).font(.callout).foregroundStyle(.secondary); Spacer(); Button(tr("Add App…", "添加 App…")) { add(pickApps()) } }
            }.dropDestination(for: URL.self) { urls, _ in add(urls); return true }
        }
        .formStyle(.grouped)
        .onChange(of: model.outerGap) { _, _ in previewOuter = nil }
        .onChange(of: model.innerGap) { _, _ in previewInner = nil }
    }

    private func layoutCard(_ mode: LayoutMode, isDark: Bool) -> some View {
        let selected = model.defaultLayout == mode
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            actions.update { $0.layout[orNew: .init()].defaultMode = mode.configName }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                layoutSchematic(mode, selected: selected, isDark: isDark)
                    .frame(height: 44)
                    .frame(maxWidth: .infinity)
                    .background(.primary.opacity(isDark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                HStack(spacing: 4) {
                    Image(systemName: mode.symbolName).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(mode.title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.accentColor) }
                }
                Text(mode.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(selected ? Color.accentColor.opacity(isDark ? 0.16 : 0.10) : Color.primary.opacity(isDark ? 0.04 : 0.03), in: shape)
            .overlay(shape.strokeBorder(selected ? Color.accentColor : .primary.opacity(0.10), lineWidth: selected ? 1.5 : 0.75))
        }
        .buttonStyle(PressableStyle(scale: 0.97))
    }

    @ViewBuilder
    private func layoutSchematic(_ mode: LayoutMode, selected: Bool, isDark: Bool) -> some View {
        let tint = selected ? Color.accentColor : Color.primary
        switch mode {
        case .bsp:
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.28))
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.20))
                    RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.15))
                }
            }.padding(6)
        case .stack:
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.12)).padding(.horizontal, 12).padding(.top, 5)
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.20)).padding(.horizontal, 8).padding(.top, 10)
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.32)).padding(.horizontal, 4).padding(.top, 15)
            }.padding(5)
        case .float:
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.16)).frame(width: 48, height: 24).offset(x: -10, y: -4)
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.32)).frame(width: 44, height: 24).offset(x: 10, y: 4)
            }
        }
    }

    private func gapSchematic(outer: Double, inner: Double, isDark: Bool) -> some View {
        let o = CGFloat(min(12, max(2, outer / 5)))
        let g = CGFloat(min(10, max(1, inner / 5)))
        return HStack(spacing: g) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.accentColor.opacity(0.28))
            VStack(spacing: g) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.accentColor.opacity(0.22))
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.accentColor.opacity(0.16))
            }
        }
        .padding(o)
        .frame(width: 92, height: 64)
        .background(.primary.opacity(isDark ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 0.75))
    }

    private func add(_ urls: [URL]) {
        let added = bundleIDs(urls).filter { id in !model.floatRules.contains { $0.bundleID == id && $0.title == nil } }
        if !added.isEmpty { actions.writeFloatRules(model.floatRules + added.map { .init(bundleID: $0, title: nil) }) }
    }
}

private struct ShortcutsPane: View {
    let model: SettingsModel, actions: SettingsActions, recorder: ShortcutRecorder
    @State private var confirmingRemoval = false
    @State private var query = ""
    @State private var boundOnly = false
    @Environment(\.colorScheme) private var colorScheme

    private var boundCount: Int {
        model.hotkeySections.reduce(0) { $0 + $1.rows.filter { !$0.combos.isEmpty }.count }
    }

    private var filteredSections: [SettingsModel.HotkeySection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.hotkeySections.compactMap { section in
            let rows = section.rows.filter { row in
                (!boundOnly || !row.combos.isEmpty) && (q.isEmpty || row.action.localizedCaseInsensitiveContains(q) || section.title.localizedCaseInsensitiveContains(q))
            }
            return rows.isEmpty ? nil : SettingsModel.HotkeySection(title: section.title, rows: rows)
        }
    }

    var body: some View {
        let isDark = colorScheme == .dark
        Form {
            Section(tr("Hold keys", "长按按键")) {
                Toggle(isOn: binding(model.overviewOn) { on in actions.update { $0.overviewKey = (on ? OverviewKey.option : .off).rawValue } }) {
                    HStack(spacing: 6) {
                        KeyCap(text: "⌥", size: 10)
                        Text(tr("Hold ⌥ for Overview", "长按 ⌥ 打开总览"))
                    }
                    Text(tr("Shortcuts using ⌥ still trigger immediately", "组合快捷键中的 ⌥ 仍立即生效"))
                }
                Toggle(isOn: binding(model.fanOnHold) { on in actions.update { $0.fanDeckOnHold = on } }) {
                    HStack(spacing: 6) {
                        KeyCap(text: "⌃⌥", size: 10)
                        Text(tr("Hold ⌃⌥ to fan out Deck", "长按 ⌃⌥ 展开牌组"))
                    }
                    Text(tr("Use ↑ ↓ to browse and release to focus. Also available from the menu bar panel.", "按 ↑ ↓ 翻看，松开即可置前；也可从菜单栏面板展开。"))
                }
                SliderRow(tr("Hold delay", "长按延迟"), detail: tr("Prevents accidental triggers from other apps' shortcuts", "避免误触其他 App 的快捷键"), value: model.holdDelay, range: ConfigLoader.holdDelayRange, step: 0.1,
                          format: { tr(String(format: "%.1f s", $0), String(format: "%.1f 秒", $0)) }) { d in actions.update { $0.holdDelay = d } }.disabled(!model.overviewOn && !model.fanOnHold)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(.secondary)
                            TextField(tr("Filter commands…", "搜索命令…"), text: $query).textFieldStyle(.plain).font(.system(size: 12.5))
                            if !query.isEmpty {
                                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary) }.buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.primary.opacity(isDark ? 0.08 : 0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                        Button {
                            boundOnly.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(tr("Bound", "已绑定")).font(.system(size: 11.5, weight: .medium))
                                if boundCount > 0 {
                                    Text("\(boundCount)").font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                                }
                            }
                            .foregroundStyle(boundOnly ? Color.accentColor : .secondary)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(boundOnly ? Color.accentColor.opacity(isDark ? 0.22 : 0.14) : Color.primary.opacity(isDark ? 0.08 : 0.055), in: Capsule())
                            .overlay(Capsule().strokeBorder(boundOnly ? Color.accentColor : .clear, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)

                        Button(tr("Remove All", "全部移除")) { confirmingRemoval = true }
                            .disabled(boundCount == 0)
                            .confirmationDialog(tr("Remove all shortcuts?", "移除全部快捷键？"), isPresented: $confirmingRemoval) {
                                Button(tr("Remove All", "全部移除"), role: .destructive, action: actions.removeAllShortcuts)
                            }
                    }

                    Text(tr("No shortcuts are set by default. Click + to add, click a shortcut to replace, or Esc to cancel.", "默认无快捷键。点按 + 添加，点按已有快捷键修改，按 Esc 取消。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            if filteredSections.isEmpty {
                Section {
                    Text(tr("No matching commands", "没有匹配的命令"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                }
            } else {
                ForEach(filteredSections) { section in
                    Section(section.title) {
                        ForEach(section.rows) { row in
                            LabeledContent(row.action) { ShortcutField(row: row, recorder: recorder, set: actions.setShortcuts) }
                        }
                    }
                }
            }
        }.formStyle(.grouped).onDisappear { recorder.stop() }
    }
}

private struct ShortcutField: View {
    let row: SettingsModel.HotkeyRow, recorder: ShortcutRecorder, set: ([KeyCombo], Command) -> Void
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 6) {
            ForEach(row.combos, id: \.self) { combo in
                if isRec(combo) { prompt } else {
                    HStack(spacing: 4) {
                        Button(combo.description) { rec(combo) }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        Button { set(row.combos.filter { $0 != combo }, row.command) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }.buttonStyle(.plain).foregroundStyle(.tertiary).help(tr("Remove shortcut", "移除此快捷键"))
                    }
                    .padding(.leading, 8).padding(.trailing, 5).padding(.vertical, 3)
                    .background(.primary.opacity(isDark ? 0.12 : 0.08), in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(isDark ? 0.14 : 0.10), lineWidth: 0.5))
                }
            }
            if isRec(nil) { prompt } else {
                Button { rec(nil) } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(.primary.opacity(isDark ? 0.07 : 0.05), in: Circle())
                }.buttonStyle(.plain).help(tr("Add shortcut", "添加快捷键"))
            }
        }
    }
    private var prompt: some View {
        Text(tr("Press shortcut…", "按下快捷键…"))
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: 1))
    }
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
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84).shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    Text("Better Stage").font(.title2.bold()).foregroundStyle(.primary)
                    Text(tr("A macOS workspace manager that leaves the screen to your windows.", "把屏幕留给窗口的 macOS 工作区管理器。")).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 7) {
                        ForEach(Array(StageColor.palette.prefix(5).enumerated()), id: \.offset) { i, c in
                            Circle().fill(c.color.gradient).frame(width: 8, height: 8).shadow(color: i == 0 ? c.color : .clear, radius: 4).opacity(i == 0 ? 1 : 0.65)
                        }
                    }.padding(.top, 2)
                    Text(version).font(.callout.monospacedDigit()).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 3).background(.quaternary.opacity(0.6), in: Capsule()).textSelection(.enabled)
                }.frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 12)
            }
            Section { LabeledContent(tr("Bugs or suggestions?", "遇到问题或有建议？")) { Link(tr("Open an Issue", "提交 Issue"), destination: Self.repo.appending(path: "issues")) } }
        }.formStyle(.grouped).scrollDisabled(true)
    }
}

@MainActor private func binding<T: Sendable>(_ value: T, _ set: @escaping @MainActor @Sendable (T) -> Void) -> Binding<T> { Binding(get: { value }, set: { next in MainActor.assumeIsolated { set(next) } }) }

@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model = SettingsModel(), recorder = ShortcutRecorder(); var actions = SettingsActions(), level = NSWindow.Level.normal
    private var window: NSWindow?, pane = SettingsPane.general
    var isVisible: Bool { window?.isVisible == true }
    func show() {
        recorder.onPause = actions.pauseShortcuts
        if window == nil {
            let w = NSWindow(contentViewController: makeRoot())
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.autorecalculatesKeyViewLoop = true
            w.title = tr("Better Stage Settings", "Better Stage 设置")
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.level = level
            window = w
        }
        NSApp.setActivationPolicy(.regular); NSApp.activate(); window?.makeKeyAndOrderFront(nil)
    }
    func rebuild() {
        guard let window, window.isVisible else { self.window = nil; return }
        window.contentViewController = makeRoot()
        window.title = tr("Better Stage Settings", "Better Stage 设置")
    }
    private func makeRoot() -> NSHostingController<SettingsRootView> {
        NSHostingController(rootView: SettingsRootView(model: model, actions: actions, recorder: recorder, initialPane: pane) { [weak self] next in
            self?.pane = next
        })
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
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("Welcome to Better Stage", "欢迎使用 Better Stage")).font(.title2.bold())
                    Text(tr("Two steps to get started.", "完成以下两步即可开始。")).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                step(1, done: model.accessibility, title: tr("Accessibility", "辅助功能"), detail: tr("Required to move and arrange windows", "用于移动和排列窗口"), action: tr("Allow…", "授权…"), isDark: isDark) { Permissions.askForAccessibility() }
                Divider()
                step(2, done: model.stageManagerOff, title: tr("Turn off Stage Manager", "关闭台前调度"), detail: tr("Avoids conflicts with Better Stage", "避免与 Better Stage 冲突"), action: tr("Open Desktop & Dock", "打开桌面与程序坞"), isDark: isDark) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }
            .padding(.horizontal, 14)
            .background(.primary.opacity(isDark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(isDark ? 0.10 : 0.08), lineWidth: 0.75))

            HStack(spacing: 6) {
                Image(systemName: "lightbulb").font(.system(size: 11.5)).foregroundStyle(Color.accentColor)
                Text(tr("Tip: Hold ⌥ anytime to preview all workspaces.", "提示：随时长按 ⌥ 即可一览所有工作区。")).font(.system(size: 12)).foregroundStyle(.secondary)
            }

            HStack {
                Text(model.allDone ? tr("All set. Closing automatically…", "设置完成，窗口将自动关闭。") : tr("Closes automatically once both steps are done.", "两步完成后将自动关闭。")).font(.callout).foregroundStyle(.secondary)
                Spacer(); Button(tr("Later", "稍后"), action: close)
            }
        }.padding(24).frame(width: 500).animation(Motion.select, value: model.allDone)
    }
    private func step(_ n: Int, done: Bool, title: String, detail: String, action: String, isDark: Bool, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.primary.opacity(isDark ? 0.12 : 0.08)))
                if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).transition(.scale.combined(with: .opacity)) }
                else { Text("\(n)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary) }
            }.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) { Text(title).fontWeight(.semibold); Text(detail).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if done {
                Label(tr("Done", "已完成"), systemImage: "checkmark.circle.fill").font(.callout.weight(.medium)).foregroundStyle(.green)
            } else {
                Button(action, action: perform).buttonStyle(.borderedProminent).controlSize(.small)
            }
        }.padding(.vertical, 13).animation(Motion.select, value: done)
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
