import CloudglideCore
import Foundation
import NaturalLanguage

/// Which language some words are in, found out by macOS on this Mac.
public enum WrittenLanguage {
    /// The language to listen again in, when what was heard is surely in one the owner doesn't speak. Nil to keep it.
    /// One or two words are too few to tell. A name from elsewhere in an English sentence is no reason either.
    public static func instead(of heard: String, speaking: [String], modelKnows: [String]) -> String? {
        guard !speaking.isEmpty, TurnTaking.words(heard).count > 2, let main = speaking.first(where: modelKnows.contains) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(heard)
        guard let (language, sure) = recognizer.languageHypotheses(withMaximum: 1).first, sure > 0.8 else { return nil }
        let code = String(language.rawValue.prefix { $0 != "-" })
        return speaking.contains(code) ? nil : main
    }
}
