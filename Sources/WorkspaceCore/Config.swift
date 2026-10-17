import Foundation

/// On-disk configuration (JSON). Every field is optional so a partial file still works.
public struct ConfigFile: Codable, Sendable {
    public struct WorkspaceEntry: Codable, Sendable {
        public var name: String?
        /// No longer supported: only the main display is managed. Read only to warn about it.
        public var display: String?
        /// "bsp", "stack" or "float"; falls back to `layout.default`.
        public var layout: String?
    }

    public struct AppRule: Codable, Sendable {
        public var bundleId: String
        /// Workspace name, or its 1-based index.
        public var workspace: String
        /// Switch to the workspace when the rule sends a new window to an inactive one.
        public var follow: Bool?
    }

    public struct FloatRuleEntry: Codable, Sendable {
        public var bundleId: String
        /// Case-insensitive substring of the window title.
        public var title: String?
    }

    public struct Layout: Codable, Sendable {
        public var defaultMode: String?
        enum CodingKeys: String, CodingKey { case defaultMode = "default" }
    }

    public struct Gaps: Codable, Sendable {
        public var outer: Double?
        public var inner: Double?
    }

    public struct Sidebar: Codable, Sendable {
        public var position: StripPosition?
        public var size: Double?
        public var showWallpaper: Bool?
        /// Continuously update previews of other workspaces (default), or keep the last still.
        public var livePreview: Bool?
    }

    /// "en" or "zh".
    public var language: String?
    /// "system", "dark" or "light".
    public var theme: String?
    /// Dim the windows of apps other than the focused one.
    public var dimInactiveWindows: Bool?
    /// Opacity of the dimming, 0.05–0.8.
    public var dimAmount: Double?
    public var layout: Layout?
    public var workspaces: [WorkspaceEntry]?
    public var appRules: [AppRule]?
    public var floatRules: [FloatRuleEntry]?
    public var gaps: Gaps?
    public var sidebar: Sidebar?
    /// Former name of `sidebar`, still accepted.
    public var strip: Sidebar?
    /// Combo → command, e.g. `"alt+1": "workspace 1"`. Merged over the default bindings; "none" unbinds.
    public var hotkeys: [String: String]?
    public var previewFPS: Double?

    public init() {}
}

public struct WorkspaceDefinition: Equatable, Sendable {
    public let id: WorkspaceID
    public let index: Int
    public let name: String?
    /// Explicit layout; nil uses the global default.
    public let layout: LayoutMode?
    public var label: String { name ?? String(index) }
}

public struct AppRoute: Equatable, Sendable {
    public var workspace: WorkspaceID
    public var follow: Bool

    public init(workspace: WorkspaceID, follow: Bool) {
        self.workspace = workspace
        self.follow = follow
    }
}

/// Windows matching a float rule are never tiled.
public struct FloatRule: Equatable, Sendable {
    public var bundleID: String
    public var titleContains: String?

    public init(bundleID: String, titleContains: String?) {
        self.bundleID = bundleID
        self.titleContains = titleContains
    }

    public func matches(bundleID: String?, title: String?) -> Bool {
        guard bundleID == self.bundleID else { return false }
        guard let titleContains else { return true }
        return title?.localizedCaseInsensitiveContains(titleContains) ?? false
    }
}

public struct LayoutSettings: Equatable, Sendable {
    public var defaultMode: LayoutMode
    /// Space between neighbouring tiled windows. The outer gap lives in `StripSettings.gap`.
    public var innerGap: Double

    public init(defaultMode: LayoutMode = .bsp, innerGap: Double = 8) {
        self.defaultMode = defaultMode
        self.innerGap = innerGap
    }
}

/// Appearance of the sidebar and menus.
public enum Theme: String, Sendable, CaseIterable {
    case system, dark, light
}

public struct DimSettings: Equatable, Sendable {
    public var enabled: Bool
    public var amount: Double

    public init(enabled: Bool = true, amount: Double = 0.25) {
        self.enabled = enabled
        self.amount = amount
    }
}

public struct HotkeyBinding: Equatable, Sendable {
    public let combo: KeyCombo
    public let command: Command
}

public struct ResolvedConfig: Equatable, Sendable {
    public var workspaces: [WorkspaceDefinition]
    public var appRules: [String: AppRoute]
    public var floatRules: [FloatRule]
    public var hotkeys: [HotkeyBinding]
    public var strip: StripSettings
    public var layout: LayoutSettings
    public var theme: Theme
    public var language: Language
    public var dim: DimSettings
    public var previewFramesPerSecond: Double
}

