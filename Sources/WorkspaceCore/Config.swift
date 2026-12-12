import Foundation

public struct StoredSettings: Codable, Sendable {
    public struct WorkspaceEntry: Codable, Sendable {
        public var name: String?, layout: String?, color: String?
        public init(name: String? = nil, layout: String? = nil, color: String? = nil) { self.name = name; self.layout = layout; self.color = color }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: SettingKey.self)
            self.init(name: c.lenient("name"), layout: c.lenient("layout"), color: c.lenient("color"))
        }
    }
    public struct AppRule: Codable, Sendable {
        public var bundleId: String, workspace: String, follow: Bool?
        public init(bundleId: String, workspace: String, follow: Bool? = nil) { self.bundleId = bundleId; self.workspace = workspace; self.follow = follow }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: SettingKey.self)
            self.init(bundleId: try c.decode(String.self, forKey: "bundleId"), workspace: try c.decode(String.self, forKey: "workspace"), follow: c.lenient("follow"))
        }
    }
    public struct FloatRuleEntry: Codable, Sendable {
        public var bundleId: String, title: String?
        public init(bundleId: String, title: String? = nil) { self.bundleId = bundleId; self.title = title }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: SettingKey.self)
            self.init(bundleId: try c.decode(String.self, forKey: "bundleId"), title: c.lenient("title"))
        }
    }
    public struct Layout: Codable, Sendable {
        public var defaultMode: String?
        enum CodingKeys: String, CodingKey { case defaultMode = "default" }
        public init() {}
        public init(from decoder: Decoder) throws { self.init(); defaultMode = try decoder.container(keyedBy: SettingKey.self).lenient("default") }
    }
    public struct Gaps: Codable, Sendable {
        public var outer: Double?, inner: Double?
        public init() {}
        public init(from decoder: Decoder) throws { self.init(); let c = try decoder.container(keyedBy: SettingKey.self); outer = c.lenient("outer"); inner = c.lenient("inner") }
    }
    public struct Shelf: Codable, Sendable {
        public var pinned: Bool?, height: Double?, style: String?
        public init() {}
        public init(from decoder: Decoder) throws { self.init(); let c = try decoder.container(keyedBy: SettingKey.self); pinned = c.lenient("pinned"); height = c.lenient("height"); style = c.lenient("style") }
    }
    public struct Container: Codable, Sendable {
        public var style: String?, opacity: Double?, blur: Double?
        public init(style: String? = nil, opacity: Double? = nil, blur: Double? = nil) { self.style = style; self.opacity = opacity; self.blur = blur }
        public init(from decoder: Decoder) throws {
            self.init(); let c = try decoder.container(keyedBy: SettingKey.self)
            style = c.lenient("style"); opacity = c.lenient("opacity"); blur = c.lenient("blur")
        }
    }

    public var language: String?, theme: String?, style: String?, dimInactiveWindows: Bool?, dimAmount: Double?
    public var layout: Layout?, workspaces: [WorkspaceEntry]?, appRules: [AppRule]?, floatRules: [FloatRuleEntry]?
    public var gaps: Gaps?, shelf: Shelf?, container: Container?, overviewKey: String?, fanDeckOnHold: Bool?, holdDelay: Double?, hotkeys: [String: String]?
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingKey.self); self.init()
        language = c.lenient("language"); theme = c.lenient("theme"); style = c.lenient("style")
        dimInactiveWindows = c.lenient("dimInactiveWindows"); dimAmount = c.lenient("dimAmount")
        layout = c.lenient("layout"); workspaces = c.lenientArray("workspaces"); appRules = c.lenientArray("appRules")
        floatRules = c.lenientArray("floatRules"); gaps = c.lenient("gaps"); shelf = c.lenient("shelf"); container = c.lenient("container")
        overviewKey = c.lenient("overviewKey"); fanDeckOnHold = c.lenient("fanDeckOnHold"); holdDelay = c.lenient("holdDelay")
        hotkeys = c.lenientStrings("hotkeys")
    }
}

