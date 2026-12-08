enum TranscriptionLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case hindi = "hi"

    var id: Self { self }

    var title: String {
        switch self {
        case .english: "English"
        case .spanish: "Español"
        case .french: "Français"
        case .german: "Deutsch"
        case .hindi: "हिन्दी"
        }
    }

    var englishName: String {
        switch self {
        case .english: "English"
        case .spanish: "Spanish"
        case .french: "French"
        case .german: "German"
        case .hindi: "Hindi"
        }
    }

    var speechLocaleIdentifier: String {
        switch self {
        case .english: "en-US"
        case .spanish: "es-ES"
        case .french: "fr-FR"
        case .german: "de-DE"
        case .hindi: "hi-IN"
        }
    }

    func isContextualFollowUp(_ text: String) -> Bool {
        LocalizedInterviewSpeech.rules(for: self)?.isFollowUp(text) ?? false
    }
}
