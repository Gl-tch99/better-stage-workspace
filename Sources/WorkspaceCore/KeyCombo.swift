public enum KeyModifier: String, Hashable, Sendable, CaseIterable, Comparable {
    case control, option, shift, command
    public static func < (lhs: Self, rhs: Self) -> Bool { allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)! }
    public var symbol: String { ["⌃", "⌥", "⇧", "⌘"][Self.allCases.firstIndex(of: self)!] }
    var storageName: String { ["ctrl", "alt", "shift", "cmd"][Self.allCases.firstIndex(of: self)!] }
}

public struct KeyCombo: Hashable, Sendable, CustomStringConvertible {
    public var key: String
    public var modifiers: Set<KeyModifier>

    public init(key: String, modifiers: Set<KeyModifier>) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Parses strings such as `alt+1`, `cmd+shift+left` or `⌥⇧tab`. Requires >= 1 modifier.
    public init?(parsing text: String) {
        var s = text.lowercased().replacingOccurrences(of: " ", with: "")
        var mods = Set<KeyModifier>()
        let glyphs: [Character: KeyModifier] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command]
        while let ch = s.first, let mod = glyphs[ch] {
            mods.insert(mod)
            s.removeFirst()
            if s.first == "+" { s.removeFirst() }
        }
        var parts = s.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let key = parts.popLast(), !key.isEmpty else { return nil }
        for part in parts {
            switch part {
            case "ctrl", "control": mods.insert(.control)
            case "alt", "opt", "option": mods.insert(.option)
            case "shift": mods.insert(.shift)
            case "cmd", "command": mods.insert(.command)
            default: return nil
            }
        }
        guard !mods.isEmpty, Self.virtualKeyCode(for: key) != nil else { return nil }
        self.init(key: key, modifiers: mods)
    }

    public init?(keyCode: UInt32, modifiers: Set<KeyModifier>) {
        guard !modifiers.isEmpty, let key = Self.keyCodes.first(where: { $0.value == keyCode })?.key else { return nil }
        self.init(key: key, modifiers: modifiers)
    }

    public var storageText: String { (modifiers.sorted().map(\.storageName) + [key]).joined(separator: "+") }
    public var description: String { modifiers.sorted().map(\.symbol).joined() + (Self.displayNames[key] ?? key.uppercased()) }
    public static var supportedKeys: [String] { Array(keyCodes.keys) }
    public static func virtualKeyCode(for key: String) -> UInt32? { keyCodes[key] }

    private static let keyCodes: [String: UInt32] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
        "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20,
        "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29,
        "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "`": 0x32,
        "return": 0x24, "tab": 0x30, "space": 0x31, "delete": 0x33, "escape": 0x35,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61,
        "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
    ]

    private static let displayNames: [String: String] = [
        "return": "↩", "tab": "⇥", "space": "Space", "delete": "⌫", "escape": "⎋",
        "left": "←", "right": "→", "down": "↓", "up": "↑",
    ]
}
