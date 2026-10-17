import WorkspaceCore

/// Language of the app's own text. Follows the config and is set on the main thread only.
enum L10n {
    nonisolated(unsafe) static var language: Language = .en
}

/// The English or Chinese variant of a user-facing text, in the current language.
func tr(_ english: String, _ chinese: String) -> String {
    L10n.language.text(english, chinese)
}
