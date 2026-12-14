import Foundation
import WorkspaceCore

struct RecoveryStore {
    struct Entry: Codable, Sendable {
        let windowID: UInt32, pid: Int32, workspaceIndex: Int, x: Double, y: Double, width: Double, height: Double
        var floating: Bool?
        var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    struct LayoutEntry: Codable, Sendable {
        let workspaceIndex: Int, layout: LayoutMode, tree: BSPTree
        var stack: WindowStack?
    }

    struct Snapshot: Codable, Sendable {
        var windows: [Entry] = [], layouts: [LayoutEntry] = [], stageHiddenPIDs: [Int32]? = nil
        func entry(for id: WindowID) -> Entry? { windows.first { $0.windowID == id.rawValue } }
    }

    let url: URL

    static let standard: RecoveryStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BetterStage", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return RecoveryStore(url: base.appendingPathComponent("recovery.json"))
    }()

    func load() -> Snapshot {
        guard let data = try? Data(contentsOf: url) else { return Snapshot() }
        if let s = try? JSONDecoder().decode(Snapshot.self, from: data) { return s }
        if let entries = try? JSONDecoder().decode([Entry].self, from: data) { return Snapshot(windows: entries) }
        return Snapshot()
    }

    private static let queue = DispatchQueue(label: "dev.betterstage.recovery", qos: .utility)
    nonisolated(unsafe) private static var written: [URL: Data] = [:]

    func saveLater(_ state: WorkspaceState, stageHiddenPIDs: Set<Int32> = []) {
        let snap = capture(state, stageHiddenPIDs: stageHiddenPIDs), url = url
        Self.queue.async { Self.encodeAndWrite(snap, to: url) }
    }

    func save(_ state: WorkspaceState, stageHiddenPIDs: Set<Int32> = []) {
        let snap = capture(state, stageHiddenPIDs: stageHiddenPIDs), url = url
        Self.queue.sync { Self.encodeAndWrite(snap, to: url) }
    }

    func capture(_ state: WorkspaceState, stageHiddenPIDs: Set<Int32> = []) -> Snapshot {
        var snapshot = Snapshot()
        snapshot.windows.reserveCapacity(state.windows.count)
        let wsIndex = Dictionary(uniqueKeysWithValues: state.workspaces.map { ($0.id, $0.index) })
        for w in state.windows.values {
            guard let index = wsIndex[w.workspace] else { continue }
            snapshot.windows.append(Entry(windowID: w.id.rawValue, pid: w.pid, workspaceIndex: index,
                                          x: w.frame.minX, y: w.frame.minY, width: w.frame.width, height: w.frame.height,
                                          floating: w.isFloating))
        }
        snapshot.layouts = state.workspaces.map { LayoutEntry(workspaceIndex: $0.index, layout: $0.layout, tree: $0.tree, stack: $0.stack) }
        snapshot.stageHiddenPIDs = stageHiddenPIDs.isEmpty ? nil : stageHiddenPIDs.sorted()
        return snapshot
    }

    private static func encodeAndWrite(_ snapshot: Snapshot, to url: URL) {
        var ordered = snapshot
        ordered.windows.sort { $0.windowID < $1.windowID }
        ordered.stageHiddenPIDs?.sort()
        guard let data = try? JSONEncoder().encode(ordered), written[url] != data else { return }
        if (try? data.write(to: url, options: .atomic)) != nil { written[url] = data }
    }
}