public struct ConfigLoadResult: Sendable {
    public let config: ResolvedConfig
    /// Human-readable problems; the offending entries were skipped.
    public let warnings: [String]

    public init(config: ResolvedConfig, warnings: [String]) {
        self.config = config
        self.warnings = warnings
    }
}

public enum ConfigLoader {
    public static let defaultWorkspaceCount = 5
    public static let previewRateRange = 1.0...15.0
    public static let gapRange = 0.0...64.0
    public static let dimRange = 0.05...0.8

    public static let defaultHotkeys: [(String, String)] = {
        var bindings: [(String, String)] = []
        for n in 1...9 {
            bindings.append(("alt+\(n)", "workspace \(n)"))
            bindings.append(("alt+shift+\(n)", "move-window \(n)"))
        }
        bindings += [
            ("alt+tab", "workspace-back-and-forth"),
            ("alt+]", "workspace-next"),
            ("alt+[", "workspace-prev"),
        ]
        for direction in Direction.allCases {
            bindings.append(("ctrl+alt+\(direction.rawValue)", "focus \(direction.rawValue)"))
            bindings.append(("ctrl+alt+shift+\(direction.rawValue)", "swap \(direction.rawValue)"))
        }
        // Vim-style focus, in the order left, down, up, right.
        for (key, direction) in zip(["h", "j", "k", "l"], ["left", "down", "up", "right"]) {
            bindings.append(("ctrl+alt+\(key)", "focus \(direction)"))
        }
        bindings += [
            ("ctrl+alt+=", "resize grow"),
            ("ctrl+alt+-", "resize shrink"),
            ("ctrl+alt+0", "balance"),
            ("ctrl+alt+r", "rotate"),
            // ⌃⌥T is commonly taken by launchers' keyboard taps and never reaches hotkeys.
            ("ctrl+alt+space", "toggle-layout"),
            ("ctrl+alt+f", "toggle-float"),
        ]
        return bindings
    }()

    public static func resolve(data: Data) throws -> ConfigLoadResult {
        let file = try JSONDecoder().decode(ConfigFile.self, from: data)
        return resolve(file)
    }

