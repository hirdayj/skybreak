import CloudglideCore
import Foundation

/// The requests of the last days, with their steps and how they ended, so that one can be looked up and done again.
/// One file on this Mac, which only the owner's account can read. What was typed is never in it, only how long it was.
public actor JobBook {
    public struct Job: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let request: String
        public let steps: [String]
        /// In a few words, such as "Done" or "Stopped".
        public let result: String
        public let at: Date

        public init(id: String = UUID().uuidString, request: String, steps: [String], result: String, at: Date = Date()) {
            (self.id, self.request, self.steps, self.result, self.at) = (id, request, steps, result, at)
        }
    }

    public static let most = 500
    private let file: URL
    private let days: Int
    private var jobs: [Job]?

    public init(file: URL, days: Int = MemoryRule.historyDays) {
        self.file = file
        self.days = days
    }

    /// The newest first.
    public func all(now: Date = Date()) -> [Job] {
        let oldest = now.addingTimeInterval(-Double(days) * 86_400)
        let known = jobs ?? (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Job].self, from: $0) } ?? []
        let kept = known.filter { $0.at >= oldest }
        jobs = kept
        if kept.count < known.count { save() }
        return kept
    }

    /// Nil when there is nothing to keep.
    @discardableResult
    public func add(_ job: Job, now: Date = Date()) -> Bool {
        let request = pageWords(job.request, max: 400)
        // A password that was said or typed by mistake isn't kept.
        guard !request.isEmpty, MemoryStore.containsLikelySecret(job.request) == nil else { return false }
        let clean = Job(id: job.id, request: request, steps: job.steps.suffix(60).map(Self.withoutTyped), result: pageWords(job.result, max: 200), at: job.at)
        jobs = Array(([clean] + all(now: now).filter { $0.id != clean.id }).prefix(Self.most))
        save()
        return true
    }

    public func forget(_ id: String) {
        jobs = all().filter { $0.id != id }
        save()
    }

    public func forgetAll() {
        jobs = []
        try? FileManager.default.removeItem(at: file)
    }

    private func save() {
        guard let jobs, !jobs.isEmpty else { try? FileManager.default.removeItem(at: file); return }
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        PrivateFile.write(data, to: file)
    }

    /// `Type “Dear Sam, ...” in Message` becomes `Type 214 letters in Message`.
    static func withoutTyped(_ step: String) -> String {
        let words = pageWords(step, max: 300)
        guard ["Type ", "Typed ", "Typing "].contains(where: words.hasPrefix), let open = words.firstIndex(where: { "\u{201C}\"".contains($0) }),
              let close = words.lastIndex(where: { "\u{201D}\"".contains($0) }), open < close else { return words }
        // The name of the field is in quotes too, so the first closing one ends what was typed.
        let end = words[words.index(after: open)...].firstIndex { "\u{201D}\"".contains($0) } ?? close
        let count = words.distance(from: open, to: end) - 1
        return words[..<open] + "\(count) letter\(count == 1 ? "" : "s")" + words[words.index(after: end)...]
    }
}

/// A file only the owner's account can read.
enum PrivateFile {
    static func write(_ data: Data, to file: URL) {
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// How much was used today, and whether the owner's own limit is reached. Exact commands need no model, so they never count.
public struct UseToday: Codable, Sendable, Equatable {
    public static let limits = [50, 100, 200, 400]
    public static let noLimit = "No limit"

    public private(set) var day = ""
    public private(set) var requests = 0
    /// Those with a picture of the screen, which cost the most.
    public private(set) var pictures = 0

    public init() {}

    private static func day(_ now: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    public mutating func count(_ lane: Lane, now: Date = Date(), calendar: Calendar = .current) {
        turn(now, calendar)
        guard lane != .instant else { return }
        requests += 1
        if lane == .deep { pictures += 1 }
    }

    /// A new day starts at nothing.
    public mutating func turn(_ now: Date = Date(), _ calendar: Calendar = .current) {
        let today = Self.day(now, calendar)
        if today != day { self = UseToday(); day = today }
    }

    public var line: String {
        if requests == 0 { return "No requests today" }
        return "\(requests) request\(requests == 1 ? "" : "s") today" + (pictures > 0 ? ", \(pictures) with screenshots" : "")
    }

    public static var choices: [String] { [noLimit] + limits.map(name) }
    public static func name(_ limit: Int?) -> String { limit.map { "\($0) requests" } ?? noLimit }
    public static func limit(named name: String) -> Int? { limits.first { self.name($0) == name } }
    public func isOver(_ limit: Int?) -> Bool { limit.map { requests >= $0 } ?? false }
}
