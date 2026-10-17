import CoreGraphics

/// Stable identity of a configured workspace. Names and indexes are only labels, so renaming
/// never breaks hotkeys or app rules that reference the workspace.
public struct WorkspaceID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: Int
    public init(_ rawValue: Int) { self.rawValue = rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var description: String { "ws#\(rawValue)" }
}

/// The CGWindowID of a managed window. Stable while the owning app keeps the window open.
public struct WindowID: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: UInt32
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var description: String { "win#\(rawValue)" }

    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(UInt32.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// How a workspace arranges its windows: tiles (binary space partitioning), a deck of cards with
/// one window in front, or free placement. The raw values are the original config names.
public enum LayoutMode: String, Codable, Sendable, CaseIterable {
    case bsp
    case stack
    case float

    /// Tiles and deck tile their windows; free layout does not.
    public var isTiling: Bool { self != .float }

    /// The name written to the config file.
    public var configName: String {
        switch self {
        case .bsp: "tiles"
        case .stack: "deck"
        case .float: "free"
        }
    }

    /// Reads "tiles", "deck" and "free", and the original "bsp", "stack" and "float".
    public init?(configName text: String) {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "tiles", "bsp": self = .bsp
        case "deck", "stack": self = .stack
        case "free", "float": self = .float
        default: return nil
        }
    }
}

/// An sRGB color, written as "#RRGGBB" in the config file.
public struct StageColor: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init?(hex text: String) {
        var digits = text.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    public var hex: String {
        let c = [red, green, blue].map { Int(($0 * 255).rounded()).clamped(to: 0...255) }
        return String(format: "#%02X%02X%02X", c[0], c[1], c[2])
    }

    /// Workspace colors in order, used where the config sets none.
    public static let palette: [StageColor] = ["#4A8DFF", "#E45A9B", "#EAA53A", "#34B27B", "#8F7CF7",
                                             "#2BB5C8", "#F0614F", "#A3B33A", "#C46BE0"].compactMap { StageColor(hex: $0) }

    /// The palette color of the workspace with this 1-based index.
    public static func `default`(forIndex index: Int) -> StageColor {
        palette[(max(index, 1) - 1) % palette.count]
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

public enum Direction: String, Sendable, CaseIterable {
    case left, down, up, right
}

public enum ResizeStep: String, Sendable {
    case grow, shrink
}

public struct Workspace: Equatable, Sendable, Identifiable {
    public let id: WorkspaceID
    /// 1-based default index shown when the workspace has no name.
    public let index: Int
    public var name: String?
    public internal(set) var color: StageColor
    public internal(set) var display: DisplayID?
    /// Most recently focused first; also the stacking order used for previews.
    public internal(set) var windowOrder: [WindowID] = []
    public internal(set) var layout: LayoutMode = .bsp
    /// Tiled windows of the workspace in BSP layout. Kept while in another layout so switching back restores it.
    public internal(set) var tree = BSPTree()
    /// Tiled windows of the workspace in stack layout, kept like `tree`.
    public internal(set) var stack = WindowStack()

    public var label: String { name ?? String(index) }

    public init(id: WorkspaceID, index: Int, name: String?, color: StageColor? = nil) {
        self.id = id
        self.index = index
        self.name = name
        self.color = color ?? .default(forIndex: index)
    }
}

public struct WindowDescriptor: Equatable, Sendable {
    public var id: WindowID
    public var pid: Int32
    public var bundleID: String?
    public var frame: CGRect
    public var title: String?
    /// Fixed-size windows cannot be tiled and always float.
    public var isResizable: Bool

    public init(id: WindowID, pid: Int32, bundleID: String?, frame: CGRect, title: String? = nil, isResizable: Bool = true) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.frame = frame
        self.title = title
        self.isResizable = isResizable
    }
}

public struct ManagedWindow: Equatable, Sendable {
    public let id: WindowID
    public let pid: Int32
    public let bundleID: String?
    public internal(set) var workspace: WorkspaceID
    /// Free-layout frame inside the workspace, independent of where the window is parked.
    /// Tiled windows are placed by their workspace's tree instead; see `WorkspaceState.placedFrame(of:)`.
    public internal(set) var frame: CGRect
    public internal(set) var isMinimized = false
    /// The owning app is hidden (⌘H).
    public internal(set) var isAppHidden = false
    /// In native full screen, on a Space of its own.
    public internal(set) var isFullscreen = false
    /// Floats above the tiled windows (float rule, fixed size or `toggle-float`).
    public internal(set) var isFloating = false
    /// False until `frame` is a position the user saw in free layout; leaving BSP then keeps the tiled position.
    public internal(set) var hasFloatFrame = false
    /// Learned from the app keeping the window larger than its cell; 0 where it never did. BSP
    /// layout grows the window's cell to it where the neighbours leave room.
    public internal(set) var minimumSize: CGSize = .zero

    /// Minimized, hidden with its app or in native full screen: not shown in its workspace and
    /// out of its tree, so no empty cell stays behind.
    public var isSuspended: Bool { isMinimized || isAppHidden || isFullscreen }
}

public enum Command: Hashable, Sendable {
    case switchTo(WorkspaceID)
    case switchNext
    case switchPrevious
    case backAndForth
    case moveWindow(WorkspaceID)
    case moveWindowAndFollow(WorkspaceID)
    case focus(Direction)
    case swap(Direction)
    case resize(ResizeStep)
    case balance
    case rotate
    case toggleLayout
    case setLayout(LayoutMode)
    case toggleFloat
}

/// What the platform layer has to do after a state change, besides re-applying visibility.
public struct Transition: Equatable, Sendable {
    public var layoutChanged: Bool
    public var focusWindow: WindowID?
    public var focusDisplay: DisplayID?

    public init(layoutChanged: Bool = false, focusWindow: WindowID? = nil, focusDisplay: DisplayID? = nil) {
        self.layoutChanged = layoutChanged
        self.focusWindow = focusWindow
        self.focusDisplay = focusDisplay
    }

    public static let none = Transition()
}

extension Workspace {
    /// Whether the window is placed by the structure of the current layout.
    func tiles(_ id: WindowID) -> Bool {
        switch layout {
        case .bsp: tree.contains(id)
        case .stack: stack.contains(id)
        case .float: false
        }
    }
}
