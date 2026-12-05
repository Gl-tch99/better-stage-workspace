import Foundation

/// The settings as the settings window saves them, encoded as JSON. Every field is optional so
/// an unset one takes its default.
public struct StoredSettings: Codable, Sendable {
    public struct WorkspaceEntry: Codable, Sendable {
        public var name: String?
        /// "tiles", "deck" or "free"; falls back to `layout.default`.
        public var layout: String?
        /// "#RRGGBB"; falls back to the palette color of the workspace's position.
        public var color: String?

        public init(name: String? = nil, layout: String? = nil, color: String? = nil) {
            self.name = name
            self.layout = layout
            self.color = color
        }
    }

    public struct AppRule: Codable, Sendable {
        public var bundleId: String
        /// Workspace name, or its 1-based index.
        public var workspace: String
        /// Switch to the workspace when the rule sends a new window to an inactive one.
        public var follow: Bool?

        public init(bundleId: String, workspace: String, follow: Bool? = nil) {
            self.bundleId = bundleId
            self.workspace = workspace
            self.follow = follow
        }
    }

    public struct FloatRuleEntry: Codable, Sendable {
        public var bundleId: String
        /// Case-insensitive substring of the window title.
        public var title: String?

        public init(bundleId: String, title: String? = nil) {
            self.bundleId = bundleId
            self.title = title
        }
    }

    public struct Layout: Codable, Sendable {
        public var defaultMode: String?
        enum CodingKeys: String, CodingKey { case defaultMode = "default" }
        public init() {}
    }

    public struct Gaps: Codable, Sendable {
        public var outer: Double?
        public var inner: Double?
        public init() {}
    }

    public struct Shelf: Codable, Sendable {
        /// Keep the shelf on screen below the menu bar instead of dropping it down on demand.
        public var pinned: Bool?
        public var height: Double?
        public init() {}
    }

    /// "en" or "zh".
    public var language: String?
    /// "system", "dark" or "light".
    public var theme: String?
    /// "classic" or "glass".
    public var style: String?
    /// Dim the windows of apps other than the focused one.
    public var dimInactiveWindows: Bool?
    /// Opacity of the dimming, 0.05–0.8.
    public var dimAmount: Double?
    public var layout: Layout?
    public var workspaces: [WorkspaceEntry]?
    public var appRules: [AppRule]?
    /// nil uses the default system apps; an empty array disables all float rules.
    public var floatRules: [FloatRuleEntry]?
    public var gaps: Gaps?
    public var shelf: Shelf?
    /// "option" (hold ⌥ to see every workspace) or "off".
    public var overviewKey: String?
    /// Holding ⌃⌥ on a deck fans it out. Off unless set.
    public var fanDeckOnHold: Bool?
    /// Seconds ⌥ or ⌃⌥ is held before the overview or the deck fan opens, 0.1–2.
    public var holdDelay: Double?
    /// Combo → command, e.g. `"alt+1": "workspace 1"`. Nothing is bound unless set here.
    public var hotkeys: [String: String]?

    public init() {}
}

// MARK: Reading settings saved by another version

/// Each setting is read on its own: one stored in a shape this version cannot read is dropped,
/// instead of failing the whole read and so resetting every other setting. Settings this version
/// does not know are ignored, and gone once the settings are saved again.
extension StoredSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init()
        language = c.lenient("language")
        theme = c.lenient("theme")
        style = c.lenient("style")
        dimInactiveWindows = c.lenient("dimInactiveWindows")
        dimAmount = c.lenient("dimAmount")
        layout = c.lenient("layout")
        workspaces = c.lenientArray("workspaces")
        appRules = c.lenientArray("appRules")
        floatRules = c.lenientArray("floatRules")
        gaps = c.lenient("gaps")
        shelf = c.lenient("shelf")
        overviewKey = c.lenient("overviewKey")
        fanDeckOnHold = c.lenient("fanDeckOnHold")
        holdDelay = c.lenient("holdDelay")
        hotkeys = c.lenientStrings("hotkeys")
    }
}

extension StoredSettings.WorkspaceEntry {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init(name: c.lenient("name"), layout: c.lenient("layout"), color: c.lenient("color"))
    }
}

extension StoredSettings.AppRule {
    /// Without its app or workspace the rule is skipped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init(bundleId: try c.decode(String.self, forKey: "bundleId"), workspace: try c.decode(String.self, forKey: "workspace"),
                  follow: c.lenient("follow"))
    }
}

