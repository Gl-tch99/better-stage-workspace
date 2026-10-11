import Foundation
import WorkspaceCore

/// Remembers logical frames, membership and layouts of managed windows so parked windows can be
/// brought back after a crash, and so a restart keeps windows in their workspaces and BSP cells
/// while the owning apps keep running (window IDs do not survive an app relaunch).
struct RecoveryStore {
    struct Entry: Codable {
        let windowID: UInt32
        let pid: Int32
        let workspaceIndex: Int
        let x, y, width, height: Double
        var floating: Bool?
        var hasFloatFrame: Bool?
        var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    struct LayoutEntry: Codable {
        let workspaceIndex: Int
        let layout: LayoutMode
        let tree: BSPTree
    }

    struct Snapshot: Codable {
        var windows: [Entry] = []
        var layouts: [LayoutEntry] = []

        func entry(for id: WindowID) -> Entry? { windows.first { $0.windowID == id.rawValue } }
    }

    let url: URL

    static let standard: RecoveryStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BetterStage", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return RecoveryStore(url: base.appendingPathComponent("recovery.json"))
    }()

    /// Also reads the window list written by versions before layouts were saved.
    func load() -> Snapshot {
        guard let data = try? Data(contentsOf: url) else { return Snapshot() }
        if let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) { return snapshot }
        if let entries = try? JSONDecoder().decode([Entry].self, from: data) { return Snapshot(windows: entries) }
        return Snapshot()
    }

    func save(_ state: WorkspaceState) {
        var snapshot = Snapshot()
        snapshot.windows = state.windows.values.compactMap { window -> Entry? in
            guard let ws = state.workspace(window.workspace) else { return nil }
            return Entry(windowID: window.id.rawValue, pid: window.pid, workspaceIndex: ws.index,
                         x: window.frame.minX, y: window.frame.minY,
                         width: window.frame.width, height: window.frame.height,
                         floating: window.isFloating, hasFloatFrame: window.hasFloatFrame)
        }
        snapshot.layouts = state.workspaces.map { LayoutEntry(workspaceIndex: $0.index, layout: $0.layout, tree: $0.tree) }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