    public static func resolve(_ file: ConfigFile) -> ConfigLoadResult {
        var warnings: [String] = []

        // Read first: every warning below is written in this language.
        var language = Language.en
        if let text = file.language {
            if let parsed = Language(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) {
                language = parsed
            } else {
                warnings.append("Language \"\(text)\" is invalid; expected en or zh. Using English")
            }
        }
        let t = language.text

        func layoutMode(_ text: String?, context: (en: String, zh: String)) -> LayoutMode? {
            guard let text else { return nil }
            if let mode = LayoutMode(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) { return mode }
            warnings.append(t("\(context.en) \"\(text)\" is invalid; expected bsp, stack or float",
                              "\(context.zh)“\(text)”无效，可选 bsp、stack、float"))
            return nil
        }

        var layout = LayoutSettings()
        if let mode = layoutMode(file.layout?.defaultMode, context: ("Default layout", "默认布局")) { layout.defaultMode = mode }

        var theme = Theme.system
        if let text = file.theme {
            if let parsed = Theme(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) {
                theme = parsed
            } else {
                warnings.append(t("Theme \"\(text)\" is invalid; expected system, dark or light. Following the system",
                                  "外观“\(text)”无效，可选 system、dark、light，已跟随系统"))
            }
        }

        let entries = file.workspaces ?? Array(repeating: .init(), count: defaultWorkspaceCount)
        let count = max(entries.count, 1)

        var definitions: [WorkspaceDefinition] = []
        var usedNames = Set<String>()
        for (offset, entry) in (entries.isEmpty ? [.init()] : entries).enumerated() {
            let index = offset + 1
            var name = entry.name?.trimmingCharacters(in: .whitespaces)
            if name?.isEmpty == true { name = nil }
            if let n = name {
                if usedNames.contains(n) {
                    warnings.append(t("Workspace name \"\(n)\" is used twice; workspace \(index) uses its number",
                                      "工作区名称“\(n)”重复，第 \(index) 个工作区改用序号"))
                    name = nil
                } else if let number = Int(n), (1...count).contains(number), number != index {
                    warnings.append(t("Workspace name \"\(n)\" clashes with the number of workspace \(number); workspace \(index) uses its number",
                                      "工作区名称“\(n)”与第 \(number) 个工作区的序号冲突，第 \(index) 个工作区改用序号"))
                    name = nil
                } else {
                    usedNames.insert(n)
                }
            }
            definitions.append(WorkspaceDefinition(
                id: WorkspaceID(index), index: index, name: name,
                layout: layoutMode(entry.layout, context: ("Layout of workspace \(index)", "第 \(index) 个工作区的布局"))))
        }
        if entries.contains(where: { $0.display != nil }) {
            warnings.append(t("The workspace \"display\" field is no longer supported (only the main display is managed) and was ignored",
                              "工作区的 display 字段已不再支持（只管理主显示器），已忽略"))
        }

        func lookup(_ reference: String) -> WorkspaceID? {
            let ref = reference.trimmingCharacters(in: .whitespaces)
            if let named = definitions.first(where: { $0.name == ref }) { return named.id }
            if let n = Int(ref), definitions.indices.contains(n - 1) { return definitions[n - 1].id }
            return nil
        }

        var rules: [String: AppRoute] = [:]
        for rule in file.appRules ?? [] {
            if let target = lookup(rule.workspace) {
                rules[rule.bundleId] = AppRoute(workspace: target, follow: rule.follow ?? false)
            } else {
                warnings.append(t("App rule \(rule.bundleId): workspace \"\(rule.workspace)\" does not exist; ignored",
                                  "应用规则 \(rule.bundleId)：工作区“\(rule.workspace)”不存在，已忽略"))
            }
        }
        let floatRules = (file.floatRules ?? []).map {
            FloatRule(bundleID: $0.bundleId, titleContains: $0.title.flatMap { $0.isEmpty ? nil : $0 })
        }

        let hotkeys = resolveHotkeys(file.hotkeys, lookup: lookup, language: language, warnings: &warnings)

        var strip = StripSettings()
        let sidebar: ConfigFile.Sidebar?
        switch (file.sidebar, file.strip) {
        case (let s?, _?):
            warnings.append(t("Both sidebar and strip are set; using sidebar", "sidebar 与 strip 同时存在，已使用 sidebar"))
            sidebar = s
        case (nil, let legacy?):
            warnings.append(t("strip was renamed to sidebar; please update the config file", "strip 已改名为 sidebar，请更新配置文件"))
            sidebar = legacy
        case (let s, nil):
            sidebar = s
        }
        if let position = sidebar?.position { strip.position = position }
        if strip.position == .top { strip.thickness = 150 }
        if let size = sidebar?.size { strip.thickness = min(max(size, 96), 480) }
        if let wallpaper = sidebar?.showWallpaper { strip.showsWallpaper = wallpaper }
        if let live = sidebar?.livePreview { strip.livePreview = live }
        if let outer = file.gaps?.outer { strip.gap = min(max(outer, gapRange.lowerBound), gapRange.upperBound) }
        if let inner = file.gaps?.inner { layout.innerGap = min(max(inner, gapRange.lowerBound), gapRange.upperBound) }

        let fps = min(max(file.previewFPS ?? 8, previewRateRange.lowerBound), previewRateRange.upperBound)

        var dim = DimSettings()
        if let enabled = file.dimInactiveWindows { dim.enabled = enabled }
        if let amount = file.dimAmount { dim.amount = min(max(amount, dimRange.lowerBound), dimRange.upperBound) }

        return ConfigLoadResult(
            config: ResolvedConfig(workspaces: definitions, appRules: rules, floatRules: floatRules, hotkeys: hotkeys,
                                   strip: strip, layout: layout, theme: theme, language: language, dim: dim, previewFramesPerSecond: fps),
            warnings: warnings)
    }

