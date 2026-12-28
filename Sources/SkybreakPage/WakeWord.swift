import CloudglideCore
import Foundation

/// The word that wakes it: "Sky" or "Skybreak", or one of the owner's own instead of "Sky". Plain code on the words the voice model
/// on this Mac heard, so nothing said to somebody else leaves the Mac, and it costs no model of its own.
public struct WakeWord: Sendable, Equatable {
    public static let key = "wakeWord", restKey = "restAfter", alwaysKey = "alwaysListens"
    /// Seconds without a request, and what Settings calls it. 0: never.
    public static let rests: [(Int, String)] = [(30, "After 30 seconds"), (60, "After 1 minute"), (300, "After 5 minutes"), (900, "After 15 minutes"), (0, "Never")]
    public static let usualRest = 300

    /// Written as it is shown.
    public let name: String
    private let names: [(letters: String, words: Int)]

    public init(own: String = "") {
        let own = Self.clean(own)
        name = own.isEmpty ? "Sky" : own
        var names: [(letters: String, words: Int)] = [("skybreak", 2)]
        // The voice model also writes it like the name.
        if own.isEmpty { names += [("sky", 1), ("skye", 1)] } else { names.append((HeardNames.letters(own), own.split(separator: " ").count)) }
        self.names = names
    }

    /// What can be used of what was typed: three words at most. Empty when it is too short to be told from other words.
    public static func clean(_ typed: String) -> String {
        // "Hey" works before every one, so it isn't part of it.
        let words = typed.split(whereSeparator: \.isWhitespace).drop { greetings.contains(HeardNames.letters(String($0))) }.prefix(3).joined(separator: " ")
        return HeardNames.letters(words).count >= 3 ? String(words.prefix(30)) : ""
    }

    /// The words that come after it: "Sky, open Gmail" is "open Gmail", and "Sky" alone is "". Nil when it wasn't called.
    /// `whole`: a pause came after them. `asleep`: then a sentence before it doesn't matter either.
    public func rest(of text: String, whole: Bool, asleep: Bool) -> String? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        if let rest = rest(of: tokens[...], whole: whole, asleep: asleep) { return rest }
        // Somebody else, or the TV, said something right before.
        guard asleep, whole else { return nil }
        for at in tokens.indices.dropFirst() where tokens[at - 1].last.map({ ".!?".contains($0) }) == true {
            if let rest = rest(of: tokens[at...], whole: true, asleep: false) { return rest }
        }
        return nil
    }

    private func rest(of tokens: ArraySlice<Substring>, whole: Bool, asleep: Bool) -> String? {
        let greeting = tokens.prefix(2).prefix { Self.before.contains(HeardNames.letters(String($0))) }
        let left = tokens.dropFirst(greeting.count)
        guard let (length, isApp) = called(left) else { return nil }
        let after = left.dropFirst(length)
        let addressed = left.prefix(length).last?.last.map { ",.!?:;\u{2026}\u{2014}-".contains($0) } ?? false
        // "Sky" can still become "Sky news".
        guard let first = after.first, let last = after.last else { return whole || isApp ? "" : nil }
        let rest = String(first.base[first.startIndex..<last.endIndex])
        // "Hey Sky" and "Sky, ..." mean it. "Sky news at ten" doesn't.
        let greeted = greeting.contains { Self.greetings.contains(HeardNames.letters(String($0))) }
        return addressed || greeted || isApp && asleep || Self.isRequest(rest) ? rest : nil
    }

    /// How many words the name is here, and whether it is the app's own, which is no other word. The longest one first: "Sky break" isn't "Sky".
    private func called(_ tokens: ArraySlice<Substring>) -> (Int, Bool)? {
        for length in stride(from: min(4, tokens.count), through: 1, by: -1) {
            // A full stop inside is the end of the name.
            if tokens.prefix(length - 1).contains(where: { $0.last.map { ".!?".contains($0) } ?? false }) { continue }
            let said = HeardNames.letters(tokens.prefix(length).joined())
            for name in names where length <= name.words + 1 && HeardNames.sameSound(said, name.letters) { return (length, name.letters == "skybreak") }
        }
        return nil
    }

    private static func isRequest(_ rest: String) -> Bool {
        if MeantForMe.judge(rest, exact: false, afterName: true) == .clear || TurnTaking.classify(rest) == .stop { return true }
        let words = TurnTaking.words(rest)
        guard let first = words.first else { return false }
        return asking.contains(first) || words.count == 1 && (MeantForMe.asks.contains(first) || ["yes", "yeah", "no", "okay", "ok"].contains(first))
    }

    private static let greetings: Set<String> = ["hey", "hi", "hello", "ok", "okay", "yo"]
    private static let before: Set<String> = greetings.union(["um", "uh", "oh", "so", "and", "please"])
    private static let asking: Set<String> = ["what", "what's", "whats", "how", "when", "where", "who", "who's", "why", "which"]

    public static func == (one: WakeWord, other: WakeWord) -> Bool { one.name == other.name }
}
