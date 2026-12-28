import CloudglideCore
import Foundation

/// How far the last long script got, so that a stop in the middle loses nothing. Only the last one.
/// While it runs it is also in a file only this person can read, so that a crash or a restart loses nothing either. The file
/// goes away when the script ends, when the owner stops it, and after a day.
public final class ChoreMemory: @unchecked Sendable {
    /// One finished call of the script, with what it gave back.
    struct Call: Codable, Sendable {
        var name: String
        var input: String
        var answer: String
    }
    /// The call that was going on.
    struct Part: Codable, Sendable {
        var name: String
        var input: String
        var memory: String?
        var sign: String?
        var acted = 0
        /// Lists of rows, as JSON.
        var rows: [String] = []
        var tab: Int?
    }
    struct Job: Codable, Sendable {
        var script: String
        /// The owner's words it was written for.
        var said = ""
        var calls: [Call] = []
        var part: Part?
        var over = false
    }

    private let lock = NSLock()
    private var kept: Job?
    private var rows: (json: String, site: String)?
    private var progress: String?
    private var running = false
    private var atMs = 0.0
    /// After this nobody means it any more.
    private static let forgetMs: Double = 3_600_000

    private struct Stored: Codable {
        var job: Job
        var progress: String?
        var rows: String?
        var site: String?
        var at: Date
    }
    private static let dayS: Double = 86_400
    /// A page of rows takes a moment to write. More often than this helps nobody.
    private static let writeEveryMs: Double = 2_000
    private let file: URL?
    private let disk = DispatchQueue(label: "skybreak.long-job", qos: .utility)
    private var writtenMs = -Double.infinity
    private var writesSoon = false
    /// It was going on when the app went away, and nobody was told yet.
    private var leftOver = false

    public init(file: URL? = nil, now: Date = Date()) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        guard let was = try? JSONDecoder().decode(Stored.self, from: data), now.timeIntervalSince(was.at) < Self.dayS, now >= was.at, !was.job.over else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        kept = was.job
        progress = was.progress
        if let json = was.rows, let site = was.site { rows = (json, site) }
        atMs = MonotonicClock.nowMs()
        leftOver = true
    }

    /// Once, after a start: what to tell the owner about a job that was cut off.
    public func cutOff() -> String? {
        lock.withLock {
            guard leftOver, fresh, let kept, !kept.over else { return nil }
            leftOver = false
            return "Skybreak closed in the middle of a long job" + (progress.map { ", at \($0)" } ?? "") + ". Say \u{201C}go on\u{201D} to finish it."
        }
    }

    public func forget() {
        lock.withLock { kept = nil; rows = nil; progress = nil; running = false; leftOver = false }
        clean()
    }

    private func clean() {
        guard let file else { return }
        lock.withLock { writtenMs = -.infinity }
        disk.async { try? FileManager.default.removeItem(at: file) }
    }
    private func write() {
        guard let file else { return }
        // What comes in between two of them is written at the end of the pause, so the newest is never missing for longer than that.
        let wait: Double? = lock.withLock {
            guard running, !writesSoon else { return nil }
            writesSoon = true
            return max(0, writtenMs + Self.writeEveryMs - MonotonicClock.nowMs())
        }
        guard let wait else { return }
        disk.asyncAfter(deadline: .now() + (wait.isFinite ? wait : 0) / 1_000) { [weak self] in
            guard let self else { return }
            let what: Stored? = lock.withLock {
                writesSoon = false
                guard running, let kept else { return nil }
                writtenMs = MonotonicClock.nowMs()
                return Stored(job: kept, progress: progress, rows: rows?.json, site: rows?.site, at: Date())
            }
            if let what, let data = try? JSONEncoder().encode(what) { PrivateFile.write(data, to: file) }
        }
    }

    private var fresh: Bool { MonotonicClock.nowMs() - atMs < Self.forgetMs }

    func keep(_ chore: Job, progress: String?) {
        lock.withLock {
            kept = chore
            self.progress = progress ?? self.progress
            running = !chore.over
            leftOver = false
            atMs = MonotonicClock.nowMs()
        }
        if chore.over { clean() } else { write() }
    }
    func start() { lock.withLock { progress = nil } }
    func ended() {
        lock.withLock { running = false }
        clean()
    }
    public func keep(rows json: String, from site: String) { lock.withLock { rows = (json, site); atMs = MonotonicClock.nowMs() } }

    /// The script that didn't get to its end.
    var open: Job? { lock.withLock { fresh && kept?.over == false ? kept : nil } }
    public var lastRows: (json: String, site: String)? { lock.withLock { fresh ? rows : nil } }

    /// For the model, when the owner goes on with it.
    public func line(for request: String?) -> String? {
        lock.withLock {
            guard fresh, let kept, !kept.over, request == nil || kept.said == request || Chore.goesOn(request ?? "") else { return nil }
            return "Your long script was stopped" + (progress.map { " at \($0)" } ?? "") + ". goOn() goes on from there, kept() gives the rows it had."
        }
    }

    /// For the owner, right when they stop it. Nil when nothing long was going on.
    public func stop() -> String? {
        let said: String? = lock.withLock {
            guard running, let progress else { return nil }
            running = false
            return "Stopped at \(progress). Say \u{201C}go on\u{201D} to finish it."
        }
        if said != nil { clean() }
        return said
    }
}
