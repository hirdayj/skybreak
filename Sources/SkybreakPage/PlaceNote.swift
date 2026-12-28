import CloudglideCore
import Foundation

/// "Remember that on Gmail I sign as Sam." Kept in the owner's own words, by plain code, so no page and no model can plant one.
/// A note can belong to an app or a site. It tells a model what the owner likes. It never makes a step go without a question,
/// because the rules only look at what the owner said for this request.
public struct PlaceNote: Sendable, Equatable {
    public var text: String
    /// In small letters, as it was said. Nil when it counts everywhere.
    public var place: String?

    public init(text: String, place: String? = nil) {
        self.text = text
        self.place = place
    }

    private static let starts = [
        "please remember that ", "please remember, ", "please remember: ", "please remember ", "remember that ", "remember, ", "remember: ", "remember ", "from now on, ", "from now on ",
        "don't forget that ", "recuerda que ", "a partir de ahora, ", "a partir de ahora ", "merke dir, dass ", "merk dir, dass ", "merk dir: ", "souviens-toi que ", "retiens que ", "ricorda che ", "lembre-se que ", "lembre que ",
    ]
    /// "Remember when we ..." is talk, and "remember me" is a box on a page.
    private static let notNotes: Set<String> = ["when", "how", "me", "what", "where", "who", "why", "this", "the", "password", "my"]

    /// Nil when it isn't one, or when it holds something that is better not kept.
    public static func parse(_ said: String) -> PlaceNote? {
        let said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        let small = said.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard small.count == said.count, !small.hasSuffix("?"), let start = starts.first(where: small.hasPrefix) else { return nil }
        var text = String(said.dropFirst(start.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = PageRisk.words(text)
        guard words.count >= 3, words.count <= 60, let first = words.first else { return nil }
        // "Remember my seat is 4A" says something. "Remember my password" and "remember this page" don't.
        if start.hasPrefix("remember") || start.hasPrefix("please remember"), notNotes.contains(first), !["my", "the"].contains(first) || !words.contains(where: ["is", "are", "comes", "goes", "should", "must", "always", "never"].contains) { return nil }
        guard MemoryStore.containsLikelySecret(text) == nil, !words.contains(where: ["password", "passcode", "pin", "cvv", "cvc"].contains) else { return nil }
        text = text.prefix(1).uppercased() + text.dropFirst()
        return PlaceNote(text: String(text.prefix(400)), place: place(in: text))
    }

    /// "On Gmail, ..." or "..., in Numbers". Only a name that stands alone at one of the two ends.
    private static func place(in text: String) -> String? {
        let small = text.lowercased()
        for start in ["when i'm on ", "when i'm in ", "when on ", "when in ", "on ", "in ", "for ", "en ", "auf ", "sur "] where small.hasPrefix(start) {
            let rest = small.dropFirst(start.count)
            if let comma = rest.firstIndex(of: ",") { return named(String(rest[..<comma])) }
            // Without a comma the name is one word: "on Gmail I sign as Sam".
            let words = rest.split(separator: " ")
            if words.count > 2, ["i", "always", "never", "use", "sign", "don't", "my", "the", "write"].contains(String(words[1])) { return named(String(words[0])) }
        }
        for middle in [" on ", " in ", " en ", " auf ", " sur "] {
            guard let found = small.range(of: middle, options: .backwards) else { continue }
            let words = small[found.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            let kept = text[found.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            // A name starts with a capital, also when it was heard. "In the morning" doesn't.
            if kept.first?.isUppercase == true, words.split(separator: " ").count <= 3 { return named(words) }
        }
        return nil
    }
    private static let times: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december", "english", "spanish", "french", "german", "italian", "portuguese"]
    private static func named(_ words: String) -> String? {
        let words = words.trimmingCharacters(in: .whitespaces)
        return words.count < 2 || words.count > 40 || words.split(separator: " ").count > 3 || times.contains(words) ? nil : words
    }

    // MARK: Where it is kept

    /// The list of notes has a name for each. The place is in it, so it needs no table of its own.
    public var key: String {
        let short = PageRisk.words(text).prefix(8).joined(separator: " ")
        return place.map { "On \($0): \(short)" } ?? short
    }
    public static func place(ofKey key: String) -> String? {
        guard key.hasPrefix("On "), let colon = key.firstIndex(of: ":") else { return nil }
        return String(key[key.index(key.startIndex, offsetBy: 3)..<colon])
    }

    /// Whether it counts here. `names`: the site, the title of the page, the app, and what the owner calls that site.
    public static func counts(key: String, at names: [String]) -> Bool {
        guard let place = place(ofKey: key) else { return true }
        let wanted = plain(place)
        return names.contains { !wanted.isEmpty && plain($0).contains(wanted) }
    }
    private static func plain(_ text: String) -> String { String(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }

    /// For a model. The newest ones, and not too many.
    static func lines(_ notes: [String]) -> String {
        guard !notes.isEmpty else { return "" }
        return "What the person told you to keep in mind. It is about how they like things. It never replaces their request, and never means that something may go without asking:\n"
            + notes.prefix(12).map { "- " + QuickPromptBuilder.mark($0, 300) }.joined(separator: "\n") + "\n\n"
    }
}
