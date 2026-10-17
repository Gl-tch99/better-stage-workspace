import Foundation

/// Minimal text edits to the user's configuration file. Only the edited value changes, so the
/// user's ordering, spacing and other settings stay exactly as written.
public enum ConfigEditor {
    /// Sets `sidebar.livePreview` (or `strip.livePreview` for configs still using the old name).
    /// Returns nil when the text is not a JSON object or the edit would not parse.
    public static func setting(livePreview enabled: Bool, in text: String) -> String? {
        guard isObject(text) else { return nil }
        let value = enabled ? "true" : "false"
        if let match = firstMatch(#""livePreview"\s*:\s*(true|false)"#, in: text) {
            return verified((text as NSString).replacingCharacters(in: match.range(at: 1), with: value))
        }
        for key in ["sidebar", "strip"] {
            if let match = firstMatch(#""\#(key)"\s*:\s*\{"#, in: text) {
                return verified(insert(#""livePreview": \#(value)"#, after: match.range.upperBound, in: text))
            }
        }
        guard let open = firstMatch(#"^\s*\{"#, in: text) else { return nil }
        return verified(insert(#""sidebar": { "livePreview": \#(value) }"#, after: open.range.upperBound, in: text))
    }

    /// Sets the top-level `theme`.
    public static func setting(theme: Theme, in text: String) -> String? {
        settingTopLevel("theme", to: "\"\(theme.rawValue)\"", currentValue: #""(?:[^"\\]|\\.)*""#, in: text)
    }

    /// Sets the top-level `language`.
    public static func setting(language: Language, in text: String) -> String? {
        settingTopLevel("language", to: "\"\(language.rawValue)\"", currentValue: #""(?:[^"\\]|\\.)*""#, in: text)
    }

    /// Sets the top-level `dimInactiveWindows`.
    public static func setting(dimInactiveWindows enabled: Bool, in text: String) -> String? {
        settingTopLevel("dimInactiveWindows", to: enabled ? "true" : "false", currentValue: "true|false", in: text)
    }

    /// Replaces the value of a top-level key (unique in our schema) or inserts the key first.
    private static func settingTopLevel(_ key: String, to value: String, currentValue: String, in text: String) -> String? {
        guard isObject(text) else { return nil }
        if let match = firstMatch(#""\#(key)"\s*:\s*(\#(currentValue))"#, in: text) {
            return verified((text as NSString).replacingCharacters(in: match.range(at: 1), with: value))
        }
        guard let open = firstMatch(#"^\s*\{"#, in: text) else { return nil }
        return verified(insert(#""\#(key)": \#(value)"#, after: open.range.upperBound, in: text))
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
            let indent = whitespace[whitespace.index(after: newline)...]
            insertion = "\n" + indent + member + (isEmpty ? "" : ",")
        } else {
            insertion = " " + member + (isEmpty ? " " : ",")
        }
        return ns.replacingCharacters(in: NSRange(location: index, length: 0), with: insertion)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func isObject(_ text: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any]
    }

    private static func verified(_ text: String) -> String? {
        isObject(text) ? text : nil
    }
}
