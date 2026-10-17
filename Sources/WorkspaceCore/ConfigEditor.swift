import Foundation

/// A JSON value with its object members in a fixed order, for writing parts of the config file.
public indirect enum ConfigValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([ConfigValue])
    case object([(String, ConfigValue)])

    public static func == (lhs: ConfigValue, rhs: ConfigValue) -> Bool { lhs.json() == rhs.json() }

    /// Objects of scalars fit on one line; arrays of objects get a line per element.
    public func json() -> String {
        switch self {
        case .string(let text): Self.quoted(text)
        case .number(let value): value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
        case .bool(let value): value ? "true" : "false"
        case .array(let items):
            if items.isEmpty { "[]" }
            else if items.allSatisfy(\.isScalar) { "[ " + items.map { $0.json() }.joined(separator: ", ") + " ]" }
            else { "[\n" + items.map { "  " + $0.json().replacingOccurrences(of: "\n", with: "\n  ") }.joined(separator: ",\n") + "\n]" }
        case .object(let members):
            if members.isEmpty { "{}" }
            else if members.allSatisfy({ $0.1.isScalar }) { "{ " + members.map { "\(Self.quoted($0.0)): \($0.1.json())" }.joined(separator: ", ") + " }" }
            else { "{\n" + members.map { "  \(Self.quoted($0.0)): " + $0.1.json().replacingOccurrences(of: "\n", with: "\n  ") }.joined(separator: ",\n") + "\n}" }
        }
    }

    /// Converts what `JSONSerialization` read, putting `order` keys first and the rest sorted.
    public init?(_ any: Any, order: [String] = []) {
        switch any {
        case let text as String: self = .string(text)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let list as [Any]:
            let items = list.compactMap { ConfigValue($0, order: order) }
            guard items.count == list.count else { return nil }
            self = .array(items)
        case let dict as [String: Any]:
            let keys = order.filter { dict[$0] != nil } + dict.keys.filter { !order.contains($0) }.sorted()
            var members: [(String, ConfigValue)] = []
            for key in keys {
                guard let value = ConfigValue(dict[key]!, order: order) else { return nil }
                members.append((key, value))
            }
            self = .object(members)
        default: return nil
        }
    }

    private var isScalar: Bool {
        switch self {
        case .array, .object: false
        default: true
        }
    }

    private static func quoted(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }
}

/// Minimal text edits to the user's configuration file. Only the edited value changes, so the
/// user's ordering, spacing and other settings stay exactly as written.
public enum ConfigEditor {
    /// Sets `shelf.livePreview`.
    public static func setting(livePreview enabled: Bool, in text: String) -> String? {
        setting(["shelf", "livePreview"], to: .bool(enabled), in: text)
    }

    public static func setting(theme: Theme, in text: String) -> String? {
        setting(["theme"], to: .string(theme.rawValue), in: text)
    }

    public static func setting(language: Language, in text: String) -> String? {
        setting(["language"], to: .string(language.rawValue), in: text)
    }

    public static func setting(dimInactiveWindows enabled: Bool, in text: String) -> String? {
        setting(["dimInactiveWindows"], to: .bool(enabled), in: text)
    }

    /// Sets the value at a key path of one or two object keys, e.g. `["shelf", "pinned"]`, replacing
    /// the old value where it is and adding the key first in its object otherwise. Returns nil when
    /// the text is not a JSON object or the edit would not parse.
    public static func setting(_ path: [String], to value: ConfigValue, in text: String) -> String? {
        guard (1...2).contains(path.count), isObject(text) else { return nil }
        let units = Array(text.utf16)
        guard let root = skipSpace(units, from: 0), root < units.count, units[root] == Unit.openBrace,
              let members = members(units, objectAt: root) else { return nil }
        let ns = text as NSString
        let fragment = value.json()
        guard let top = members.first(where: { $0.name == path[0] }) else {
            let member = path.count == 1
                ? "\(quoted(path[0])): \(fragment)"
                : "\(quoted(path[0])): " + ConfigValue.object([(path[1], value)]).json()
            return verified(insert(member, after: root + 1, in: text))
        }
        if path.count == 1 {
            return verified(ns.replacingCharacters(in: top.value, with: reindent(fragment, like: top.key.location, in: units)))
        }
        guard units[top.value.location] == Unit.openBrace, let inner = self.members(units, objectAt: top.value.location) else {
            return verified(ns.replacingCharacters(in: top.value, with: ConfigValue.object([(path[1], value)]).json()))
        }
        if let member = inner.first(where: { $0.name == path[1] }) {
            return verified(ns.replacingCharacters(in: member.value, with: reindent(fragment, like: member.key.location, in: units)))
        }
        return verified(insert("\(quoted(path[1])): \(fragment)", after: top.value.location + 1, in: text))
    }

