import Observation
import WorkspaceCore

/// Language of the app's own text. Follows the config and is set on the main thread only.
enum L10n {
    /// Observed: a SwiftUI view that drew a text through `tr` is drawn again when the language
    /// changes, also when nothing else about it changed.
    nonisolated(unsafe) private static let state = LanguageState()

    static var language: Language {
        get { state.language }
        set { if state.language != newValue { state.language = newValue } }
    }
}

@Observable
private final class LanguageState {
    var language = Language.en
}

/// The English or Chinese variant of a user-facing text, in the current language.
func tr(_ english: String, _ chinese: String) -> String {
    L10n.language.text(english, chinese)
}
