import CloudglideCore
import Foundation

extension PageCommand {
    /// Recognizers can join the last few letters of a spelled name.
    static func spelledHost(_ text: String) -> String {
        let parts = text.components(separatedBy: ".")
        guard parts.count == 2 else { return "" }
        for part in parts {
            let words = part.split(separator: " ")
            guard !words.isEmpty, words.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isLetter } }),
                  words.count == 1 || words.allSatisfy({ $0.count == 1 })
                    || words.count >= 3 && words.dropLast().allSatisfy({ $0.count == 1 }) && (words.last?.count ?? 0) <= 3 else { return "" }
        }
        return parts.joined(separator: ".").replacingOccurrences(of: " ", with: "")
    }

    /// Only a host the person spoke. Never a page suggestion, path, login or search.
    public static func correctAddress(_ request: String, with text: String) -> String? {
        guard let address = address(in: request), let url = URL(string: address), let host = url.host,
              address == "https://" + host || address == "https://" + host + "/" else { return nil }
        var parts = host.components(separatedBy: ".")
        let index = parts.first == "www" ? 1 : 0
        guard parts.count == index + 2, parts[index].allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        let phrase = TurnTaking.words(text).drop { ["no", "nope", "actually", "sorry", "i", "meant", "mean", "it's", "spelled", "spell", "it"].contains($0) }
        guard phrase.first == "with" else { return nil }
        var letters = phrase.dropFirst()
        if letters.count > 1, ["a", "an", "the"].contains(letters.first ?? "") { letters = letters.dropFirst() }
        if letters.first == "letter" { letters = letters.dropFirst() }
        func letter(_ word: String?) -> Character? {
            if word == "oh" { return "o" }
            guard let word, word.count == 1, let c = word.first, c.isASCII, c.isLetter else { return nil }
            return c
        }
        guard let new = letter(letters.first) else { return nil }
        let name = parts[index]
        let rest = letters.dropFirst()
        let position: String.Index
        if !rest.isEmpty {
            guard let old = letter(rest.last), old != new,
                  ["not", "not an", "not a", "instead of", "instead of an", "instead of a"].contains(rest.dropLast().joined(separator: " ")),
                  let only = name.firstIndex(of: old), only == name.lastIndex(of: old) else { return nil }
            position = only
        } else {
            // A single vowel, or the final vowel of an ending like -ian/-ion.
            // Ambiguous words need an explicit source letter.
            let vowels = name.indices.filter { "aeiou".contains(name[$0]) }
            guard "aeiou".contains(new), let last = vowels.last, name[last] != new,
                  vowels.count == 1 || (last != name.startIndex && name[name.index(before: last)] == "i" && name.distance(from: last, to: name.endIndex) == 2)
            else { return nil }
            position = last
        }
        parts[index].replaceSubrange(position...position, with: String(new))
        return "Go to " + parts.joined(separator: ".")
    }
}
