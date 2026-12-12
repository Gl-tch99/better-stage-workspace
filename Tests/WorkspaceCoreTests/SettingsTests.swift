import Foundation
import Testing
@testable import WorkspaceCore

private func resolve(_ settings: StoredSettings) -> ConfigLoadResult {
    ConfigLoader.resolve(settings)
}

private func bindings(_ config: ResolvedConfig) -> Set<HotkeyBinding> {
    Set(config.hotkeys)
}

private func resolving(overrides: [String: String], workspaces: Int = 5) -> ResolvedConfig {
    var settings = StoredSettings()
    settings.workspaces = Array(repeating: .init(), count: workspaces)
    settings.hotkeys = overrides
    return resolve(settings).config
}

private let ctrlAlt: Set<KeyModifier> = [.control, .option]

@Suite("Stored settings")
struct StoredSettingsTests {
    @Test func systemAppsFloatByDefault() throws {
        let expected = ["com.apple.systempreferences", "com.apple.finder", "com.apple.calculator", "com.apple.ActivityMonitor"]
        for settings in [StoredSettings(), try JSONDecoder().decode(StoredSettings.self, from: Data("{}".utf8))] {
            let rules = resolve(settings).config.floatRules
            #expect(rules.map(\.bundleID) == expected)
            #expect(rules.allSatisfy { $0.titleContains == nil })
        }
    }

    @Test func removingADefaultFloatRuleSurvivesEncoding() throws {
        var settings = StoredSettings()
        settings.floatRules = resolve(settings).config.floatRules
            .filter { $0.bundleID != "com.apple.finder" }
            .map { .init(bundleId: $0.bundleID, title: $0.titleContains) }

        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        #expect(resolve(decoded).config.floatRules.map(\.bundleID)
            == ["com.apple.systempreferences", "com.apple.calculator", "com.apple.ActivityMonitor"])
    }

    @Test func removingAllFloatRulesSurvivesEncoding() throws {
        var settings = StoredSettings()
        settings.floatRules = []

        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        #expect(resolve(decoded).config.floatRules.isEmpty)
    }

    @Test func editsSurviveEncoding() throws {
        var settings = StoredSettings()
        settings.style = "glass"
        settings.shelf[orNew: .init()].pinned = true
        settings.shelf[orNew: .init()].height = 200
        settings.gaps[orNew: .init()].inner = 4
        settings.layout[orNew: .init()].defaultMode = "deck"
        settings.workspaces = [.init(name: "Code", layout: "free", color: "#FF0000"), .init()]
        settings.appRules = [.init(bundleId: "com.apple.Safari", workspace: "2", follow: true)]
        settings.floatRules = [.init(bundleId: "com.tinyspeck.slackmacgap", title: "Huddle")]

        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        let result = resolve(decoded)
        #expect(result.warnings.isEmpty)
        let config = result.config
        #expect(config.style == .glass)
        #expect(config.stage.shelfPinned && config.stage.shelfHeight == 200)
        #expect(config.layout.innerGap == 4 && config.layout.defaultMode == .stack)
        #expect(config.workspaces.map(\.label) == ["Code", "2"])
        #expect(config.workspaces[0].layout == .float && config.workspaces[0].color == StageColor(hex: "#FF0000"))
        #expect(config.appRules["com.apple.Safari"] == AppRoute(workspace: WorkspaceID(2), follow: true))
        #expect(config.floatRules == [FloatRule(bundleID: "com.tinyspeck.slackmacgap", titleContains: "Huddle")])
    }

    @Test func shelfStylePersistsCompactAndWarnsOnInvalidValue() throws {
        var settings = StoredSettings()
        settings.shelf[orNew: .init()].style = "compact"
        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        let result = resolve(decoded)
        #expect(result.warnings.isEmpty)
        #expect(result.config.stage.shelfStyle == .compact)

        var invalid = StoredSettings()
        invalid.shelf[orNew: .init()].style = "strip"
        let badResult = resolve(invalid)
        #expect(badResult.warnings.count == 1)
        #expect(badResult.config.stage.shelfStyle == .cards)
    }
}

