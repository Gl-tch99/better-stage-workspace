import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private func resolve(_ json: String) throws -> ConfigLoadResult {
    try ConfigLoader.resolve(data: Data(json.utf8))
}

private func bindings(_ result: ConfigLoadResult) -> [KeyCombo: Command] {
    Dictionary(uniqueKeysWithValues: result.config.hotkeys.map { ($0.combo, $0.command) })
}

@Suite("Layout configuration")
struct LayoutConfigTests {
    @Test func layoutGapsAndShelfAreRead() throws {
        let result = try resolve("""
        {
          "layout": { "default": "free" },
          "workspaces": [ { "name": "代码", "layout": "tiles" }, { "name": "设计", "layout": "deck" }, { "name": "旧", "layout": "float" } ],
          "gaps": { "outer": 20, "inner": 4 },
          "shelf": { "pinned": true, "height": 9999, "showWallpaper": false, "livePreview": false },
          "overviewKey": "off",
          "holdDelay": 0.5
        }
        """)
        #expect(result.warnings.isEmpty)
        #expect(result.config.layout == LayoutSettings(defaultMode: .float, innerGap: 4))
        #expect(result.config.workspaces.map(\.layout) == [.bsp, .stack, .float])
        #expect(result.config.stage == StageSettings(gap: 20, shelfPinned: true, shelfHeight: 320, showsWallpaper: false,
                                                     livePreview: false, overviewKey: .off, holdDelay: 0.5))
    }

    @Test func theShelfIsADropDownAndTheOverviewKeyIsOptionByDefault() throws {
        let stage = try resolve("{}").config.stage
        #expect(stage == StageSettings())
        #expect(!stage.shelfPinned)
        #expect(stage.overviewKey == .option)
        #expect(try resolve(#"{ "overviewKey": "hyper" }"#).warnings.count == 1)
    }

    @Test func holdingWaitsASecondByDefaultAndTheDelayIsClamped() throws {
        #expect(try resolve("{}").config.stage.holdDelay == 1)
        #expect(try resolve(#"{ "holdDelay": 0 }"#).config.stage.holdDelay == ConfigLoader.holdDelayRange.lowerBound)
        #expect(try resolve(#"{ "holdDelay": 60 }"#).config.stage.holdDelay == ConfigLoader.holdDelayRange.upperBound)
    }

    @Test func workspacesGetPaletteColorsUnlessTheyNameOne() throws {
        let result = try resolve(##"{ "workspaces": [ {}, { "color": "#112233" }, { "color": "teal" } ] }"##)
        let colors = result.config.workspaces.map(\.color)
        #expect(colors[0] == StageColor.palette[0])
        #expect(colors[1].hex == "#112233")
        #expect(colors[2] == StageColor.palette[2])
        #expect(result.warnings.count == 1)
        let state = WorkspaceState(config: result.config, displays: [Fixtures.laptop])
        #expect(state.workspaces[1].color.hex == "#112233")
    }

    @Test func gapsAreClampedAndUnknownLayoutsWarn() throws {
        let result = try resolve("""
        { "layout": { "default": "grid" }, "workspaces": [ { "layout": "tabs" } ], "gaps": { "outer": -5, "inner": 500 } }
        """)
        #expect(result.config.layout == LayoutSettings(defaultMode: .bsp, innerGap: 64))
        #expect(result.config.stage.gap == 0)
        #expect(result.config.workspaces[0].layout == nil)
        #expect(result.warnings.count == 2)
    }

    @Test func theOldSidebarSettingsStillApplyToPreviews() throws {
        let legacy = try resolve(#"{ "sidebar": { "position": "right", "size": 240, "showWallpaper": false, "livePreview": false } }"#)
        #expect(legacy.warnings.isEmpty)
        #expect(!legacy.config.stage.showsWallpaper)
        #expect(!legacy.config.stage.livePreview)
        #expect(try !resolve(#"{ "strip": { "livePreview": false } }"#).config.stage.livePreview)
        // The shelf wins over the old names.
        #expect(try resolve(#"{ "sidebar": { "livePreview": false }, "shelf": { "livePreview": true } }"#).config.stage.livePreview)
    }

    @Test func appRulesCanFollowAndFloatRulesAreRead() throws {
        let result = try resolve("""
        {
          "workspaces": [ { "name": "代码" }, { "name": "资料" } ],
          "appRules": [
            { "bundleId": "com.apple.dt.Xcode", "workspace": "代码", "follow": true },
            { "bundleId": "com.apple.Safari", "workspace": "资料" }
          ],
          "floatRules": [ { "bundleId": "com.apple.systempreferences" }, { "bundleId": "com.tinyspeck.slackmacgap", "title": "Huddle" } ]
        }
        """)
        let ids = result.config.workspaces.map(\.id)
        #expect(result.config.appRules["com.apple.dt.Xcode"] == AppRoute(workspace: ids[0], follow: true))
        #expect(result.config.appRules["com.apple.Safari"] == AppRoute(workspace: ids[1], follow: false))
        #expect(result.config.floatRules == [
            FloatRule(bundleID: "com.apple.systempreferences", titleContains: nil),
            FloatRule(bundleID: "com.tinyspeck.slackmacgap", titleContains: "Huddle"),
        ])
    }

    @Test func defaultHotkeysIncludeTheTilingCommands() throws {
        let map = bindings(try resolve("{}"))
        let ctrlAlt: Set<KeyModifier> = [.control, .option]
        #expect(map[KeyCombo(key: "left", modifiers: ctrlAlt)] == .focus(.left))
        #expect(map[KeyCombo(key: "down", modifiers: ctrlAlt.union([.shift]))] == .swap(.down))
        #expect(map[KeyCombo(key: "=", modifiers: ctrlAlt)] == .resize(.grow))
        #expect(map[KeyCombo(key: "-", modifiers: ctrlAlt)] == .resize(.shrink))
        #expect(map[KeyCombo(key: "0", modifiers: ctrlAlt)] == .balance)
        #expect(map[KeyCombo(key: "r", modifiers: ctrlAlt)] == .rotate)
        // Vim-style focus next to the arrows; ⌃⌥T is taken by common launchers, so the layout
        // toggle sits on ⌃⌥Space.
        for (key, direction) in [("h", Direction.left), ("j", .down), ("k", .up), ("l", .right)] {
            #expect(map[KeyCombo(key: key, modifiers: ctrlAlt)] == .focus(direction))
        }
        #expect(map[KeyCombo(key: "space", modifiers: ctrlAlt)] == .toggleLayout)
        #expect(map[KeyCombo(key: "t", modifiers: ctrlAlt)] == nil)
        #expect(map[KeyCombo(key: "f", modifiers: ctrlAlt)] == .toggleFloat)
        // Only the main display is managed: nothing moves workspaces between displays.
        #expect(map[KeyCombo(key: "right", modifiers: ctrlAlt.union([.command]))] == nil)
    }

    @Test func configuredHotkeysMergeOverTheDefaults() throws {
        let result = try resolve("""
        {
          "workspaces": [ { "name": "代码" }, { "name": "资料" } ],
          "hotkeys": {
            "ctrl+alt+r": "none",
            "alt+1": "move-window-follow 资料",
            "ctrl+alt+shift+t": "toggle-layout"
          }
        }
        """)
        #expect(result.warnings.isEmpty)
        let map = bindings(result)
        let ids = result.config.workspaces.map(\.id)
        #expect(map[KeyCombo(key: "r", modifiers: [.control, .option])] == nil)
        #expect(map[KeyCombo(key: "1", modifiers: [.option])] == .moveWindowAndFollow(ids[1]))
        #expect(map[KeyCombo(key: "t", modifiers: [.control, .option, .shift])] == .toggleLayout)
        // Untouched defaults stay.
        #expect(map[KeyCombo(key: "2", modifiers: [.option])] == .switchTo(ids[1]))
        #expect(map[KeyCombo(key: "f", modifiers: [.control, .option])] == .toggleFloat)
    }

    @Test func configuringACommandReleasesItsDefaultCombos() throws {
        let result = try resolve("""
        {
          "workspaces": [ { "name": "代码" }, { "name": "资料" } ],
          "hotkeys": {
            "ctrl+alt+shift+t": "toggle-layout",
            "cmd+alt+h": "focus left",
            "ctrl+1": "workspace 代码",
            "ctrl+alt+r": "none",
            "cmd+alt+x": "explode"
          }
        }
        """)
        let map = bindings(result)
        let ids = result.config.workspaces.map(\.id)
        let ctrlAlt: Set<KeyModifier> = [.control, .option]
        #expect(map[KeyCombo(key: "t", modifiers: ctrlAlt.union([.shift]))] == .toggleLayout)
        #expect(map[KeyCombo(key: "space", modifiers: ctrlAlt)] == nil)
        // Every default combo of the command is released, both the arrow and the vim key.
        #expect(map[KeyCombo(key: "h", modifiers: [.command, .option])] == .focus(.left))
        #expect(map[KeyCombo(key: "left", modifiers: ctrlAlt)] == nil)
        #expect(map[KeyCombo(key: "h", modifiers: ctrlAlt)] == nil)
        // Commands match after resolving workspace names, so ⌥1 is released by "workspace 代码".
        #expect(map[KeyCombo(key: "1", modifiers: [.control])] == .switchTo(ids[0]))
        #expect(map[KeyCombo(key: "1", modifiers: [.option])] == nil)
        // Other defaults stay, and "none" or an invalid command releases no command.
        #expect(map[KeyCombo(key: "2", modifiers: [.option])] == .switchTo(ids[1]))
        #expect(map[KeyCombo(key: "right", modifiers: ctrlAlt)] == .focus(.right))
        #expect(map[KeyCombo(key: "r", modifiers: ctrlAlt)] == nil)
        #expect(result.config.hotkeys.filter { $0.command == .rotate }.isEmpty)
        #expect(map[KeyCombo(key: "f", modifiers: ctrlAlt)] == .toggleFloat)
        #expect(result.warnings.count == 1)
    }

    @Test(arguments: [
        ("focus up", Command.focus(.up)), ("swap left", .swap(.left)), ("resize grow", .resize(.grow)),
        ("resize shrink", .resize(.shrink)), ("balance", .balance), ("rotate", .rotate),
        ("toggle-layout", .toggleLayout), ("toggle-float", .toggleFloat), ("layout stack", .setLayout(.stack)),
        ("layout deck", .setLayout(.stack)), ("layout tiles", .setLayout(.bsp)), ("layout free", .setLayout(.float)),
    ])
    func tilingCommandsParse(text: String, expected: Command) throws {
        let result = try resolve(#"{ "hotkeys": { "cmd+alt+k": "\#(text)" } }"#)
        #expect(result.warnings.isEmpty)
        #expect(bindings(result)[KeyCombo(key: "k", modifiers: [.command, .option])] == expected)
    }

    @Test func badTilingArgumentsWarn() throws {
        let result = try resolve(#"{ "hotkeys": { "cmd+alt+k": "focus sideways", "cmd+alt+j": "resize huge", "cmd+alt+l": "layout grid" } }"#)
        #expect(result.warnings.count == 3)
    }

    @Test func stackIsALayout() throws {
        let result = try resolve(#"{ "layout": { "default": "stack" }, "workspaces": [ { "layout": "float" } ] }"#)
        #expect(result.warnings.isEmpty)
        #expect(result.config.layout.defaultMode == .stack)
        let state = WorkspaceState(config: result.config, displays: [Fixtures.laptop])
        #expect(state.workspaces[0].layout == .float)
    }

    /// Only the main display is managed, so settings that target other displays are dropped with a hint.
    @Test func displaySettingsAreIgnoredWithAWarning() throws {
        let result = try resolve("""
        {
          "workspaces": [ { "name": "代码", "display": "main" }, { "name": "资料", "display": "secondary" } ],
          "hotkeys": { "ctrl+alt+cmd+right": "move-workspace-to-next-display" }
        }
        """)
        #expect(result.config.workspaces.map(\.label) == ["代码", "资料"])
        #expect(result.warnings.count == 2)
        #expect(bindings(result)[KeyCombo(key: "right", modifiers: [.control, .option, .command])] == nil)
    }
}

@Suite("Theme configuration")
struct ThemeConfigTests {
    @Test func themeDefaultsToSystemAndIsRead() throws {
        #expect(try resolve("{}").config.theme == .system)
        #expect(try resolve(#"{ "theme": "dark" }"#).config.theme == .dark)
        #expect(try resolve(#"{ "theme": "Light" }"#).config.theme == .light)
    }

    @Test func unknownThemesWarnAndFollowTheSystem() throws {
        let result = try resolve(#"{ "theme": "sepia" }"#)
        #expect(result.config.theme == .system)
        #expect(result.warnings.count == 1)
    }
}

@Suite("Language configuration")
struct LanguageConfigTests {
    @Test func languageDefaultsToEnglishAndIsRead() throws {
        #expect(try resolve("{}").config.language == .en)
        #expect(try resolve(#"{ "language": "zh" }"#).config.language == .zh)
        #expect(try resolve(#"{ "language": " ZH " }"#).config.language == .zh)
    }

    @Test func unknownLanguagesWarnInEnglishAndFallBackToEnglish() throws {
        let result = try resolve(#"{ "language": "fr" }"#)
        #expect(result.config.language == .en)
        #expect(result.warnings == [#"Language "fr" is invalid; expected en or zh. Using English"#])
    }

    /// Warnings follow the configured language wherever it appears in the file.
    @Test func warningsFollowTheConfiguredLanguage() throws {
        let english = try resolve(#"{ "theme": "sepia" }"#)
        #expect(english.warnings == [#"Theme "sepia" is invalid; expected system, dark or light. Following the system"#])
        let chinese = try resolve(#"{ "theme": "sepia", "language": "zh" }"#)
        #expect(chinese.warnings == ["外观“sepia”无效，可选 system、dark、light，已跟随系统"])
        let command = try resolve(#"{ "language": "zh", "hotkeys": { "cmd+alt+k": "jump" } }"#)
        #expect(command.warnings == ["快捷键 ⌥⌘K：未知命令“jump”"])
    }
}