struct SettingKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String; var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { nil }
    init(stringLiteral value: String) { stringValue = value }
}
extension KeyedDecodingContainer where Key == SettingKey {
    func lenient<T: Decodable>(_ key: SettingKey) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
    func lenientArray<T: Decodable>(_ key: SettingKey) -> [T]? {
        guard var arr = try? nestedUnkeyedContainer(forKey: key) else { return nil }; var elts: [T] = []
        while !arr.isAtEnd { if let e = try? arr.decode(T.self) { elts.append(e) } else if (try? arr.decode(Skipped.self)) == nil { break } }
        return elts
    }
    func lenientStrings(_ key: SettingKey) -> [String: String]? {
        guard let entries = try? nestedContainer(keyedBy: SettingKey.self, forKey: key) else { return nil }; var res: [String: String] = [:]
        for k in entries.allKeys { if let v: String = entries.lenient(k) { res[k.stringValue] = v } }; return res
    }
}
private struct Skipped: Decodable { init(from decoder: Decoder) {} }
extension Optional { public subscript(orNew make: @autoclosure () -> Wrapped) -> Wrapped { get { self ?? make() } set { self = newValue } } }

public struct WorkspaceDefinition: Equatable, Sendable {
    public let id: WorkspaceID, index: Int, name: String?, layout: LayoutMode?, color: StageColor
    public var label: String { name ?? String(index) }
    public init(id: WorkspaceID, index: Int, name: String?, layout: LayoutMode?, color: StageColor? = nil) {
        self.id = id; self.index = index; self.name = name; self.layout = layout; self.color = color ?? .default(forIndex: index)
    }
}
public struct AppRoute: Equatable, Sendable { public var workspace: WorkspaceID, follow: Bool; public init(workspace: WorkspaceID, follow: Bool) { self.workspace = workspace; self.follow = follow } }
public struct FloatRule: Equatable, Sendable {
    public var bundleID: String, titleContains: String?
    public init(bundleID: String, titleContains: String?) { self.bundleID = bundleID; self.titleContains = titleContains }
    public func matches(bundleID: String?, title: String?) -> Bool {
        bundleID == self.bundleID && (titleContains.map { title?.localizedCaseInsensitiveContains($0) ?? false } ?? true)
    }
}
public struct LayoutSettings: Equatable, Sendable { public var defaultMode: LayoutMode, innerGap: Double; public init(defaultMode: LayoutMode = .bsp, innerGap: Double = 8) { self.defaultMode = defaultMode; self.innerGap = innerGap } }
public enum Theme: String, Sendable, CaseIterable { case system, dark, light }
public enum InterfaceStyle: String, Sendable, CaseIterable { case classic, glass }
public enum ContainerStyle: String, Sendable, CaseIterable {
    case glass, regular

    public init?(configValue: String) {
        switch configValue {
        case "glass": self = .glass
        case "regular", "classic": self = .regular
        default: return nil
        }
    }
}
public struct ContainerSettings: Equatable, Sendable {
    public var style: ContainerStyle, opacity: Double, blur: Double
    public init(style: ContainerStyle = .glass, opacity: Double = 0.16, blur: Double = 1.0) {
        self.style = style; self.opacity = opacity; self.blur = blur
    }
    public var isTransparent: Bool { opacity <= 0.001 && blur <= 0.001 }
    public var isOpaque: Bool { !isTransparent && opacity >= 0.999 }
    public var clamped: ContainerSettings {
        ContainerSettings(
            style: style,
            opacity: opacity.isFinite ? opacity.clamped(to: ConfigLoader.containerOpacityRange) : 0.16,
            blur: blur.isFinite ? blur.clamped(to: ConfigLoader.containerBlurRange) : 1.0
        )
    }
}
public struct DimSettings: Equatable, Sendable { public var enabled: Bool, amount: Double; public init(enabled: Bool = false, amount: Double = 0.18) { self.enabled = enabled; self.amount = amount } }
public struct HotkeyBinding: Hashable, Sendable { public let combo: KeyCombo, command: Command; public init(combo: KeyCombo, command: Command) { self.combo = combo; self.command = command } }
public struct ResolvedConfig: Equatable, Sendable {
    public var workspaces: [WorkspaceDefinition], appRules: [String: AppRoute], floatRules: [FloatRule], hotkeys: [HotkeyBinding]
    public var stage: StageSettings, layout: LayoutSettings, theme: Theme, style: InterfaceStyle, container: ContainerSettings, language: Language, dim: DimSettings
}
public struct ConfigLoadResult: Sendable { public let config: ResolvedConfig, warnings: [String]; public init(config: ResolvedConfig, warnings: [String]) { self.config = config; self.warnings = warnings } }