@Suite("Settings across versions")
struct SettingsAcrossVersionsTests {
    /// A setting stored in a shape this version cannot read is dropped on its own; the others stay.
    @Test func anUnreadableSettingLeavesTheOthers() throws {
        let stored = #"""
        {
          "theme": "dark",
          "style": 42,
          "previewFPS": "fast",
          "shelf": { "pinned": true, "height": "tall" },
          "workspaces": [ { "name": "Code", "color": 5 }, { "name": "Web", "layout": "deck" } ],
          "appRules": [ { "bundleId": "com.apple.Safari", "workspace": "2" }, { "workspace": "1" } ],
          "floatRules": [ 7, { "bundleId": "com.apple.Calculator" } ],
          "hotkeys": { "alt+1": "workspace 1" },
          "gaps": { "outer": 20, "inner": false }
        }
        """#
        let settings = try JSONDecoder().decode(StoredSettings.self, from: Data(stored.utf8))
        #expect(settings.theme == "dark" && settings.style == nil)
        #expect(settings.shelf?.pinned == true && settings.shelf?.height == nil)
        #expect(settings.workspaces?.map(\.name) == ["Code", "Web"])
        #expect(settings.workspaces?[0].color == nil && settings.workspaces?[1].layout == "deck")
        #expect(settings.appRules?.map(\.bundleId) == ["com.apple.Safari"])
        #expect(settings.floatRules?.map(\.bundleId) == ["com.apple.Calculator"])
        #expect(settings.hotkeys == ["alt+1": "workspace 1"])
        #expect(settings.gaps?.outer == 20 && settings.gaps?.inner == nil)
    }

    /// Settings this version no longer has are gone once the settings are saved again.
    @Test func settingsNoLongerSupportedAreDroppedOnSave() throws {
        let stored = #"{ "language": "zh", "sidebar": { "size": 200 }, "shelf": { "pinned": true, "width": 3 } }"#
        let settings = try JSONDecoder().decode(StoredSettings.self, from: Data(stored.utf8))
        let saved = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        #expect(Set(saved.keys) == ["language", "shelf"])
        #expect((saved["shelf"] as? [String: Any])?.keys.sorted() == ["pinned"])
    }
}

@Suite("Shortcut editing")
struct ShortcutEditingTests {
    @Test func everyKeyComboIsStoredAsTextThatParsesBack() {
        let modifiers: [Set<KeyModifier>] = [[.option], [.option, .shift], ctrlAlt, ctrlAlt.union([.shift, .command])]
        for key in ["1", "9", "left", "down", "=", "-", "0", "space", "tab", "]", "[", "h", "f"] {
            for set in modifiers {
                let combo = KeyCombo(key: key, modifiers: set)
                #expect(KeyCombo(parsing: combo.storageText) == combo)
            }
        }
        #expect(KeyCombo(key: "left", modifiers: [.command, .shift, .control]).storageText == "ctrl+shift+cmd+left")
    }

    @Test func keyCodesBecomeCombos() {
        #expect(KeyCombo(keyCode: 0x12, modifiers: [.option]) == KeyCombo(key: "1", modifiers: [.option]))
        #expect(KeyCombo(keyCode: 0x7B, modifiers: ctrlAlt) == KeyCombo(key: "left", modifiers: ctrlAlt))
        // A plain key would swallow typing; an unknown key has no name.
        #expect(KeyCombo(keyCode: 0x12, modifiers: []) == nil)
        #expect(KeyCombo(keyCode: 0x3F, modifiers: [.option]) == nil)
    }

    @Test func everyCommandIsStoredAsTextThatParsesBack() throws {
        let config = resolving(overrides: [:], workspaces: 3)
        var commands: [Command] = [.switchNext, .switchPrevious, .backAndForth, .resize(.grow), .resize(.shrink),
                                   .balance, .rotate, .toggleLayout, .toggleFloat, .nextDeckApp, .previousDeckApp]
        commands += Direction.allCases.flatMap { [Command.focus($0), .swap($0)] }
        commands += LayoutMode.allCases.map(Command.setLayout)
        commands += config.workspaces.flatMap { [Command.switchTo($0.id), .moveWindow($0.id), .moveWindowAndFollow($0.id)] }
        for command in commands {
            let text = try #require(ConfigLoader.text(for: command, workspaces: config.workspaces))
            let parsed = resolving(overrides: ["cmd+alt+k": text], workspaces: 3).hotkeys
                .first { $0.combo == KeyCombo(key: "k", modifiers: [.command, .option]) }
            #expect(parsed?.command == command)
        }
    }

    @Test func withoutShortcutsNothingIsStored() {
        let config = resolving(overrides: [:])
        #expect(ConfigLoader.hotkeyEntries(for: [], workspaces: config.workspaces).isEmpty)
    }

    @Test func everyShortcutIsStoredAndReadBack() {
        let config = resolving(overrides: [:])
        let wanted = [HotkeyBinding(combo: KeyCombo(key: "x", modifiers: ctrlAlt), command: .rotate),
                      HotkeyBinding(combo: KeyCombo(key: "left", modifiers: ctrlAlt), command: .focus(.left)),
                      HotkeyBinding(combo: KeyCombo(key: "h", modifiers: ctrlAlt), command: .focus(.left))]
        let entries = ConfigLoader.hotkeyEntries(for: wanted, workspaces: config.workspaces)
        #expect(entries == ["ctrl+alt+x": "rotate", "ctrl+alt+left": "focus left", "ctrl+alt+h": "focus left"])
        #expect(bindings(resolving(overrides: entries)) == Set(wanted))
    }

    /// Giving one command the shortcut of another leaves that one without it.
    @Test func aTakenShortcutLeavesItsCommand() {
        let config = resolving(overrides: ["ctrl+alt+x": "rotate"])
        let x = KeyCombo(key: "x", modifiers: ctrlAlt)
        let wanted = config.hotkeys.filter { $0.combo != x } + [HotkeyBinding(combo: x, command: .balance)]
        let entries = ConfigLoader.hotkeyEntries(for: wanted, workspaces: config.workspaces)
        #expect(entries == ["ctrl+alt+x": "balance"])
        #expect(!resolving(overrides: entries).hotkeys.contains { $0.command == .rotate })
    }

    @Test func workspaceShortcutsAreStoredByNumber() {
        var settings = StoredSettings()
        settings.workspaces = [.init(name: "Code"), .init()]
        let config = resolve(settings).config
        let combo = KeyCombo(key: "c", modifiers: [.control, .command])
        let wanted = [HotkeyBinding(combo: combo, command: .moveWindowAndFollow(config.workspaces[0].id))]
        #expect(ConfigLoader.hotkeyEntries(for: wanted, workspaces: config.workspaces) == ["ctrl+cmd+c": "move-window-follow 1"])
    }

    /// Names give way to numbers, so renaming keeps the shortcuts, and removed workspaces lose theirs.
    @Test func shortcutsFollowTheWorkspaces() {
        var settings = StoredSettings()
        settings.workspaces = [.init(name: "Code"), .init(), .init(), .init()]
        let workspaces = resolve(settings).config.workspaces
        let entries = ["ctrl+1": "workspace Code", "ctrl+4": "move-window 4", "ctrl+alt+b": "balance"]
        #expect(ConfigLoader.hotkeyEntries(entries, from: workspaces, keeping: 3)
            == ["ctrl+1": "workspace 1", "ctrl+alt+b": "balance"])
    }
}

@Suite("Container settings")
struct ContainerSettingsTests {
    @Test func defaultsResolveWithoutWarnings() throws {
        let result = try ConfigLoader.resolve(data: Data("{}".utf8))
        #expect(result.warnings.isEmpty)
        #expect(result.config.container == ContainerSettings(style: .glass, opacity: 0.16, blur: 1.0))
        #expect(!result.config.container.isTransparent)
        #expect(!result.config.container.isOpaque)
    }

    @Test func containerEditsSurviveEncoding() throws {
        var settings = StoredSettings()
        settings.container = .init(style: "regular", opacity: 0.45, blur: 0.7)
        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        let result = ConfigLoader.resolve(decoded)
        #expect(result.warnings.isEmpty)
        #expect(result.config.container == ContainerSettings(style: .regular, opacity: 0.45, blur: 0.7))
    }

    @Test func legacyClassicContainerMigratesToRegularWithoutWarnings() throws {
        for raw in ["classic", "CLASSIC"] {
            var stored = StoredSettings()
            stored.container = .init(style: raw, opacity: 0.28, blur: 0.8)
            let result = ConfigLoader.resolve(stored)
            #expect(result.warnings.isEmpty)
            #expect(result.config.container == ContainerSettings(style: .regular, opacity: 0.28, blur: 0.8))
            #expect(result.config.container.style.rawValue == "regular")
        }
    }

    @Test func invalidContainerFieldsAreLenientlyHandledAndClamped() throws {
        let malformed = #"{ "theme": "dark", "container": { "style": 9, "opacity": "high", "blur": true } }"#
        let decoded = try JSONDecoder().decode(StoredSettings.self, from: Data(malformed.utf8))
        #expect(decoded.theme == "dark")
        #expect(decoded.container?.style == nil && decoded.container?.opacity == nil && decoded.container?.blur == nil)
        #expect(ConfigLoader.resolve(decoded).config.container == ContainerSettings())

        var invalid = StoredSettings()
        invalid.container = .init(style: "neon", opacity: -0.5, blur: 2.5)
        let res = ConfigLoader.resolve(invalid)
        #expect(res.warnings.count == 1)
        #expect(res.config.container == ContainerSettings(style: .glass, opacity: 0.0, blur: 1.0))

        var nonFinite = StoredSettings()
        nonFinite.container = .init(style: "REGULAR", opacity: .nan, blur: .infinity)
        let resNonFinite = ConfigLoader.resolve(nonFinite)
        #expect(resNonFinite.warnings.isEmpty)
        #expect(resNonFinite.config.container == ContainerSettings(style: .regular, opacity: 0.16, blur: 1.0))
    }

    @Test func transparentAndOpaquePredicatesAndClamped() {
        #expect(ContainerSettings(style: .glass, opacity: 0.0, blur: 0.0).isTransparent)
        #expect(!ContainerSettings(style: .glass, opacity: 0.0, blur: 0.0).isOpaque)
        #expect(!ContainerSettings(style: .glass, opacity: 0.0, blur: 0.5).isTransparent)
        #expect(!ContainerSettings(style: .glass, opacity: 0.5, blur: 0.0).isTransparent)
        #expect(ContainerSettings(style: .regular, opacity: 1.0, blur: 1.0).isOpaque)
        #expect(ContainerSettings(style: .regular, opacity: 1.0, blur: 0.0).isOpaque)
        #expect(ContainerSettings(style: .glass, opacity: -1, blur: .nan).clamped == ContainerSettings(style: .glass, opacity: 0.0, blur: 1.0))
    }
}
