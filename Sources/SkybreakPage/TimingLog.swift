import CloudglideCore
import Foundation

/// One request's times and result. There is no field for what was said, what was on the page or where: they can't end up here.
public struct RequestTiming: Codable, Sendable, Equatable {
    public enum Mark: String, Codable, Sendable, CaseIterable {
        /// The detector is sure that the voice stopped, the last word is known, and the extra wait after it is over.
        case endNoticed, wordsReady, waitOver
        case pageRead, firstModelText, lastModelText, actionSent, changeSeen, finished
    }
    public enum Outcome: String, Codable, Sendable { case worked, failed, asked, stopped }

    public var at: Date
    public var version: String
    public var lane: Lane
    public var reason: RouteReason
    public var model: String
    public var spoken: Bool
    public var asked: Bool
    public var steps: Int
    public var outcome: Outcome
    /// Milliseconds since the last sound of the owner's voice, or since Return when it was typed. The first time each thing happened.
    public var ms: [String: Double]
    /// Per-look timings in order. A streamed decision can overlap an action.
    public enum Interval: String, Codable, Sendable, CaseIterable {
        case pageFirstTextMs, screenDecisionMs, pageWaitMs, screenWaitMs
    }
    public struct Sample: Codable, Equatable, Sendable {
        public let kind: Interval
        public let ms: Int
    }
    public fileprivate(set) var samples: [Sample]?

    public var breakdown: String {
        guard let samples else { return "" }
        return Interval.allCases.compactMap { kind -> String? in
            let times = samples.filter { $0.kind == kind }.map(\.ms)
            guard let peak = times.max() else { return nil }
            let first = times.prefix(6).map { String($0) }.joined(separator: ",")
            let rest = times.count > 6 ? ",… (\(times.count) total, max \(peak))" : ""
            return " \(kind.rawValue) [\(first)\(rest)]"
        }.joined()
    }
    /// What the listener made of words said during the task, and how long it took. Never the words.
    public var heard: [Heard]?

    public struct Heard: Codable, Sendable, Equatable {
        public var kind: HeardWords.Kind
        public var byModel: Bool
        /// From the end of speech until the task had it.
        public var ms: Double
    }
}

/// When the listening behind one request got how far, on `MonotonicClock`.
public struct HearingTimes: Sendable, Equatable {
    public var lastSound: Double
    public var endNoticed: Double
    public var wordsReady: Double

    public init(lastSound: Double, endNoticed: Double, wordsReady: Double) {
        self.lastSound = lastSound
        self.endNoticed = endNoticed
        self.wordsReady = wordsReady
    }
}

/// Collects one request's times. Safe to use from any thread.
public final class RequestTimer: @unchecked Sendable {
    private let lock = NSLock()
    private let start: Double
    private let clock: @Sendable () -> Double
    private var line: RequestTiming
    private var closed = false

    /// `spokenFor`: how long ago the owner stopped speaking. Nil when the request was typed.
    /// `heard`: the listening before it, when this request came straight from it.
    public init(spokenFor: Double?, heard: HearingTimes? = nil, version: String, clock: @escaping @Sendable () -> Double = { MonotonicClock.nowMs() }) {
        self.clock = clock
        start = heard?.lastSound ?? clock() - (spokenFor ?? 0)
        line = RequestTiming(at: Date(), version: version, lane: .deep, reason: .notInBrowser, model: "", spoken: spokenFor != nil,
                             asked: false, steps: 0, outcome: .failed, ms: [:])
        if let heard {
            mark(.endNoticed, at: heard.endNoticed)
            mark(.wordsReady, at: heard.wordsReady)
            mark(.waitOver)
        } else {
            mark(.wordsReady)
        }
    }

    public func mark(_ mark: RequestTiming.Mark) { self.mark(mark, at: clock()) }

    public func took(_ kind: RequestTiming.Interval, ms: Double) {
        guard ms.isFinite, ms >= 0, ms < 86_400_000 else { return }
        lock.withLock {
            guard !closed, (line.samples?.count ?? 0) < 256 else { return }
            if line.samples == nil { line.samples = [] }
            line.samples?.append(.init(kind: kind, ms: Int(ms.rounded())))
        }
    }

