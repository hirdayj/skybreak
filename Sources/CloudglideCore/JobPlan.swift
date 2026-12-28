import Foundation

/// What a longer job is made of, for the card on the island. A small question beside the job writes it (`PlanKeeper`), so that nothing waits for it.
/// Only for looking at: no step runs because of it, and nothing is allowed because of it.
public struct JobPlan: Codable, Sendable, Equatable {
    public let title: String
    public private(set) var steps: [String]
    /// The one that is being done, counted from 0. After the last one everything is done.
    public private(set) var now: Int

    static let mostSteps = 8

    /// Nil when it isn't worth a list: one thing, or no words.
    public init?(title: String, steps: [String], now: Int = 0) {
        let steps = steps.map { Self.tidy($0, 60) }.filter { !$0.isEmpty }.prefix(Self.mostSteps)
        guard steps.count >= 2 else { return nil }
        self.title = Self.tidy(title, 80)
        self.steps = Array(steps)
        self.now = min(max(now, 0), steps.count - 1)
    }

    /// `Reply to the print shop: Open the invoice; Read the price; Write the reply`
    public init?(line: String) {
        let line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"`"))
        guard let cut = line.range(of: ": ") else { return nil }
        self.init(title: String(line[..<cut.lowerBound]), steps: line[cut.upperBound...].components(separatedBy: ";"))
    }

    /// `number` counts from 1, as the model writes it. It never goes back by itself.
    public mutating func reach(_ number: Int) {
        if (1...steps.count).contains(number) { now = max(now, number - 1) }
    }

    /// Something that was asked for on top.
    public mutating func add(_ step: String) {
        let step = Self.tidy(step, 60)
        if !step.isEmpty { steps.append(step) }
    }

    /// The same job with new words. What is done stays done when the new list says nothing about it.
    public func replaced(by new: JobPlan) -> JobPlan {
        var new = new
        // Everything before the running step is as it was, so it is the same place in the new one.
        if new.now == 0, new.steps.count > now, new.steps.prefix(now).elementsEqual(steps.prefix(now)) { new.now = now }
        return new
    }

    /// One line, no full stop, a capital at the start.
    public static func tidy(_ text: String, _ most: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,;:"))
        guard let first = line.first else { return "" }
        return String((first.uppercased() + line.dropFirst()).prefix(most))
    }
}

/// What the models tell the card, beside their steps.
public enum CardNews: Codable, Sendable, Equatable {
    case plan(JobPlan)
    /// It begins with this part of the plan, counted from 1.
    case at(Int)
    /// Short answers to the question it asks, to click on.
    case choices([String])

    /// Two to four, each short enough for a button. Otherwise none: the question alone is better than half of them.
    public static func choices(from words: [String]) -> [String] {
        let words = words.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }
        guard (2...4).contains(words.count), Set(words).count == words.count, words.allSatisfy({ $0.count <= 24 && !$0.contains("://") }) else { return [] }
        return words
    }
}

/// Which words are new, so that they can light up when the owner corrects something.
public enum ChangedWords {
    public static func marks(_ before: String, _ now: String) -> [Bool] {
        let old = before.split(separator: " ").map(plain), new = now.split(separator: " ").map(plain)
        var marks = Array(repeating: false, count: new.count)
        for change in new.difference(from: old) { if case .insert(let place, _, _) = change { marks[place] = true } }
        return marks
    }

    private static func plain(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == ":" } }
}
