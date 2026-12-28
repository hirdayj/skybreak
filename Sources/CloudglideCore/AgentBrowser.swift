import Foundation

/// The browser, as the agent uses it: a script it wrote, run through the same rules, questions and stop as every other step.
public protocol AgentBrowser: Sendable {
    /// How to write such a script, for the agent's instructions.
    var manual: String { get }
    /// `said`: the owner's own words. Only they decide what was asked for.
    func run(_ script: String, said: String) async -> AgentBrowserAnswer
    /// Data awaiting delivery belongs to this task and must not survive a change of request.
    func hasHeldText() async -> Bool
    func changedRequest() async
    /// The agent went to another app by itself. The next script starts there.
    func somethingElseIsInFront() async
}

extension AgentBrowser {
    public func hasHeldText() async -> Bool { false }
    public func changedRequest() async {}
    public func somethingElseIsInFront() async {}
}

public struct AgentBrowserAnswer: Sendable, Equatable {
    public enum End: Sendable, Equatable {
        case done
        /// Nothing more happened after the problem, so the agent can try another way.
        case failed
        case notAllowed
        /// The owner changed the task in the middle.
        case newWords
        case stopped
        /// It may or may not have happened. It must not be repeated.
        case unsure
    }
    public let end: End
    /// What was done, in plain words.
    public let steps: [String]
    /// What the script ended with, or what went wrong. It can hold a page's words.
    public let found: String

    public init(_ end: End, steps: [String] = [], found: String = "") {
        self.end = end
        self.steps = steps
        self.found = found
    }

    /// All of it is one line in the prompt, at most this long.
    public static let mostDetail = mostSteps + mostFound + 400
    private static let mostSteps = 4_000, mostFound = 6_000

    /// For the agent's next look.
    public var detail: String {
        // The names of buttons and tabs are a page's words too, so none of them can begin a new line.
        // Each part is cut before it is marked, so the marks are always whole and the last steps are always there.
        var all = steps.map { Untrusted.line($0, max: 200) }
        while all.joined(separator: ". ").count > Self.mostSteps { all.remove(at: all.count / 2) }
        if all.count < steps.count { all.insert("and \(steps.count - all.count) more like these", at: all.count / 2) }
        if !found.isEmpty { all.append(Untrusted.line(Untrusted.block(Untrusted.line(found, max: Self.mostFound), name: "SCRIPT RESULT"), max: .max)) }
        return all.isEmpty ? "The script ran" : all.joined(separator: ". ")
    }
}