public enum ConfigLoader {
    public static let defaultWorkspaceCount = 5, gapRange = 0.0...64.0, dimRange = 0.05...0.8, shelfHeightRange = 76.0...220.0, holdDelayRange = 0.1...2.0
    public static let containerOpacityRange = 0.0...1.0, containerBlurRange = 0.0...1.0
    public static func resolve(data: Data) throws -> ConfigLoadResult { resolve(try JSONDecoder().decode(StoredSettings.self, from: data)) }

    public static func resolve(_ file: StoredSettings) -> ConfigLoadResult {
        var warnings: [String] = []
        func parse<T>(_ text: String?, _ decode: (String) -> T?, _ warn: (String) -> String) -> T? {
            guard let text else { return nil }
            if let v = decode(text.trimmingCharacters(in: .whitespaces).lowercased()) { return v }; warnings.append(warn(text)); return nil
        }
        let language = parse(file.language, Language.init(rawValue:)) { "Language \"\($0)\" is invalid; expected en or zh. Using English" } ?? .en
        let t = language.text
        func layoutMode(_ text: String?, _ ctx: (String, String)) -> LayoutMode? {
            parse(text, LayoutMode.init(configName:)) { t("\(ctx.0) \"\($0)\" is invalid; expected tiles, deck or free", "\(ctx.1)“\($0)”无效，可选 tiles、deck、free") }
        }
        var layout = LayoutSettings(); if let m = layoutMode(file.layout?.defaultMode, ("Default layout", "默认布局")) { layout.defaultMode = m }
        let theme = parse(file.theme, Theme.init(rawValue:)) { t("Theme \"\($0)\" is invalid; expected system, dark or light. Following the system", "外观“\($0)”无效，可选 system、dark、light，已跟随系统") } ?? .system
        let style = parse(file.style, InterfaceStyle.init(rawValue:)) { t("Interface style \"\($0)\" is invalid; expected classic or glass. Using classic", "界面风格“\($0)”无效，可选 classic、glass，已使用经典风格") } ?? .classic

        let entries = file.workspaces ?? Array(repeating: .init(), count: defaultWorkspaceCount)
        var defs: [WorkspaceDefinition] = [], usedNames = Set<String>()
        let list = entries.isEmpty ? [.init()] : entries
        for (offset, entry) in list.enumerated() {
            let index = offset + 1; var name = entry.name?.trimmingCharacters(in: .whitespaces); if name?.isEmpty == true { name = nil }
            if let n = name {
                if !usedNames.insert(n).inserted {
                    warnings.append(t("Workspace name \"\(n)\" is used twice; workspace \(index) uses its number", "工作区名称“\(n)”重复，第 \(index) 个工作区改用序号")); name = nil
                } else if let num = Int(n), (1...list.count).contains(num), num != index {
                    usedNames.remove(n)
                    warnings.append(t("Workspace name \"\(n)\" clashes with the number of workspace \(num); workspace \(index) uses its number",
                                      "工作区名称“\(n)”与第 \(num) 个工作区的序号冲突，第 \(index) 个工作区改用序号")); name = nil
                }
            }
            let color = entry.color.flatMap { txt -> StageColor? in
                let c = StageColor(hex: txt); if c == nil { warnings.append(t("Color \"\(txt)\" of workspace \(index) is invalid; expected #RRGGBB", "第 \(index) 个工作区的颜色“\(txt)”无效，格式应为 #RRGGBB")) }; return c
            }
            defs.append(WorkspaceDefinition(id: WorkspaceID(index), index: index, name: name, layout: layoutMode(entry.layout, ("Layout of workspace \(index)", "第 \(index) 个工作区的布局")), color: color))
        }
        let lookup = { workspace($0, in: defs) }; var rules: [String: AppRoute] = [:]
        for r in file.appRules ?? [] {
            if let target = lookup(r.workspace) { rules[r.bundleId] = AppRoute(workspace: target, follow: r.follow ?? false) }
            else { warnings.append(t("App rule \(r.bundleId): workspace \"\(r.workspace)\" does not exist; ignored", "应用规则 \(r.bundleId)：工作区“\(r.workspace)”不存在，已忽略")) }
        }
        let floatRules = (file.floatRules ?? [.init(bundleId: "com.apple.systempreferences"), .init(bundleId: "com.apple.finder"),
                                              .init(bundleId: "com.apple.calculator"), .init(bundleId: "com.apple.ActivityMonitor")])
            .map { FloatRule(bundleID: $0.bundleId, titleContains: $0.title.flatMap { $0.isEmpty ? nil : $0 }) }
        let hotkeys = resolveHotkeys(file.hotkeys, lookup: lookup, language: language, warnings: &warnings)
        let clamp = { (v: Double?, r: ClosedRange<Double>, d: Double) in (v.flatMap { $0.isFinite ? $0.clamped(to: r) : nil }) ?? d }
        var stage = StageSettings(); if let p = file.shelf?.pinned { stage.shelfPinned = p }
        stage.shelfHeight = clamp(file.shelf?.height, shelfHeightRange, stage.shelfHeight)
        if let st = parse(file.shelf?.style, ShelfStyle.init(rawValue:), { t("Shelf style \"\($0)\" is invalid; expected cards or compact. Using cards", "预览架样式“\($0)”无效，可选 cards、compact，已使用卡片样式") }) { stage.shelfStyle = st }
        if let k = parse(file.overviewKey, OverviewKey.init(rawValue:), { t("Overview key \"\($0)\" is invalid; expected option or off", "总览键“\($0)”无效，可选 option、off") }) { stage.overviewKey = k }
        if let f = file.fanDeckOnHold { stage.fanDeckOnHold = f }
        stage.holdDelay = clamp(file.holdDelay, holdDelayRange, stage.holdDelay); stage.gap = clamp(file.gaps?.outer, gapRange, stage.gap)
        layout.innerGap = clamp(file.gaps?.inner, gapRange, layout.innerGap)
        var dim = DimSettings(); if let e = file.dimInactiveWindows { dim.enabled = e }; dim.amount = clamp(file.dimAmount, dimRange, dim.amount)
        let containerStyle = parse(file.container?.style, ContainerStyle.init(configValue:)) { t("Container style \"\($0)\" is invalid; expected glass or regular. Using glass", "容器效果“\($0)”无效，可选 glass、regular，已使用通透玻璃") } ?? .glass
        let container = ContainerSettings(
            style: containerStyle,
            opacity: clamp(file.container?.opacity, containerOpacityRange, 0.16),
            blur: clamp(file.container?.blur, containerBlurRange, 1.0)
        )
        return ConfigLoadResult(config: ResolvedConfig(workspaces: defs, appRules: rules, floatRules: floatRules, hotkeys: hotkeys,
                                                       stage: stage, layout: layout, theme: theme, style: style, container: container, language: language, dim: dim), warnings: warnings)
    }

