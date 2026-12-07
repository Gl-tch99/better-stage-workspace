import Foundation
import WorkspaceCore

@MainActor
enum SettingsStore {
    private static let key = "settings"
    static var demo: StoredSettings?

    static func load() -> ConfigLoadResult { ConfigLoader.resolve(current) }

    static func update(_ change: (inout StoredSettings) -> Void) {
        var settings = current
        change(&settings)
        if demo != nil { demo = settings }
        else if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: key) }
    }

    private static var current: StoredSettings {
        if let demo { return demo }
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(StoredSettings.self, from: data) else { return StoredSettings() }
        return settings
    }
}