    /// The parsed value at a top-level key, e.g. the workspaces array, to edit and write back.
    public static func value(at key: String, in text: String) -> Any? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?[key]
    }

    // MARK: Scanning

    private enum Unit {
        static let openBrace: UInt16 = 0x7B, closeBrace: UInt16 = 0x7D
        static let openBracket: UInt16 = 0x5B, closeBracket: UInt16 = 0x5D
        static let quote: UInt16 = 0x22, backslash: UInt16 = 0x5C, colon: UInt16 = 0x3A, comma: UInt16 = 0x2C
        static let newline: UInt16 = 0x0A
        static func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D }
    }

    /// Members of the object whose `{` is at `open`, with the UTF-16 ranges of keys and values.
    private static func members(_ u: [UInt16], objectAt open: Int) -> [MemberSpan]? {
        var result: [MemberSpan] = []
        guard var i = skipSpace(u, from: open + 1) else { return nil }
        if i < u.count, u[i] == Unit.closeBrace { return result }
        while i < u.count {
            guard u[i] == Unit.quote, let keyEnd = skipString(u, from: i) else { return nil }
            let name = String(utf16CodeUnits: Array(u[(i + 1)..<(keyEnd - 1)]), count: keyEnd - i - 2)
            guard let colon = skipSpace(u, from: keyEnd), colon < u.count, u[colon] == Unit.colon,
                  let start = skipSpace(u, from: colon + 1), let end = skipValue(u, from: start) else { return nil }
            result.append(MemberSpan(key: NSRange(location: i, length: keyEnd - i), value: NSRange(location: start, length: end - start), name: name))
            guard let next = skipSpace(u, from: end), next < u.count else { return nil }
            if u[next] == Unit.closeBrace { return result }
            guard u[next] == Unit.comma, let after = skipSpace(u, from: next + 1) else { return nil }
            i = after
        }
        return nil
    }

    private struct MemberSpan {
        let key: NSRange
        let value: NSRange
        let name: String
    }

    private static func skipSpace(_ u: [UInt16], from i: Int) -> Int? {
        var j = i
        while j < u.count, Unit.isSpace(u[j]) { j += 1 }
        return j <= u.count ? j : nil
    }

    /// `i` is on the opening quote; returns the index after the closing one.
    private static func skipString(_ u: [UInt16], from i: Int) -> Int? {
        var j = i + 1
        while j < u.count {
            if u[j] == Unit.backslash { j += 2; continue }
            if u[j] == Unit.quote { return j + 1 }
            j += 1
        }
        return nil
    }

    private static func skipValue(_ u: [UInt16], from i: Int) -> Int? {
        guard i < u.count else { return nil }
        switch u[i] {
        case Unit.quote:
            return skipString(u, from: i)
        case Unit.openBrace, Unit.openBracket:
            var depth = 0, j = i
            while j < u.count {
                switch u[j] {
                case Unit.quote:
                    guard let end = skipString(u, from: j) else { return nil }
                    j = end
                    continue
                case Unit.openBrace, Unit.openBracket: depth += 1
                case Unit.closeBrace, Unit.closeBracket:
                    depth -= 1
                    if depth == 0 { return j + 1 }
                default: break
                }
                j += 1
            }
            return nil
        default:
            var j = i
            while j < u.count, !Unit.isSpace(u[j]), u[j] != Unit.comma, u[j] != Unit.closeBrace, u[j] != Unit.closeBracket { j += 1 }
            return j > i ? j : nil
        }
    }

    // MARK: Writing

    /// Continues the lines of a multi-line value at the indentation of the line it starts on.
    private static func reindent(_ fragment: String, like location: Int, in u: [UInt16]) -> String {
        var start = location
        while start > 0, u[start - 1] != Unit.newline { start -= 1 }
        var indent = ""
        var j = start
        while j < location, u[j] == 0x20 || u[j] == 0x09 { indent.append(Character(UnicodeScalar(u[j])!)); j += 1 }
        return fragment.replacingOccurrences(of: "\n", with: "\n" + indent)
    }

    /// Inserts a member right after an object's opening brace, matching the indentation of the
    /// next line when the object spans several lines.
    private static func insert(_ member: String, after index: Int, in text: String) -> String {
        let ns = text as NSString
        let rest = ns.substring(from: index)
        let whitespace = String(rest.prefix(while: \.isWhitespace))
        let isEmpty = rest.dropFirst(whitespace.count).first == "}"
        let insertion: String
        if let newline = whitespace.lastIndex(of: "\n") {
            let indent = String(whitespace[whitespace.index(after: newline)...])
            insertion = "\n" + indent + member.replacingOccurrences(of: "\n", with: "\n" + indent) + (isEmpty ? "" : ",")
        } else {
            insertion = " " + member + (isEmpty ? " " : ",")
        }
        return ns.replacingCharacters(in: NSRange(location: index, length: 0), with: insertion)
    }

    private static func quoted(_ key: String) -> String { ConfigValue.string(key).json() }

    private static func isObject(_ text: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any]
    }

    private static func verified(_ text: String) -> String? {
        isObject(text) ? text : nil
    }
}
