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
                                    warnings: ["配置文件无法解析，已使用默认配置：\(error.localizedDescription)"] + fallback.warnings)
        }
    }

    static func reveal() {
        NSWorkspace.shared.open(url)
    }
}
