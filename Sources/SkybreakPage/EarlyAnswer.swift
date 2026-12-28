import CloudglideCore
import Foundation

/// The quick model's answer, asked for at the first short pause. Nothing of it is done before the words are final: the page lane
/// starts only then, and gets this answer when it asks the very same question about the very same page. Anything else, and
/// this one is thrown away unread.
public final class EarlyAnswer: @unchecked Sendable {
    /// Long enough for a slow sentence, too short for the page to have become another one unnoticed.
    static let lastsMs: Double = 8_000

    private let lock = NSLock()
    private var number = 0
    private var asked: (prompt: QuickPrompt, stream: AsyncThrowingStream<String, Error>, at: Double)?

    public init() {}

    /// A ticket for getting one ready. Whatever was being got ready before doesn't count any more.
    public func begin() -> Int {
        let (old, ticket) = lock.withLock { () -> (AsyncThrowingStream<String, Error>?, Int) in
            defer { asked = nil }
            number += 1
            return (asked?.stream, number)
        }
        // Letting go of a stream tells its model to stop. Not while the lock is held.
        withExtendedLifetime(old) {}
        return ticket
    }

    /// Asks now, unless something newer began or the real request came first.
    public func ask(_ prompt: QuickPrompt, _ model: any QuickModel, ticket: Int, now: Double = MonotonicClock.nowMs()) {
        guard lock.withLock({ ticket == number && asked == nil }) else { return }
        let stream = model.reply(to: prompt)
        lock.withLock { if ticket == number { asked = (prompt, stream, now) } }
    }

    /// The answer, when this is the question that was asked. It counts once. In any case nothing is asked early after this.
    public func take(_ prompt: QuickPrompt, now: Double = MonotonicClock.nowMs()) -> AsyncThrowingStream<String, Error>? {
        let had = lock.withLock { () -> (prompt: QuickPrompt, stream: AsyncThrowingStream<String, Error>, at: Double)? in
            defer { asked = nil }
            number += 1
            return asked
        }
        guard let had, DayTime.without(had.prompt.user) == DayTime.without(prompt.user), had.prompt.system == prompt.system, !prompt.continues, now - had.at < Self.lastsMs else { return nil }
        return had.stream
    }

    public func drop() { _ = begin() }

    public var isAsked: Bool { lock.withLock { asked != nil } }
}

/// The quick model for one request, with what it was asked early.
public struct ModelWithEarlyAnswer: QuickModel {
    private let model: any QuickModel
    private let early: EarlyAnswer

    public init(_ model: any QuickModel, _ early: EarlyAnswer) {
        self.model = model
        self.early = early
    }

    public var name: String { model.name }
    public var firstWordLimitMs: Double { model.firstWordLimitMs }
    public func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> { early.take(prompt) ?? model.reply(to: prompt) }
    public func warmUp() async { await model.warmUp() }
    public func finished() async { await model.finished() }
}
