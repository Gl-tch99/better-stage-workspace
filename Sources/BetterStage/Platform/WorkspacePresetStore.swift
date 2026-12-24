import Foundation
import WorkspaceCore

// MARK: - Saved window

struct PresetWindow: Codable, Identifiable {
    var id: UUID
    var bundleID: String?
    var title: String?
    var occurrence: Int

    var workspaceIndex: Int
    var displayName: String?

    // Position and size, normalized to the display's available area (0.0–1.0).
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var isFloating: Bool
}

// MARK: - Saved BSP tree

indirect enum PresetTreeNode: Codable {
    case leaf(UUID)
    case split(
        axis: SplitAxis,
        ratio: Double,
        first: PresetTreeNode,
        second: PresetTreeNode
    )
}

// MARK: - Saved workspace

struct PresetWorkspace: Codable {
    var workspaceIndex: Int
    var displayName: String?
    var layout: LayoutMode

    var tree: PresetTreeNode?
    var stack: [UUID]

    var zoomedWindowID: UUID?
}

// MARK: - Saved display

struct PresetDisplay: Codable {
    var name: String
    var width: Double
    var height: Double
}

// MARK: - Complete snapshot

struct WorkspacePresetSnapshot: Codable {
    var version: Int = 1

    var windows: [PresetWindow] = []
    var workspaces: [PresetWorkspace] = []
    var displays: [PresetDisplay] = []
}

// MARK: - Named preset

struct WorkspacePreset: Codable, Identifiable {
    var id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date

    var snapshot: WorkspacePresetSnapshot

    init(
        name: String,
        snapshot: WorkspacePresetSnapshot
    ) {
        self.id = UUID()
        self.name = name
        self.createdAt = Date()
        self.updatedAt = Date()
        self.snapshot = snapshot
    }
}

// MARK: - Persistent storage

struct WorkspacePresetStore {
    private let url: URL

    init() {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent(
            "BetterStage",
            isDirectory: true
        )

        try? FileManager.default.createDirectory(
            at: base,
            withIntermediateDirectories: true
        )

        self.url = base.appendingPathComponent("workspaces.json")
    }

    func load() -> [WorkspacePreset] {
        guard let data = try? Data(contentsOf: url) else {
            return []
        }

        return (try? JSONDecoder().decode(
            [WorkspacePreset].self,
            from: data
        )) ?? []
    }

    func save(_ presets: [WorkspacePreset]) {
        guard let data = try? JSONEncoder().encode(presets) else {
            return
        }

        try? data.write(to: url, options: .atomic)
    }

    func restorePresetTree(
        _ node: PresetTreeNode?,
        windowMap: [UUID: WindowID]
    ) -> BSPTree {
        func convert(_ node: PresetTreeNode) -> BSPNode? {
            switch node {
            case .leaf(let id):
                guard let windowID = windowMap[id] else {
                    return nil
                }
                return .leaf(windowID)

            case .split(let axis, let ratio, let first, let second):
                let a = convert(first)
                let b = convert(second)

                switch (a, b) {
                case let (a?, b?):
                    return .split(axis, ratio: ratio, a, b)
                case let (a?, nil):
                    return a
                case let (nil, b?):
                    return b
                case (nil, nil):
                    return nil
                }
            }
        }

        guard let node, let root = convert(node) else {
            return BSPTree()
        }

        return BSPTree(root: root)
    }

    func restorePresetStack(
        _ savedIDs: [UUID],
        windowMap: [UUID: WindowID]
    ) -> WindowStack {
        var stack = WindowStack()

        for id in savedIDs.reversed() {
            if let windowID = windowMap[id] {
                stack.insert(windowID)
            }
        }

        return stack
    }
}
