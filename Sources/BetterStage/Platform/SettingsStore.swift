import Foundation
import WorkspaceCore

/// The settings, kept in the app's user defaults; `--demo` keeps them in memory instead.
@MainActor
enum SettingsStore {
    private static let key = "settings"
    /// The config file of earlier versions, carried over once while nothing is stored yet.
    private static let legacyFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/better-stage/config.json")

    /// Set by `--demo`: the settings changed instead of the stored ones.
    static var demo: StoredSettings?

    static func load() -> ConfigLoadResult {
        ConfigLoader.resolve(current)
    }

    /// Changes the settings and saves them.
    static func update(_ change: (inout StoredSettings) -> Void) {
        var settings = current
        change(&settings)
        if demo != nil { demo = settings } else { save(settings) }
    }

    private static var current: StoredSettings {
        if let demo { return demo }
        let decoder = JSONDecoder()
        if let data = UserDefaults.standard.data(forKey: key),
           let settings = try? decoder.decode(StoredSettings.self, from: data) {
            return settings
        }
        if let data = try? Data(contentsOf: legacyFile), let settings = try? decoder.decode(StoredSettings.self, from: data) {
            save(settings)
            return settings
        }
        return StoredSettings()
    }

    private static func save(_ settings: StoredSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