extension StoredSettings.FloatRuleEntry {
    /// Without its app the rule is skipped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init(bundleId: try c.decode(String.self, forKey: "bundleId"), title: c.lenient("title"))
    }
}

extension StoredSettings.Layout {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init()
        defaultMode = c.lenient("default")
    }
}

extension StoredSettings.Gaps {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init()
        outer = c.lenient("outer")
        inner = c.lenient("inner")
    }
}

extension StoredSettings.Shelf {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self)
        self.init()
        pinned = c.lenient("pinned")
        height = c.lenient("height")
    }
}

/// A stored setting's name.
struct SettingKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(stringLiteral value: String) { stringValue = value }
}

extension KeyedDecodingContainer where Key == SettingKey {
    /// The value, or nil when it is missing or cannot be read.
    func lenient<T: Decodable>(_ key: SettingKey) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// The elements that can be read; the others are skipped.
    func lenientArray<T: Decodable>(_ key: SettingKey) -> [T]? {
        guard var array = try? nestedUnkeyedContainer(forKey: key) else { return nil }
        var elements: [T] = []
        while !array.isAtEnd {
            if let element = try? array.decode(T.self) {
                elements.append(element)
            } else if (try? array.decode(Skipped.self)) == nil {
                break
            }
        }
        return elements
    }

    /// The entries whose value is text; the others are skipped.
    func lenientStrings(_ key: SettingKey) -> [String: String]? {
        guard let entries = try? nestedContainer(keyedBy: SettingKey.self, forKey: key) else { return nil }
        var result: [String: String] = [:]
        for entry in entries.allKeys {
            if let value: String = entries.lenient(entry) { result[entry.stringValue] = value }
        }
        return result
    }
}

/// Reads any element, to step over one that could not be read.
private struct Skipped: Decodable {
    init(from decoder: Decoder) {}
}

extension Optional {
    /// The wrapped value, or `make()` to change and store, e.g. `settings.shelf[orNew: .init()].pinned = true`.
    public subscript(orNew make: @autoclosure () -> Wrapped) -> Wrapped {
        get { self ?? make() }
        set { self = newValue }
    }
}

public struct WorkspaceDefinition: Equatable, Sendable {
    public let id: WorkspaceID
    public let index: Int
    public let name: String?
    /// Explicit layout; nil uses the global default.
    public let layout: LayoutMode?
    public let color: StageColor
    public var label: String { name ?? String(index) }

    public init(id: WorkspaceID, index: Int, name: String?, layout: LayoutMode?, color: StageColor? = nil) {
        self.id = id
        self.index = index
        self.name = name
        self.layout = layout
        self.color = color ?? .default(forIndex: index)
    }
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
    /// Space between neighbouring tiled windows. The outer gap lives in `StageSettings.gap`.
    public var innerGap: Double

    public init(defaultMode: LayoutMode = .bsp, innerGap: Double = 8) {
        self.defaultMode = defaultMode
        self.innerGap = innerGap
    }
}

/// Appearance of the shelf, overview and menus.
public enum Theme: String, Sendable, CaseIterable {
    case system, dark, light
}

/// Visual material style of the stage surfaces.
public enum InterfaceStyle: String, Sendable, CaseIterable {
    case classic, glass
}

public struct DimSettings: Equatable, Sendable {
    public var enabled: Bool
    public var amount: Double

    public init(enabled: Bool = false, amount: Double = 0.18) {
        self.enabled = enabled
        self.amount = amount
    }
}

public struct HotkeyBinding: Hashable, Sendable {
    public let combo: KeyCombo
    public let command: Command

    public init(combo: KeyCombo, command: Command) {
        self.combo = combo
        self.command = command
    }
}

public struct ResolvedConfig: Equatable, Sendable {
    public var workspaces: [WorkspaceDefinition]
    public var appRules: [String: AppRoute]
    public var floatRules: [FloatRule]
    public var hotkeys: [HotkeyBinding]
    public var stage: StageSettings
    public var layout: LayoutSettings
    public var theme: Theme
    public var style: InterfaceStyle
    public var language: Language
    public var dim: DimSettings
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
    public static let gapRange = 0.0...64.0
    public static let dimRange = 0.05...0.8
    public static let shelfHeightRange = 76.0...220.0
    public static let holdDelayRange = 0.1...2.0

    public static func resolve(data: Data) throws -> ConfigLoadResult {
        let file = try JSONDecoder().decode(StoredSettings.self, from: data)
        return resolve(file)
    }