    /// Configured bindings replace or unbind ("none") the same combos, and a configured command
    /// releases every default combo bound to it. A configured binding that fails to parse still
    /// takes its combo away from the default, but releases no command.
    private static func resolveHotkeys(_ configured: [String: String]?, lookup: (String) -> WorkspaceID?,
                                       language: Language, warnings: inout [String]) -> [HotkeyBinding] {
        let t = language.text
        var claimed = Set<KeyCombo>()
        var configuredBindings: [HotkeyBinding] = []
        for (comboText, commandText) in (configured ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let combo = KeyCombo(parsing: comboText) else {
                warnings.append(t("Shortcut \"\(comboText)\" is not recognized", "快捷键“\(comboText)”无法识别"))
                continue
            }
            guard claimed.insert(combo).inserted else {
                warnings.append(t("Shortcut \(combo) is bound twice; ignored \"\(commandText)\"",
                                  "快捷键 \(combo) 重复绑定，已忽略“\(commandText)”"))
                continue
            }
            if commandText.trimmingCharacters(in: .whitespaces).lowercased() == "none" { continue }
            switch parseCommand(commandText, lookup: lookup, language: language) {
            case .success(let command):
                configuredBindings.append(HotkeyBinding(combo: combo, command: command))
            case .failure(let error):
                warnings.append(t("Shortcut \(combo): \(error.message)", "快捷键 \(combo)：\(error.message)"))
            }
        }

        let configuredCommands = Set(configuredBindings.map(\.command))
        // Default bindings beyond the configured workspace count are silently dropped.
        let defaults = defaultHotkeys.compactMap { text, commandText -> HotkeyBinding? in
            guard let combo = KeyCombo(parsing: text), !claimed.contains(combo),
                  case .success(let command) = parseCommand(commandText, lookup: lookup, language: language),
                  !configuredCommands.contains(command) else { return nil }
            return HotkeyBinding(combo: combo, command: command)
        }
        return defaults + configuredBindings
    }

    struct CommandError: Error { let message: String }

    static func parseCommand(_ text: String, lookup: (String) -> WorkspaceID?,
                             language: Language) -> Result<Command, CommandError> {
        let t = language.text
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? ""
        let argument = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil

        func target() -> Result<WorkspaceID, CommandError> {
            guard let argument else { return .failure(CommandError(message: t("\"\(verb)\" needs a workspace name or number", "“\(verb)”需要工作区名称或序号"))) }
            guard let id = lookup(argument) else { return .failure(CommandError(message: t("Workspace \"\(argument)\" does not exist", "工作区“\(argument)”不存在"))) }
            return .success(id)
        }

        func direction() -> Result<Direction, CommandError> {
            guard let argument, let d = Direction(rawValue: argument.lowercased()) else {
                return .failure(CommandError(message: t("\"\(verb)\" needs a direction: left, down, up or right",
                                                     "“\(verb)”需要方向 left、down、up 或 right")))
            }
            return .success(d)
        }

        switch verb {
        case "workspace": return target().map(Command.switchTo)
        case "move-window": return target().map(Command.moveWindow)
        case "move-window-follow": return target().map(Command.moveWindowAndFollow)
        case "workspace-next": return .success(.switchNext)
        case "workspace-prev": return .success(.switchPrevious)
        case "workspace-back-and-forth": return .success(.backAndForth)
        case "focus": return direction().map(Command.focus)
        case "swap": return direction().map(Command.swap)
        case "resize":
            guard let argument, let step = ResizeStep(rawValue: argument.lowercased()) else {
                return .failure(CommandError(message: t("\"resize\" needs grow or shrink", "“resize”需要 grow 或 shrink")))
            }
            return .success(.resize(step))
        case "balance": return .success(.balance)
        case "rotate": return .success(.rotate)
        case "toggle-layout": return .success(.toggleLayout)
        case "layout":
            guard let argument, let mode = LayoutMode(rawValue: argument.lowercased()) else {
                return .failure(CommandError(message: t("\"layout\" needs bsp, stack or float", "“layout”需要 bsp、stack 或 float")))
            }
            return .success(.setLayout(mode))
        case "toggle-float": return .success(.toggleFloat)
        default: return .failure(CommandError(message: t("Unknown command \"\(text)\"", "未知命令“\(text)”")))
        }
    }

    /// Example written on first launch.
    public static let sampleConfig = """
    {
      "language": "en",
      "theme": "system",
      "dimInactiveWindows": true,
      "dimAmount": 0.25,
      "layout": { "default": "bsp" },
      "workspaces": [
        { "name": "Code" },
        { "name": "Design", "layout": "float" },
        { "name": "Research" },
        { },
        { }
      ],
      "appRules": [
        { "bundleId": "com.apple.Safari", "workspace": "Research" }
      ],
      "floatRules": [
        { "bundleId": "com.apple.systempreferences" }
      ],
      "gaps": { "outer": 12, "inner": 8 },
      "sidebar": { "position": "left", "size": 212, "showWallpaper": true, "livePreview": true },
      "hotkeys": {},
      "previewFPS": 8
    }

    """
}
