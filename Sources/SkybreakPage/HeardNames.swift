import CloudglideCore
import Foundation

/// Names the owner may say: apps, open tabs, and what is on the page. A speech model guesses how they are written. This puts
/// that right, and nothing else: a name only replaces words that sound the same, so a page can't change what was asked.
public struct HeardNames: Sendable, Equatable {
    /// Apps and sites on this Mac.
    public private(set) var own: [String]
    /// From a website: titles of tabs, links and buttons.
    public private(set) var page: [String]

    static let most = 300
    /// How they sound, worked out once: looking a name up must cost nothing.
    private struct Known: Sendable, Equatable { let name: String, letters: String, sounds: String }
    private var ownKnown: [Known]
    private var pageKnown: [Known]

    public init(own: [String] = [], page: [String] = []) {
        self.own = Self.clean(own)
        self.page = Self.clean(page)
        ownKnown = self.own.map(Self.known)
        pageKnown = self.page.map(Self.known)
    }

    /// The same apps, with another page.
    public func with(page: [String]) -> HeardNames {
        var other = self
        other.page = Self.clean(page)
        other.pageKnown = other.page.map(Self.known)
        return other
    }

    private static func known(_ name: String) -> Known {
        let plain = letters(name)
        return Known(name: name, letters: plain, sounds: bones(plain))
    }

    /// Short names of plain characters. A whole sentence is no name.
    private static func clean(_ names: [String]) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (3...40).contains(name.count), name.split(separator: " ").count <= 4, name.contains(where: \.isLetter),
                  name.allSatisfy({ $0.isLetter || $0.isNumber || " .&'-+".contains($0) }), seen.insert(name.lowercased()).inserted else { continue }
            out.append(name)
            if out.count == most { break }
        }
        return out
    }

    /// The list for a speech model, the most likely first.
    public func forModel(withPage: Bool) -> [String] { Array((withPage ? own + page : own).prefix(120)) }

    /// Words a name comes after: "open ...", "go to ...", "in ...".
    private static let naming: Set<String> = [
        "open", "launch", "start", "close", "quit", "click", "press", "tap", "hit", "visit", "to", "in", "on", "from", "into", "select", "choose", "called", "named", "with", "message",
        "abre", "cierra", "en", "ouvre", "ferme", "dans", "sur", "sluit", "naar", "op", "apri", "chiudi", "su", "schließe", "auf"
    ]
    private static let small: Set<String> = ["the", "my", "a", "an", "up", "el", "la", "le", "de", "het", "il"]

    /// "Open zorblee" is "Open Zorbly" when an app has that name.
    public func spelled(_ text: String) -> String {
        let all = ownKnown + pageKnown
        guard !all.isEmpty else { return text }
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let plain = tokens.map { Self.letters($0) }
        var out: [String] = []
        var at = 0, changed = false
        while at < tokens.count {
            out.append(tokens[at])
            at += 1
            guard Self.naming.contains(plain[at - 1]) else { continue }
            while at < tokens.count, Self.small.contains(plain[at]) { out.append(tokens[at]); at += 1 }
            guard let (name, length) = best(plain[at...], tokens[at...], in: all) else { continue }
            // Keep the full stop or comma that came after it.
            let end = tokens[at + length - 1].reversed().prefix { ".,!?;:".contains($0) }.reversed()
            let said = tokens[at..<(at + length)].joined(separator: " ")
            if Self.letters(said) != name.letters || length != name.name.split(separator: " ").count { changed = true; out.append(name.name + String(end)) } else { out.append(said) }
            at += length
        }
        return changed ? out.joined(separator: " ") : text
    }

    /// The one name that these words sound like, the longest first. Nil when two names do.
    private func best(_ words: ArraySlice<String>, _ tokens: ArraySlice<String>, in names: [Known]) -> (Known, Int)? {
        for length in stride(from: min(4, words.count), through: 1, by: -1) {
            // A full stop or a comma inside is the end of the name.
            if length > 1, tokens.prefix(length - 1).contains(where: { $0.last.map { ".,!?;:".contains($0) } ?? false }) { continue }
            let said = words.prefix(length).joined()
            let sounds = Self.bones(said)
            let hits = names.filter { Self.soundsLike(said, sounds, $0) }
            // Written the same already: nothing to put right.
            if let same = hits.first(where: { $0.letters == said }) { return (same, length) }
            if let first = hits.first, hits.allSatisfy({ $0.letters == first.letters }) { return (first, length) }
        }
        return nil
    }

    static func letters(_ text: String) -> String {
        String(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The same sounds in another spelling: "docks" and "docs", "sky brake" and "Skybreak". "Next" and "text" are two words.
    private static func soundsLike(_ said: String, _ sounds: String, _ name: Known) -> Bool {
        if said == name.letters { return true }
        guard sounds == name.sounds, sounds.count >= 3, said.count >= 4, name.letters.count >= 4,
              said.filter(\.isNumber) == name.letters.filter(\.isNumber) else { return false }
        return HeadStart.distance(said, name.letters) <= 1 + name.letters.count / 4
    }

    /// The same for two words that are letters only.
    static func sameSound(_ said: String, _ name: String) -> Bool { soundsLike(said, bones(said), Known(name: name, letters: name, sounds: bones(name))) }

    /// What is left of a word without its vowels, with letters that sound alike as one.
    private static func bones(_ word: String) -> String {
        var text = word
        for (from, to) in [("ph", "f"), ("ck", "k"), ("qu", "kw"), ("x", "ks"), ("gh", "g"), ("wh", "w")] { text = text.replacingOccurrences(of: from, with: to) }
        var out = ""
        for (index, letter) in text.enumerated() {
            let sound: Character
            switch letter {
            case "a", "e", "i", "o", "u", "y", "h":
                // How it begins counts: "ocean" is not "notion", and "apple" is not "people".
                guard index == 0 else { continue }
                sound = letter
            case "c", "q": sound = "k"
            case "z": sound = "s"
            case "v": sound = "f"
            default: sound = letter
            }
            if out.last != sound { out.append(sound) }
        }
        return out
    }
}