    public static func resolve(_ file: StoredSettings) -> ConfigLoadResult {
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
            if let mode = LayoutMode(configName: text) { return mode }
            warnings.append(t("\(context.en) \"\(text)\" is invalid; expected tiles, deck or free",
                              "\(context.zh)“\(text)”无效，可选 tiles、deck、free"))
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

        var style = InterfaceStyle.classic
        if let text = file.style {
            if let parsed = InterfaceStyle(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) {
                style = parsed
            } else {
                warnings.append(t("Interface style \"\(text)\" is invalid; expected classic or glass. Using classic",
                                  "界面风格“\(text)”无效，可选 classic、glass，已使用经典风格"))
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
            var color: StageColor?
            if let text = entry.color {
                color = StageColor(hex: text)
                if color == nil {
                    warnings.append(t("Color \"\(text)\" of workspace \(index) is invalid; expected #RRGGBB",
                                      "第 \(index) 个工作区的颜色“\(text)”无效，格式应为 #RRGGBB"))
                }
            }
            definitions.append(WorkspaceDefinition(
                id: WorkspaceID(index), index: index, name: name,
                layout: layoutMode(entry.layout, context: ("Layout of workspace \(index)", "第 \(index) 个工作区的布局")),
                color: color))
        }

        let lookup = { workspace($0, in: definitions) }

        var rules: [String: AppRoute] = [:]
        for rule in file.appRules ?? [] {
            if let target = lookup(rule.workspace) {
                rules[rule.bundleId] = AppRoute(workspace: target, follow: rule.follow ?? false)
            } else {
                warnings.append(t("App rule \(rule.bundleId): workspace \"\(rule.workspace)\" does not exist; ignored",
                                  "应用规则 \(rule.bundleId)：工作区“\(rule.workspace)”不存在，已忽略"))
            }
        }
        let floatRules = (file.floatRules ?? [
            .init(bundleId: "com.apple.systempreferences"),
            .init(bundleId: "com.apple.finder"),
            .init(bundleId: "com.apple.calculator"),
            .init(bundleId: "com.apple.ActivityMonitor"),
        ]).map {
            FloatRule(bundleID: $0.bundleId, titleContains: $0.title.flatMap { $0.isEmpty ? nil : $0 })
        }

        let hotkeys = resolveHotkeys(file.hotkeys, lookup: lookup, language: language, warnings: &warnings)

        var stage = StageSettings()
        if let pinned = file.shelf?.pinned { stage.shelfPinned = pinned }
        if let height = file.shelf?.height { stage.shelfHeight = min(max(height, shelfHeightRange.lowerBound), shelfHeightRange.upperBound) }
        if let text = file.overviewKey {
            if let key = OverviewKey(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) {
                stage.overviewKey = key
            } else {
                warnings.append(t("Overview key \"\(text)\" is invalid; expected option or off",
                                  "总览键“\(text)”无效，可选 option、off"))
            }
        }
        if let fan = file.fanDeckOnHold { stage.fanDeckOnHold = fan }
        if let delay = file.holdDelay { stage.holdDelay = min(max(delay, holdDelayRange.lowerBound), holdDelayRange.upperBound) }
        if let outer = file.gaps?.outer { stage.gap = min(max(outer, gapRange.lowerBound), gapRange.upperBound) }
        if let inner = file.gaps?.inner { layout.innerGap = min(max(inner, gapRange.lowerBound), gapRange.upperBound) }

        var dim = DimSettings()
        if let enabled = file.dimInactiveWindows { dim.enabled = enabled }
        if let amount = file.dimAmount { dim.amount = min(max(amount, dimRange.lowerBound), dimRange.upperBound) }

        return ConfigLoadResult(
            config: ResolvedConfig(workspaces: definitions, appRules: rules, floatRules: floatRules, hotkeys: hotkeys,
                                   stage: stage, layout: layout, theme: theme, style: style, language: language, dim: dim),
            warnings: warnings)
    }

    /// A workspace by name or 1-based number.
    static func workspace(_ reference: String, in definitions: [WorkspaceDefinition]) -> WorkspaceID? {
        let ref = reference.trimmingCharacters(in: .whitespaces)
        if let named = definitions.first(where: { $0.name == ref }) { return named.id }
        if let n = Int(ref), definitions.indices.contains(n - 1) { return definitions[n - 1].id }
        return nil
    }

    /// The stored bindings; there are no others.
    private static func resolveHotkeys(_ stored: [String: String]?, lookup: (String) -> WorkspaceID?,
                                       language: Language, warnings: inout [String]) -> [HotkeyBinding] {
        let t = language.text
        var claimed = Set<KeyCombo>()
        var bindings: [HotkeyBinding] = []
        for (comboText, commandText) in (stored ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let combo = KeyCombo(parsing: comboText) else {
                warnings.append(t("Shortcut \"\(comboText)\" is not recognized", "快捷键“\(comboText)”无法识别"))
                continue
            }
            guard claimed.insert(combo).inserted else {
                warnings.append(t("Shortcut \(combo) is bound twice; ignored \"\(commandText)\"",
                                  "快捷键 \(combo) 重复绑定，已忽略“\(commandText)”"))
                continue
            }
            switch parseCommand(commandText, lookup: lookup, language: language) {
            case .success(let command):
                bindings.append(HotkeyBinding(combo: combo, command: command))
            case .failure(let error):
                warnings.append(t("Shortcut \(combo): \(error.message)", "快捷键 \(combo)：\(error.message)"))
            }
        }
        return bindings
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
        case "deck-app-next": return .success(.nextDeckApp)
        case "deck-app-prev": return .success(.previousDeckApp)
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
            guard let argument, let mode = LayoutMode(configName: argument) else {
                return .failure(CommandError(message: t("\"layout\" needs tiles, deck or free", "“layout”需要 tiles、deck 或 free")))
            }
            return .success(.setLayout(mode))
        case "toggle-float": return .success(.toggleFloat)
        default: return .failure(CommandError(message: t("Unknown command \"\(text)\"", "未知命令“\(text)”")))
        }
    }

