/// Language of the menus, shelf, settings and warnings. English unless set.
public enum Language: String, Sendable, CaseIterable {
    case en, zh

    public func text(_ english: String, _ chinese: String) -> String {
        self == .en ? english : chinese
    }

    public var nativeName: String { text("English", "简体中文") }
}