    static func workspace(_ ref: String, in defs: [WorkspaceDefinition]) -> WorkspaceID? {
        let s = ref.trimmingCharacters(in: .whitespaces)
        return defs.first { $0.name == s }?.id ?? Int(s).flatMap { defs.indices.contains($0 - 1) ? defs[$0 - 1].id : nil }
    }

    private static func resolveHotkeys(_ stored: [String: String]?, lookup: (String) -> WorkspaceID?, language: Language, warnings: inout [String]) -> [HotkeyBinding] {
        let t = language.text; var claimed = Set<KeyCombo>(), bindings: [HotkeyBinding] = []
        for (comboText, cmdText) in (stored ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let combo = KeyCombo(parsing: comboText) else { warnings.append(t("Shortcut \"\(comboText)\" is not recognized", "快捷键“\(comboText)”无法识别")); continue }
            guard claimed.insert(combo).inserted else { warnings.append(t("Shortcut \(combo) is bound twice; ignored \"\(cmdText)\"", "快捷键 \(combo) 重复绑定，已忽略“\(cmdText)”")); continue }
            switch parseCommand(cmdText, lookup: lookup, language: language) {
            case .success(let cmd): bindings.append(HotkeyBinding(combo: combo, command: cmd))
            case .failure(let err): warnings.append(t("Shortcut \(combo): \(err.message)", "快捷键 \(combo)：\(err.message)"))
            }
        }
        return bindings
    }

