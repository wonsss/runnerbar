import Foundation

/// Both languages sit side by side at the call site, so a string cannot be
/// added in one language only.
enum L10n {
    nonisolated(unsafe) static var language: AppLanguage = .english
}

func L(_ ko: String, _ en: String) -> String {
    L10n.language == .korean ? ko : en
}
