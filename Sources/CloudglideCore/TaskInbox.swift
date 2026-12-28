import Foundation

/// New words for the task that is running. The listener puts them in, and the worker takes them out between two steps,
/// so a clarification never waits for the end of the task.
public final class TaskInbox: @unchecked Sendable {
    public struct News: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// The whole request as it is now, in the listener's words.
            case change(String)
            /// Something more for the same task.
            case add(String)
        }
        public let kind: Kind
        public var changesRequest: Bool {
            if case .change = kind { return true }
            return false
        }
        /// The owner's own words. Only these count when a step is judged.
        public let said: String
        /// The request as it was, in case the task ends before anybody reads this.
        public let before: String?

        public init(_ kind: Kind, said: String, before: String? = nil) {
            self.kind = kind
            self.said = said
            self.before = before
        }
    }

    private let lock = NSLock()
    private var news: [News] = []
    private var closed = false
    private var sorting: Set<Int> = []
    private var tickets = 0
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var tell: (@Sendable () -> Void)?
    private var telling = 0
    private var promised: [String] = []
    private var asksNew = false
    private var lastPlace: String?
    /// The owner is talking right now. `all`: right after the request, so it is most likely the rest of that sentence.
    private var talk: (on: Bool, all: Bool) = (false, false)
    private var isHeard: Bool { sorting.isEmpty && !talk.on }

    public init() {}

    /// Called when something comes in, so that a worker that waits for its model hears it at once. Gives a number for `quiet`.
    @discardableResult
    public func onNews(_ tell: (@Sendable () -> Void)?) -> Int {
        lock.withLock {
            self.tell = tell
            telling += 1
            return telling
        }
    }

    /// Ends that one, and never the one that came after it.
    public func quiet(_ number: Int) { lock.withLock { if telling == number { tell = nil } } }

    /// False when the task is already over. Then the words are a request of their own.
    public func post(_ item: News) -> Bool {
        let (taken, tell) = lock.withLock { () -> (Bool, (@Sendable () -> Void)?) in
            guard !closed else { return (false, nil) }
            news.append(item)
            return (true, self.tell)
        }
        tell?()
        return taken
    }

    /// From here on the worker owes the owner a step for it, see `owed`.
    public func take() -> [News] {
        lock.withLock {
            defer { news = [] }
            promised += news.map(\.said)
            asksNew = asksNew || news.contains { item in
                guard case .change(let whole) = item.kind, let before = item.before else { return false }
                return TurnTaking.turnsAway(from: before, to: whole)
            }
            return news
        }
    }

    // MARK: What was heard, and not done yet

    /// What the owner said for this task, while nothing has happened for it. A task that ends like this isn't done: it does it,
    /// or it says why not. It stays when another worker takes over.
    public var owed: String? { lock.withLock { promised.isEmpty ? nil : promised.joined(separator: ". ") } }

    /// A step really changed something, or the words asked for none.
    public func paid() { lock.withLock { promised = []; asksNew = false } }

    /// "Actually, don't. Move it to Friday" while it deletes. It sounds as if it only holds something back, and there is something to do.
    public var owesAStep: Bool { lock.withLock { asksNew } }

    /// The app or the site of the last step, so that what comes next goes on there.
    public var place: String? { lock.withLock { lastPlace } }
    public func worked(in place: String) { lock.withLock { if !place.isEmpty { lastPlace = place } } }

    public var hasNews: Bool { lock.withLock { !news.isEmpty } }

    /// The task wants to end. False when something came in at the last moment, which it then has to do first.
    public func close() -> Bool {
        let (done, open) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
            guard news.isEmpty else { return (false, []) }
            closed = true
            defer { waiting = [:] }
            return (true, Array(waiting.values))
        }
        for one in open { one.resume() }
        return done
    }

    // MARK: While words are being sorted

    /// The owner said something, and nobody knows yet what it means.
    public func beginSorting() -> Int {
        lock.withLock {
            tickets += 1
            sorting.insert(tickets)
            return tickets
        }
    }

    public func endSorting(_ ticket: Int) {
        let open = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            sorting.remove(ticket)
            guard isHeard else { return [] }
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        for one in open { one.resume() }
    }

    public var isSorting: Bool { lock.withLock { !sorting.isEmpty } }

    /// From the first sound until the words are sorted. Looking and thinking go on meanwhile.
    public func talking(_ on: Bool, holdsFinal: Bool = false) {
        let open = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            talk = (on, on && holdsFinal)
            guard isHeard else { return [] }
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        for one in open { one.resume() }
    }

    /// Every step waits now that a few more words can't put right: a button waits, typing and searching don't.
    public var holdsFinal: Bool { lock.withLock { talk.all } }

    /// Before anything that sends, deletes, pays or publishes: waits until the owner has finished talking and those words are sorted.
    /// True when they are. False after `limitMs`: then the step must not run by itself. Somebody who only talks on and on, such as
    /// a television, holds it up that long and no longer.
    public func sorted(withinMs limitMs: Double = 10_000) async -> Bool {
        let number = lock.withLock { () -> Int? in
            guard !isHeard, !closed else { return nil }
            tickets += 1
            return tickets
        }
        guard let number else { return true }
        let began = MonotonicClock.nowMs()
        let clock = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limitMs * 1_000_000))
            self?.wake(number)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let now = lock.withLock { () -> Bool in
                    guard !isHeard, !closed, !Task.isCancelled else { return true }
                    waiting[number] = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        } onCancel: { wake(number) }
        clock.cancel()
        // Still talking after all that time. It isn't waited for again until the next sentence.
        lock.withLock { if talk.on, MonotonicClock.nowMs() - began >= limitMs { talk = (false, false) } }
        return !isSorting
    }

    private func wake(_ number: Int) {
        lock.withLock { waiting.removeValue(forKey: number) }?.resume()
    }
}

/// What a task is asked to do, while that can still change.
public struct TaskRequest: Sendable, Equatable {
    /// What the model works on.
    public private(set) var text: String
    /// Everything the owner said for it, in their own words. A model's version can't make a step safe.
    public private(set) var said: String
    /// Only what came in last, until `seen`.
    public private(set) var fresh: String?

    public init(_ text: String, said: String? = nil) {
        self.text = text
        self.said = said ?? text
    }

    public mutating func take(_ news: [TaskInbox.News]) {
        for item in news {
            said += ". " + item.said
            switch item.kind {
            case .change(let whole): text = whole
            case .add(let more): text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .,")) + ". Also: " + more
            }
            fresh = fresh.map { $0 + ". " + item.said } ?? item.said
        }
    }

    public mutating func seen() { fresh = nil }
}