    struct CommandError: Error { let message: String }
    static func parseCommand(_ text: String, lookup: (String) -> WorkspaceID?, language: Language) -> Result<Command, CommandError> {
        let t = language.text, parts = text.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? "", arg = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil
        func fail(_ en: String, _ zh: String) -> CommandError { CommandError(message: t(en, zh)) }
        func target() -> Result<WorkspaceID, CommandError> {
            guard let arg else { return .failure(fail("\"\(verb)\" needs a workspace name or number", "“\(verb)”需要工作区名称或序号")) }
            return lookup(arg).map(Result.success) ?? .failure(fail("Workspace \"\(arg)\" does not exist", "工作区“\(arg)”不存在"))
        }
        func dir() -> Result<Direction, CommandError> {
            guard let arg, let d = Direction(rawValue: arg.lowercased()) else { return .failure(fail("\"\(verb)\" needs a direction: left, down, up or right", "“\(verb)”需要方向 left、down、up 或 right")) }
            return .success(d)
        }
        switch verb {
        case "workspace": return target().map(Command.switchTo)
        case "move-window": return target().map(Command.moveWindow)
        case "move-window-follow": return target().map(Command.moveWindowAndFollow)
        case "workspace-next": return .success(.switchNext); case "workspace-prev": return .success(.switchPrevious)
        case "workspace-back-and-forth": return .success(.backAndForth); case "deck-app-next": return .success(.nextDeckApp)
        case "deck-app-prev": return .success(.previousDeckApp); case "focus": return dir().map(Command.focus)
        case "swap": return dir().map(Command.swap)
        case "resize": guard let arg, let s = ResizeStep(rawValue: arg.lowercased()) else { return .failure(fail("\"resize\" needs grow or shrink", "“resize”需要 grow 或 shrink")) }; return .success(.resize(s))
        case "balance": return .success(.balance); case "rotate": return .success(.rotate); case "toggle-layout": return .success(.toggleLayout)
        case "layout": guard let arg, let m = LayoutMode(configName: arg) else { return .failure(fail("\"layout\" needs tiles, deck or free", "“layout”需要 tiles、deck 或 free")) }; return .success(.setLayout(m))
        case "toggle-float": return .success(.toggleFloat)
        default: return .failure(fail("Unknown command \"\(text)\"", "未知命令“\(text)”"))
        }
    }

    public static func text(for command: Command, workspaces: [WorkspaceDefinition]) -> String? {
        func num(_ id: WorkspaceID) -> String? { workspaces.first { $0.id == id }.map { String($0.index) } }
        switch command {
        case .switchTo(let id): return num(id).map { "workspace \($0)" }
        case .moveWindow(let id): return num(id).map { "move-window \($0)" }
        case .moveWindowAndFollow(let id): return num(id).map { "move-window-follow \($0)" }
        case .switchNext: return "workspace-next"; case .switchPrevious: return "workspace-prev"; case .backAndForth: return "workspace-back-and-forth"
        case .nextDeckApp: return "deck-app-next"; case .previousDeckApp: return "deck-app-prev"
        case .focus(let d): return "focus \(d.rawValue)"; case .swap(let d): return "swap \(d.rawValue)"; case .resize(let s): return "resize \(s.rawValue)"
        case .balance: return "balance"; case .rotate: return "rotate"; case .toggleLayout: return "toggle-layout"
        case .setLayout(let m): return "layout \(m.configName)"; case .toggleFloat: return "toggle-float"
        }
    }

    public static func hotkeyEntries(for bindings: [HotkeyBinding], workspaces: [WorkspaceDefinition]) -> [String: String] {
        Dictionary(bindings.compactMap { b in text(for: b.command, workspaces: workspaces).map { (b.combo.storageText, $0) } }, uniquingKeysWith: { _, new in new })
    }

    public static func hotkeyEntries(_ entries: [String: String], from workspaces: [WorkspaceDefinition], keeping count: Int) -> [String: String] {
        let kept = Set(workspaces.filter { $0.index <= count }.map(\.id)); var result: [String: String] = [:]
        for (combo, txt) in entries {
            guard case .success(let cmd) = parseCommand(txt, lookup: { workspace($0, in: workspaces) }, language: .en) else { result[combo] = txt; continue }
            if let t = cmd.workspace, !kept.contains(t) { continue }
            result[combo] = text(for: cmd, workspaces: workspaces) ?? txt
        }
        return result
    }
}
extension Command {
    public var workspace: WorkspaceID? { switch self { case .switchTo(let id), .moveWindow(let id), .moveWindowAndFollow(let id): id; default: nil } }
}
