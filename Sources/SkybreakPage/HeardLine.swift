import CloudglideCore
import Foundation

/// What was said during a task, beside the island. Without it nobody could tell whether it was heard, and what came of it.
public struct HeardLine: Equatable, Sendable {
    public enum Came: Equatable, Sendable {
        case next, added, changed, ignored

        public var words: String {
            switch self {
            case .next: "Next"
            case .added: "Added"
            case .changed: "Changed"
            case .ignored: "Not for me"
            }
        }
    }

    public let text: String
    public let came: Came?
    /// The first half of what is being said right now. The second comes after it.
    public let goesOn: Bool

    public init?(_ text: String, came: Came? = nil, goesOn: Bool = false) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        self.text = text
        self.came = came
        self.goesOn = goesOn
    }

    /// With what is being said now.
    public static func shown(_ line: HeardLine?, now: String) -> String {
        guard let line else { return now }
        guard !now.isEmpty else { return line.text }
        return line.goesOn ? TurnTaking.join(line.text, now) : now
    }

    /// Long enough to read it, in seconds. While more is being said, or it isn't known yet what comes of it, somebody else ends it.
    public var stays: Double { came == nil ? Self.most : min(3.2, max(1.8, 1.1 + 0.12 * Double(text.split(separator: " ").count))) }
    public static let most = 8.0
}

/// What it says while it has nothing to say: how it works inside, in plain words. Only shown when that takes a while.
public enum Doing {
    public static func words(_ label: String) -> String {
        switch label {
        case "Observing", "Looking closer": "Looking at the screen"
        case "Checking": "Checking that it worked"
        case "Checking the page", "Reading the page", "Reading the window": label
        default: "Thinking"
        }
    }
    /// After this many seconds the island opens and says what was asked for and what it does.
    public static let after = 2.0
}
