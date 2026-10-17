import Foundation
import Testing
@testable import WorkspaceCore

private func livePreview(of text: String) throws -> Bool {
    try ConfigLoader.resolve(data: Data(text.utf8)).config.stage.livePreview
}

@Suite("Config editing")
struct ConfigEditorTests {
    @Test func anExistingValueIsReplacedInPlace() throws {
        let text = """
        {
          "shelf": { "pinned": false, "livePreview": true },
          "previewFPS": 8
        }
        """
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == text.replacingOccurrences(of: #""livePreview": true"#, with: #""livePreview": false"#))
    }

    @Test func theValueIsAddedToTheShelfKeepingItsLayout() throws {
        let text = """
        {
          "shelf": {
            "pinned": true
          }
        }
        """
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == """
        {
          "shelf": {
            "livePreview": false,
            "pinned": true
          }
        }
        """)
        #expect(try !livePreview(of: edited))
    }

    @Test func aShelfIsAddedWhenMissingAndWinsOverTheOldSidebar() throws {
        let text = """
        {
          "sidebar": { "position": "left", "livePreview": true },
          "previewFPS": 8
        }
        """
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == """
        {
          "shelf": { "livePreview": false },
          "sidebar": { "position": "left", "livePreview": true },
          "previewFPS": 8
        }
        """)
        #expect(try !livePreview(of: edited))
    }

    @Test func emptyObjectsGetNoTrailingComma() throws {
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: #"{ "shelf": {} }"#))
        #expect(try !livePreview(of: edited))
        let fresh = try #require(ConfigEditor.setting(livePreview: true, in: "{}"))
        #expect(try livePreview(of: fresh))
    }

    @Test func textThatIsNotAJSONObjectIsLeftAlone() {
        #expect(ConfigEditor.setting(livePreview: false, in: "{ nope") == nil)
        #expect(ConfigEditor.setting(livePreview: false, in: "[1, 2]") == nil)
    }

    @Test func arraysAreReplacedWholeAtTheirIndentation() throws {
        let text = """
        {
          "theme": "dark",
          "workspaces": [ { "name": "Old" } ],
          "hotkeys": { "alt+1": "workspace 1" }
        }
        """
        let workspaces = ConfigValue.array([
            .object([("name", .string("Code")), ("layout", .string("tiles")), ("color", .string("#4A8DFF"))]),
            .object([]),
        ])
        let edited = try #require(ConfigEditor.setting(["workspaces"], to: workspaces, in: text))
        #expect(edited == """
        {
          "theme": "dark",
          "workspaces": [
            { "name": "Code", "layout": "tiles", "color": "#4A8DFF" },
            {}
          ],
          "hotkeys": { "alt+1": "workspace 1" }
        }
        """)
        let config = try ConfigLoader.resolve(data: Data(edited.utf8)).config
        #expect(config.workspaces.map(\.label) == ["Code", "2"])
    }

    @Test func nestedValuesAreFoundPastStringsThatLookLikeKeys() throws {
        let text = #"{ "workspaces": [ { "name": "\"gaps\": {" } ], "gaps": { "outer": 12, "inner": 8 } }"#
        let edited = try #require(ConfigEditor.setting(["gaps", "inner"], to: .number(4), in: text))
        #expect(edited == #"{ "workspaces": [ { "name": "\"gaps\": {" } ], "gaps": { "outer": 12, "inner": 4 } }"#)
        let replacedScalar = try #require(ConfigEditor.setting(["gaps", "outer"], to: .number(0), in: #"{ "gaps": 3 }"#))
        #expect(replacedScalar == #"{ "gaps": { "outer": 0 } }"#)
    }

    @Test func parsedValuesConvertBackWithKnownKeysFirst() throws {
        let text = #"{ "appRules": [ { "workspace": "Code", "follow": true, "bundleId": "com.apple.dt.Xcode" } ] }"#
        let parsed = try #require(ConfigEditor.value(at: "appRules", in: text))
        let value = try #require(ConfigValue(parsed, order: ["bundleId", "workspace", "follow"]))
        #expect(value.json() == #"[ { "bundleId": "com.apple.dt.Xcode", "workspace": "Code", "follow": true } ]"#.replacingOccurrences(of: "[ {", with: "[\n  {").replacingOccurrences(of: "} ]", with: "}\n]"))
    }
}

@Suite("Theme editing")
struct ThemeEditorTests {
    @Test func anExistingThemeIsReplacedInPlace() throws {
        let text = """
        {
          "theme": "light",
          "previewFPS": 8
        }
        """
        let edited = try #require(ConfigEditor.setting(theme: .dark, in: text))
        #expect(edited == text.replacingOccurrences(of: #""theme": "light""#, with: #""theme": "dark""#))
    }

    @Test func aMissingThemeIsAddedAtTheTop() throws {
        let text = """
        {
          "workspaces": [ { "name": "theme" } ]
        }
        """
        let edited = try #require(ConfigEditor.setting(theme: .light, in: text))
        #expect(edited == """
        {
          "theme": "light",
          "workspaces": [ { "name": "theme" } ]
        }
        """)
        #expect(try ConfigLoader.resolve(data: Data(edited.utf8)).config.theme == .light)
    }
}

@Suite("Language editing")
struct LanguageEditorTests {
    @Test func anExistingLanguageIsReplacedInPlace() throws {
        let text = """
        {
          "language": "en",
          "theme": "system"
        }
        """
        let edited = try #require(ConfigEditor.setting(language: .zh, in: text))
        #expect(edited == text.replacingOccurrences(of: #""language": "en""#, with: #""language": "zh""#))
    }

    @Test func aMissingLanguageIsAddedAtTheTop() throws {
        let edited = try #require(ConfigEditor.setting(language: .zh, in: #"{ "theme": "dark" }"#))
        #expect(edited == #"{ "language": "zh", "theme": "dark" }"#)
        #expect(try ConfigLoader.resolve(data: Data(edited.utf8)).config.language == .zh)
    }
}