    // MARK: Writing shortcuts

    /// The command as stored in `hotkeys`, with workspaces by number; nil for an unknown workspace.
    public static func text(for command: Command, workspaces: [WorkspaceDefinition]) -> String? {
        func number(_ id: WorkspaceID) -> String? { workspaces.first { $0.id == id }.map { String($0.index) } }
        switch command {
        case .switchTo(let id): return number(id).map { "workspace \($0)" }
        case .moveWindow(let id): return number(id).map { "move-window \($0)" }
        case .moveWindowAndFollow(let id): return number(id).map { "move-window-follow \($0)" }
        case .switchNext: return "workspace-next"
        case .switchPrevious: return "workspace-prev"
        case .backAndForth: return "workspace-back-and-forth"
        case .nextDeckApp: return "deck-app-next"
        case .previousDeckApp: return "deck-app-prev"
        case .focus(let d): return "focus \(d.rawValue)"
        case .swap(let d): return "swap \(d.rawValue)"
        case .resize(let step): return "resize \(step.rawValue)"
        case .balance: return "balance"
        case .rotate: return "rotate"
        case .toggleLayout: return "toggle-layout"
        case .setLayout(let mode): return "layout \(mode.configName)"
        case .toggleFloat: return "toggle-float"
        }
    }

    /// The `hotkeys` entries for exactly `bindings`.
    public static func hotkeyEntries(for bindings: [HotkeyBinding], workspaces: [WorkspaceDefinition]) -> [String: String] {
        var entries: [String: String] = [:]
        for binding in bindings {
            if let text = text(for: binding.command, workspaces: workspaces) { entries[binding.combo.storageText] = text }
        }
        return entries
    }

    /// `hotkeys` entries for the first `count` of `workspaces`, e.g. after the last ones were
    /// removed: commands name workspaces by number so renaming keeps them, and commands for a
    /// removed workspace are dropped. Entries that do not parse are kept as they are.
    public static func hotkeyEntries(_ entries: [String: String], from workspaces: [WorkspaceDefinition],
                                     keeping count: Int) -> [String: String] {
        let kept = Set(workspaces.filter { $0.index <= count }.map(\.id))
        var result: [String: String] = [:]
        for (combo, text) in entries {
            guard case .success(let command) = parseCommand(text, lookup: { workspace($0, in: workspaces) }, language: .en) else {
                result[combo] = text
                continue
            }
            if let target = command.workspace, !kept.contains(target) { continue }
            result[combo] = self.text(for: command, workspaces: workspaces) ?? text
        }
        return result
    }
}

extension Command {
    /// The workspace the command goes to or sends a window to.
    public var workspace: WorkspaceID? {
        switch self {
        case .switchTo(let id), .moveWindow(let id), .moveWindowAndFollow(let id): id
        default: nil
        }
    }
}
