import AppKit
import WorkspaceCore

enum ConfigStore {
    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/better-stage/config.json")

    /// Loads the config, writing the sample on first launch. A broken file falls back to defaults.
    static func load() -> ConfigLoadResult {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? ConfigLoader.sampleConfig.write(to: url, atomically: true, encoding: .utf8)
        }
        do {
            return try ConfigLoader.resolve(data: Data(contentsOf: url))
        } catch {
            let fallback = ConfigLoader.resolve(ConfigFile())
            return ConfigLoadResult(config: fallback.config,
                                    warnings: [tr("The config file is malformed; using the defaults: \(error.localizedDescription)",
                                                          "配置文件格式有误，已改用默认配置：\(error.localizedDescription)")] + fallback.warnings)
        }
    }

    /// Writes `livePreview` into the config file; the config watcher then applies it.
    static func setLivePreview(_ enabled: Bool) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let updated = ConfigEditor.setting(livePreview: enabled, in: text) else { return false }
        return (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    static func setTheme(_ theme: Theme) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let updated = ConfigEditor.setting(theme: theme, in: text) else { return false }
        return (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    static func setLanguage(_ language: Language) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let updated = ConfigEditor.setting(language: language, in: text) else { return false }
        return (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    static func setDimInactiveWindows(_ enabled: Bool) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let updated = ConfigEditor.setting(dimInactiveWindows: enabled, in: text) else { return false }
        return (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    static func reveal() {
        NSWorkspace.shared.open(url)
    }
}
