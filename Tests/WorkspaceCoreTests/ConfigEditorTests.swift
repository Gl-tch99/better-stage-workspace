import Foundation
import Testing
@testable import WorkspaceCore

private func livePreview(of text: String) throws -> Bool {
    try ConfigLoader.resolve(data: Data(text.utf8)).config.strip.livePreview
}

@Suite("Config editing")
struct ConfigEditorTests {
    @Test func anExistingValueIsReplacedInPlace() throws {
        let text = """
        {
          "sidebar": { "position": "left", "livePreview": true },
          "previewFPS": 8
        }
        """
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == text.replacingOccurrences(of: #""livePreview": true"#, with: #""livePreview": false"#))
    }

    @Test func theValueIsAddedToTheSidebarKeepingItsLayout() throws {
        let text = """
        {
          "sidebar": {
            "position": "left",
            "size": 212
          }
        }
        """
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == """
        {
          "sidebar": {
            "livePreview": false,
            "position": "left",
            "size": 212
          }
        }
        """)
        #expect(try !livePreview(of: edited))
    }

    @Test func theLegacyStripIsUsedWhenThereIsNoSidebar() throws {
        let text = #"{ "strip": { "position": "left" }, "previewFPS": 8 }"#
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == #"{ "strip": { "livePreview": false, "position": "left" }, "previewFPS": 8 }"#)
        #expect(try !livePreview(of: edited))
    }

    @Test func emptyObjectsGetNoTrailingComma() throws {
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: #"{ "sidebar": {} }"#))
        #expect(try !livePreview(of: edited))
        let fresh = try #require(ConfigEditor.setting(livePreview: true, in: "{}"))
        #expect(try livePreview(of: fresh))
    }

    @Test func aSidebarIsAddedWhenMissing() throws {
        let text = """
        {
          "previewFPS": 8
        }
        """
        let edited = try #require(ConfigEditor.setting(livePreview: false, in: text))
        #expect(edited == """
        {
          "sidebar": { "livePreview": false },
          "previewFPS": 8
        }
        """)
    }

    @Test func textThatIsNotAJSONObjectIsLeftAlone() {
        #expect(ConfigEditor.setting(livePreview: false, in: "{ nope") == nil)
        #expect(ConfigEditor.setting(livePreview: false, in: "[1, 2]") == nil)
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
