import AppKit
import WorkspaceCore

/// The config file, or in `--demo` an in-memory copy that settings change without touching disk.
enum ConfigStore {
    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/better-stage/config.json")

    /// Set by `--demo`: the text edited instead of the file.
    @MainActor static var demoText: String?

    /// Loads the config, writing the sample on first launch. A broken file falls back to defaults.
    @MainActor static func load() -> ConfigLoadResult {
        let fm = FileManager.default
        if demoText == nil, !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? ConfigLoader.sampleConfig.write(to: url, atomically: true, encoding: .utf8)
        }
        do {
            let data = try demoText.map { Data($0.utf8) } ?? Data(contentsOf: url)
            return try ConfigLoader.resolve(data: data)
        } catch {
            let fallback = ConfigLoader.resolve(ConfigFile())
            return ConfigLoadResult(config: fallback.config,
                                    warnings: [tr("The config file is malformed; using the defaults: \(error.localizedDescription)",
                                                          "配置文件格式有误，已改用默认配置：\(error.localizedDescription)")] + fallback.warnings)
        }
    }

    @MainActor static var text: String? {
        demoText ?? (try? String(contentsOf: url, encoding: .utf8))
    }

    /// Applies text edits in turn and saves the result; false when any edit fails or the file
    /// cannot be written.
    @MainActor static func edit(_ edits: [(String) -> String?]) -> Bool {
        guard var text else { return false }
        for edit in edits {
            guard let edited = edit(text) else { return false }
            text = edited
        }
        if demoText != nil {
            demoText = text
            return true
        }
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    @MainActor static func set(_ path: [String], to value: ConfigValue) -> Bool {
        edit([{ ConfigEditor.setting(path, to: value, in: $0) }])
    }

    static func reveal() {
        NSWorkspace.shared.open(url)
    }
}
