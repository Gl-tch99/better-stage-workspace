/// Language of the menus, sidebar and configuration warnings. English unless configured.
public enum Language: String, Sendable, CaseIterable {
    case en, zh

    /// The variant of a user-facing text for this language.
    public func text(_ english: String, _ chinese: String) -> String {
        switch self {
        case .en: english
        case .zh: chinese
        }
    }

    /// Name of the language in itself, as offered in the menu.
    public var nativeName: String {
        switch self {
        case .en: "English"
        case .zh: "简体中文"
        }
    }
}
