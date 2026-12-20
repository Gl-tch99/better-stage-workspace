import CoreGraphics

public struct WorkspaceID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: Int
    public init(_ rawValue: Int) { self.rawValue = rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var description: String { "ws#\(rawValue)" }
}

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

public enum LayoutMode: String, Codable, Sendable, CaseIterable {
    case bsp, stack, float
    public var isTiling: Bool { self != .float }
    public var configName: String { switch self { case .bsp: "tiles"; case .stack: "deck"; case .float: "free" } }
    public init?(configName text: String) {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "tiles": self = .bsp
        case "deck": self = .stack
        case "free": self = .float
        default: return nil
        }
    }
}

public struct StageColor: Hashable, Sendable {
    public var red: Double, green: Double, blue: Double
    public init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }

    public init?(hex text: String) {
        var digits = text.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    public var hex: String {
        let byte = { (v: Double) -> Int in v.isFinite ? Int((v * 255).clamped(to: 0...255).rounded()) : 0 }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    public static let palette: [StageColor] = ["#4A8DFF", "#E45A9B", "#EAA53A", "#34B27B", "#8F7CF7",
                                             "#2BB5C8", "#F0614F", "#A3B33A", "#C46BE0"].compactMap { StageColor(hex: $0) }
    public static func `default`(forIndex index: Int) -> StageColor { palette[(max(index, 1) - 1) % palette.count] }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

public enum Direction: String, Sendable, CaseIterable { case left, down, up, right }
public enum ResizeStep: String, Sendable { case grow, shrink }

public struct Workspace: Equatable, Sendable, Identifiable {
    public let id: WorkspaceID
    public let index: Int
    public var name: String?
    public internal(set) var color: StageColor
    public internal(set) var display: DisplayID?
    public internal(set) var windowOrder: [WindowID] = []
    public internal(set) var layout: LayoutMode = .bsp
    public internal(set) var tree = BSPTree()
    public internal(set) var stack = WindowStack()
    public internal(set) var zoomedWindow: WindowID? = nil
    public var label: String { name ?? String(index) }

    public init(id: WorkspaceID, index: Int, name: String?, color: StageColor? = nil) {
        self.id = id; self.index = index; self.name = name; self.color = color ?? .default(forIndex: index)
    }

    func tiles(_ id: WindowID) -> Bool {
        switch layout { case .bsp: tree.contains(id); case .stack: stack.contains(id); case .float: false }
    }
}

public struct WindowDescriptor: Equatable, Sendable {
    public var id: WindowID, pid: Int32, bundleID: String?, frame: CGRect, title: String?, isResizable: Bool
    public init(id: WindowID, pid: Int32, bundleID: String?, frame: CGRect, title: String? = nil, isResizable: Bool = true) {
        self.id = id; self.pid = pid; self.bundleID = bundleID; self.frame = frame; self.title = title; self.isResizable = isResizable
    }
}

public struct ManagedWindow: Equatable, Sendable {
    public let id: WindowID, pid: Int32, bundleID: String?
    public internal(set) var workspace: WorkspaceID, frame: CGRect
    public internal(set) var isMinimized = false, isAppHidden = false, isFullscreen = false, isFloating = false, hasFloatFrame = false
    public internal(set) var minimumSize: CGSize = .zero
    public var isSuspended: Bool { isMinimized || isAppHidden || isFullscreen }
}

public enum Command: Hashable, Sendable {
    case switchTo(WorkspaceID), switchNext, switchPrevious, backAndForth
    case nextDeckApp, previousDeckApp, moveWindow(WorkspaceID), moveWindowAndFollow(WorkspaceID)
    case focus(Direction), swap(Direction), resize(ResizeStep), balance, rotate
    case toggleLayout, setLayout(LayoutMode), toggleFloat, toggleZoom
}

public struct Transition: Equatable, Sendable {
    public var layoutChanged: Bool, focusWindow: WindowID?, focusDisplay: DisplayID?
    public init(layoutChanged: Bool = false, focusWindow: WindowID? = nil, focusDisplay: DisplayID? = nil) {
        self.layoutChanged = layoutChanged; self.focusWindow = focusWindow; self.focusDisplay = focusDisplay
    }
    public static let none = Transition()
}
