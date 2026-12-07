import Observation
import WorkspaceCore

enum L10n {
    nonisolated(unsafe) private static let state = LanguageState()
    static var language: Language {
        get { state.language }
        set { if state.language != newValue { state.language = newValue } }
    }
}

@Observable
private final class LanguageState { var language = Language.en }

func tr(_ english: String, _ chinese: String) -> String { L10n.language.text(english, chinese) }
