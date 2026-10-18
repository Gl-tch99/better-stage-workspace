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
    @Test func editsSurviveEncoding() throws {
        var settings = StoredSettings()
        settings.shelf[orNew: .init()].pinned = true
        settings.shelf[orNew: .init()].height = 200
        settings.gaps[orNew: .init()].inner = 4
        settings.layout[orNew: .init()].defaultMode = "deck"
        settings.workspaces = [.init(name: "Code", layout: "free", color: "#FF0000"), .init()]
        settings.appRules = [.init(bundleId: "com.apple.Safari", workspace: "2", follow: true)]
        settings.floatRules = [.init(bundleId: "com.tinyspeck.slackmacgap", title: "Huddle")]
        settings.previewFPS = 4

        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        let result = resolve(decoded)
        #expect(result.warnings.isEmpty)
        let config = result.config
        #expect(config.stage.shelfPinned && config.stage.shelfHeight == 200)
        #expect(config.layout.innerGap == 4 && config.layout.defaultMode == .stack)
        #expect(config.workspaces.map(\.label) == ["Code", "2"])
        #expect(config.workspaces[0].layout == .float && config.workspaces[0].color == StageColor(hex: "#FF0000"))
        #expect(config.appRules["com.apple.Safari"] == AppRoute(workspace: WorkspaceID(2), follow: true))
        #expect(config.floatRules == [FloatRule(bundleID: "com.tinyspeck.slackmacgap", titleContains: "Huddle")])
        #expect(config.previewFramesPerSecond == 4)
    }

    /// The config file of earlier versions decodes as stored settings.
    @Test func theOldConfigFileDecodes() throws {
        let file = #"{ "theme": "dark", "shelf": { "pinned": true }, "hotkeys": { "ctrl+alt+b": "balance" } }"#
        let settings = try JSONDecoder().decode(StoredSettings.self, from: Data(file.utf8))
        let config = resolve(settings).config
        #expect(config.theme == .dark && config.stage.shelfPinned)
        #expect(config.hotkeys.contains(HotkeyBinding(combo: KeyCombo(key: "b", modifiers: ctrlAlt), command: .balance)))
    }
}

@Suite("Shortcut editing")
struct ShortcutEditingTests {
    @Test func everyKeyComboIsStoredAsTextThatParsesBack() {
        for binding in resolving(overrides: [:]).hotkeys {
            #expect(KeyCombo(parsing: binding.combo.storageText) == binding.combo)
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
                                   .balance, .rotate, .toggleLayout, .toggleFloat]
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

    @Test func theDefaultShortcutsNeedNoOverrides() {
        let config = resolving(overrides: [:])
        #expect(ConfigLoader.hotkeyOverrides(for: config.hotkeys, workspaces: config.workspaces).isEmpty)
    }

    @Test func aNewShortcutReplacesTheDefaultOnes() {
        let config = resolving(overrides: [:])
        let x = KeyCombo(key: "x", modifiers: ctrlAlt)
        let wanted = config.hotkeys.filter { $0.command != .rotate } + [HotkeyBinding(combo: x, command: .rotate)]
        let overrides = ConfigLoader.hotkeyOverrides(for: wanted, workspaces: config.workspaces)
        #expect(overrides == ["ctrl+alt+x": "rotate"])
        #expect(bindings(resolving(overrides: overrides)) == Set(wanted))
    }

    @Test func aCommandWithoutShortcutsUnbindsItsDefaults() {
        let config = resolving(overrides: [:])
        let wanted = config.hotkeys.filter { $0.command != .focus(.left) }
        let overrides = ConfigLoader.hotkeyOverrides(for: wanted, workspaces: config.workspaces)
        #expect(overrides == ["ctrl+alt+left": "none", "ctrl+alt+h": "none"])
        #expect(bindings(resolving(overrides: overrides)) == Set(wanted))
    }

    /// Giving one command the shortcut of another leaves that one without it, not with its defaults back.
    @Test func aTakenShortcutLeavesItsCommand() {
        let config = resolving(overrides: ["ctrl+alt+x": "rotate"])
        let x = KeyCombo(key: "x", modifiers: ctrlAlt)
        let wanted = config.hotkeys.filter { $0.combo != x && $0.command != .balance } + [HotkeyBinding(combo: x, command: .balance)]
        let overrides = ConfigLoader.hotkeyOverrides(for: wanted, workspaces: config.workspaces)
        #expect(overrides == ["ctrl+alt+x": "balance", "ctrl+alt+r": "none"])
        let resolved = resolving(overrides: overrides)
        #expect(bindings(resolved) == Set(wanted))
        #expect(!resolved.hotkeys.contains { $0.command == .rotate })
    }

    @Test func workspaceShortcutsAreStoredByNumber() {
        var settings = StoredSettings()
        settings.workspaces = [.init(name: "Code"), .init()]
        let config = resolve(settings).config
        let combo = KeyCombo(key: "c", modifiers: [.control, .command])
        let wanted = config.hotkeys + [HotkeyBinding(combo: combo, command: .moveWindowAndFollow(config.workspaces[0].id))]
        #expect(ConfigLoader.hotkeyOverrides(for: wanted, workspaces: config.workspaces) == ["ctrl+cmd+c": "move-window-follow 1"])
    }

    /// Names give way to numbers, so renaming keeps the shortcuts, and removed workspaces lose theirs.
    @Test func overridesFollowTheWorkspaces() {
        var settings = StoredSettings()
        settings.workspaces = [.init(name: "Code"), .init(), .init(), .init()]
        let workspaces = resolve(settings).config.workspaces
        let overrides = ["ctrl+1": "workspace Code", "ctrl+4": "move-window 4", "alt+1": "none", "ctrl+alt+b": "balance"]
        #expect(ConfigLoader.hotkeyOverrides(overrides, from: workspaces, keeping: 3)
            == ["ctrl+1": "workspace 1", "alt+1": "none", "ctrl+alt+b": "balance"])
    }
}