    private func mark(_ mark: RequestTiming.Mark, at now: Double) {
        lock.withLock {
            guard !closed, line.ms[mark.rawValue] == nil || mark == .lastModelText else { return }
            line.ms[mark.rawValue] = ((now - start) * 10).rounded() / 10
        }
    }

    public func route(_ route: Route, model: String = "") {
        lock.withLock {
            guard !closed else { return }
            line.lane = route.lane
            line.reason = route.reason
            line.model = model
        }
    }

    public func heard(_ kind: HeardWords.Kind, byModel: Bool, ms: Double) {
        lock.withLock { if !closed, (line.heard?.count ?? 0) < 20 { line.heard = (line.heard ?? []) + [.init(kind: kind, byModel: byModel, ms: ms.rounded())] } }
    }
    public func step() { lock.withLock { if !closed { line.steps += 1 } } }
    public func asked() { lock.withLock { if !closed { line.asked = true } } }

    /// The finished line, the first time only.
    public func finish(_ outcome: RequestTiming.Outcome) -> RequestTiming? {
        mark(.finished)
        return lock.withLock {
            guard !closed else { return nil }
            closed = true
            line.outcome = outcome
            return line
        }
    }
}

/// The log on this Mac: one line of JSON per request, the newest 2,000.
public actor TimingLog {
    public static let mostLines = 2_000
    private let file: URL
    private var count: Int?

    public init(file: URL) { self.file = file }

    public func add(_ line: RequestTiming) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(line) else { return }
        data.append(0x0A)
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if count == nil { count = all().count }
        if let count, count < Self.mostLines + 200, let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            self.count = count + 1
            return
        }
        let kept = all().suffix(Self.mostLines - 1).compactMap { try? encoder.encode($0) }
        var whole = Data()
        for old in kept { whole.append(old); whole.append(0x0A) }
        whole.append(data)
        try? whole.write(to: file, options: .atomic)
        count = kept.count + 1
    }

    public func all() -> [RequestTiming] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(RequestTiming.self, from: Data($0)) }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: file)
        count = 0
    }

    public func summary() -> TimingSummary { TimingSummary(all()) }
}

/// The middle and the slow end, per lane, from speech end to the first action.
public struct TimingSummary: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public let lane: Lane
        public let count: Int
        public let worked: Int
        /// Milliseconds to the first action, in the middle and at the slow end (9 of 10 are faster).
        public let middle: Double?
        public let slow: Double?
        /// The middle time of each step.
        public let steps: [RequestTiming.Mark: Double]
    }

    public let rows: [Row]

    public init(_ lines: [RequestTiming]) {
        rows = [Lane.instant, .page, .deep].compactMap { lane in
            let mine = lines.filter { $0.lane == lane }
            guard !mine.isEmpty else { return nil }
            let first = mine.compactMap { $0.ms[RequestTiming.Mark.actionSent.rawValue] }.sorted()
            var steps: [RequestTiming.Mark: Double] = [:]
            for mark in RequestTiming.Mark.allCases {
                steps[mark] = Self.at(0.5, of: mine.compactMap { $0.ms[mark.rawValue] }.sorted())
            }
            return Row(lane: lane, count: mine.count, worked: mine.filter { $0.outcome == .worked }.count,
                       middle: Self.at(0.5, of: first), slow: Self.at(0.9, of: first), steps: steps)
        }
    }

    static func at(_ share: Double, of sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        return sorted[max(0, Int((Double(sorted.count) * share).rounded(.up)) - 1)]
    }

    public static func name(_ lane: Lane) -> String {
        switch lane {
        case .instant: return "No model"
        case .page: return "Web page"
        case .deep: return "Whole screen"
        }
    }

    static func seconds(_ ms: Double?) -> String { ms.map { String(format: "%.2f s", $0 / 1000) } ?? "none" }

    /// For the copy button: numbers only.
    public var text: String {
        guard !rows.isEmpty else { return "Nothing timed yet." }
        return rows.map { row in
            let steps = RequestTiming.Mark.allCases.compactMap { mark in row.steps[mark].map { "\(mark.rawValue) \(Int($0)) ms" } }.joined(separator: ", ")
            return "\(Self.name(row.lane)): \(row.count) requests, \(row.worked) worked. First action: middle \(Self.seconds(row.middle)), "
                + "slow end \(Self.seconds(row.slow)).\n  Middle of each step: \(steps)"
        }.joined(separator: "\n")
    }
}
