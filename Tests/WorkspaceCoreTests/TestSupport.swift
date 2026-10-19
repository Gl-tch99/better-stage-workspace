import CoreGraphics
import Foundation
@testable import WorkspaceCore

/// Two side-by-side displays in AX (top-left origin) coordinates.
enum Fixtures {
    /// A wide Dock on the left: with the 12 pt outer gap the window area is (236, 42, 1352, 946).
    static let laptop = DisplayInfo(
        id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
        visibleFrame: CGRect(x: 224, y: 30, width: 1376, height: 970), isMain: true)
    static let external = DisplayInfo(
        id: 2, name: "Studio Display", frame: CGRect(x: 1600, y: 0, width: 2000, height: 1200),
        visibleFrame: CGRect(x: 1600, y: 30, width: 2000, height: 1170), isMain: false)

    static let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    static func config(_ json: String) throws -> ResolvedConfig {
        try ConfigLoader.resolve(data: Data(json.utf8)).config
    }

    /// "代码" and unnamed "2" on the laptop; the external display borrows "资料", the last one.
    static func threeWorkspaces(displays: [DisplayInfo] = [laptop, external], layout: String = "tiles",
                                extra: String = "") throws -> WorkspaceState {
        let config = try config("""
        {
          "layout": { "default": "\(layout)" },\(extra)
          "workspaces": [
            { "name": "代码" },
            {},
            { "name": "资料" }
          ],
          "appRules": [ { "bundleId": "com.google.Chrome", "workspace": "资料" } ]
        }
        """)
        return WorkspaceState(config: config, displays: displays)
    }
}

extension WorkspaceState {
    func id(_ label: String) -> WorkspaceID {
        workspaces.first { $0.label == label }!.id
    }

    func activeLabel(on display: DisplayID) -> String? {
        activeWorkspace[display].flatMap { workspace($0)?.label }
    }

    func label(ofWindow window: WindowID) -> String? {
        windows[window].flatMap { workspace($0.workspace)?.label }
    }
}
