import CloudglideCore
import Foundation
import SkybreakPage

/// Haiku through the person's own Claude Code login.
///
/// One Claude Code stays open and hears everything in turn: requests, what was added while it worked, and what changed on the
/// page (`OpenSession`). A stop interrupts it and keeps it open. When it ends, grows too long or is left alone for half an
/// hour, the next request starts a fresh one with the notes from `Conversation`.
public final class ClaudeCodeQuickModel: QuickModel, @unchecked Sendable {
    public let name: String
    /// Slower to its first word than an API, because the program sits in between.
    public let firstWordLimitMs: Double

    private let path: String?
    private let arguments: [String]?
    private let model: String
    private let system: String
    /// Every question stands alone, but the program stays open for the next one, because starting it takes too long.
    private let shortQuestions: Bool
    /// Every question makes the session longer, and a long one is slower to read.
    private static let mostShortCharacters = 40_000
    private let lock = NSLock()
    /// Starting takes about a second or more, so when none is open, one is started ahead.
    private var ready: ClaudeCodeRun?
    private var current: ClaudeCodeRun?
    private var session = OpenSession()

    /// `model`: "haiku", or the agent's own one for big jobs in the browser.
    public init(path: String? = nil, arguments: [String]? = nil, model: String = "haiku", system: String = QuickPromptBuilder.system, shortQuestions: Bool = false) {
        self.path = path
        self.arguments = arguments
        self.model = model
        self.system = system
        self.shortQuestions = shortQuestions
        name = "Claude Code " + (model == "haiku" ? "Haiku" : model)
        firstWordLimitMs = model == "haiku" ? 6_000 : 20_000
    }

    deinit {
        ready?.stop()
        current?.stop()
    }

    private func start() -> ClaudeCodeRun? {
        guard let path = path ?? CancellableProcess.findExecutable("claude") else { return nil }
        return try? ClaudeCodeRun(path: path, arguments: arguments ?? [
            "-p", "--verbose", "--include-partial-messages", "--input-format", "stream-json", "--output-format", "stream-json",
            "--tools", "", "--strict-mcp-config", "--effort", "low", "--no-session-persistence", "--disable-slash-commands",
            "--system-prompt", system, "--model", model
        ])
    }

    public func warmUp() async {
        if lock.withLock({ ready?.isRunning == true || (current?.isRunning == true && (shortQuestions ? session.characters < Self.mostShortCharacters / 2 : session.staysOpen())) }) { return }
        let fresh = start()
        let old = lock.withLock { () -> ClaudeCodeRun? in
            defer { ready = fresh }
            return ready
        }
        old?.stop()
    }

    public func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        let open = lock.withLock { () -> (ClaudeCodeRun, String)? in
            if let current, current.isRunning, session.canTake(prompt), !shortQuestions || session.characters < Self.mostShortCharacters {
                return (current, session.next(prompt))
            }
            current?.stop()
            current = ready?.isRunning == true ? ready : start()
            ready = nil
            session = OpenSession()
            return current.map { ($0, session.next(prompt)) }
        }
        return AsyncThrowingStream { out in
            guard let (run, words) = open else { return out.finish(throwing: QuickModelError.notInstalled) }
            let number = run.ask(words, text: { out.yield($0) }, end: { error in
                if let error { out.finish(throwing: error) } else { out.finish() }
            })
            out.onTermination = { reason in
                if case .cancelled = reason { run.quiet(number) }
            }
        }
    }

    public func finished() async {
        let done = lock.withLock { () -> ClaudeCodeRun? in
            if current?.isRunning == true, shortQuestions || session.staysOpen() { return nil }
            defer { current = nil }
            return current
        }
        done?.stop()
        await warmUp()
    }
}

public enum QuickModelError: LocalizedError, Equatable, ModelTroubled {
    case notInstalled, noKey, badKey, busy, refused, unavailable
    /// What the company itself said, such as that the credit is gone.
    case said(ModelTrouble)

    /// From a company's own words and the number of its answer.
    static func from(_ words: String, status: Int = 0) -> QuickModelError {
        let trouble = ModelTrouble.read(words, status: status)
        return trouble == .other ? .unavailable : .said(trouble)
    }

    public var trouble: ModelTrouble {
        switch self {
        case .notInstalled: return .missing
        case .noKey, .badKey: return .wrongKey
        case .busy: return .busy
        case .refused: return .refused
        case .unavailable: return .lost
        case .said(let trouble): return trouble
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return "The agent isn't installed on this Mac."
        case .noKey: return "Add an API key first."
        case .badKey: return "The key didn't work. Check it and paste it again."
        case .busy: return "The model is busy or your limit is reached. Try again later."
        case .refused: return "The model declined the request."
        case .unavailable: return "The model didn't answer. Check your connection and login."
        case .said(let trouble): return trouble.words(agent: "")
        }
    }
}

/// One running Claude Code, talked to in JSON lines. One answer at a time, and nothing of an answer that was cut off can
/// reach the next one: whatever still comes is dropped until Claude Code says that answer has ended.
private final class ClaudeCodeRun: @unchecked Sendable {
    private struct Turn {
        let number: Int
        let message: Data
        let onText: @Sendable (String) -> Void
        let onEnd: @Sendable (Error?) -> Void
        var gotText = false
    }
    /// Most cut-off answers were at their last word anyway, so they get a moment to end by themselves.
    private static let momentMs = 100
    private static let interruptLimitMs = 1_500

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    /// The answer being heard.
    private var turn: Turn?
    /// Asked while a cut-off answer was still ending.
    private var next: Turn?
    /// Claude Code is busy with this one, heard or not.
    private var busy: Int?
    private var count = 0

    init(path: String, arguments: [String]) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        // Away from any project, so no project's instructions are read.
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        var environment = ProcessInfo.processInfo.environment
        let folders = CancellableProcess.standardSearchPaths() + (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        environment["PATH"] = folders.reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        environment["MAX_THINKING_TOKENS"] = "0"
        environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try CancellableProcess.prepareInput(input)
        try process.run()
        // Weak, so that a run nobody holds any more goes away.
        let handle = output.fileHandleForReading
        let reader = Thread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<end])
                    buffer = Data(buffer[buffer.index(after: end)...])
                    self?.read(line)
                }
            }
            self?.failed()
        }
        reader.name = "skybreak-quick-model"
        reader.start()
    }

    deinit { if process.isRunning { process.terminate() } }

    var isRunning: Bool { process.isRunning }

    func ask(_ text: String, text onText: @escaping @Sendable (String) -> Void, end onEnd: @escaping @Sendable (Error?) -> Void) -> Int {
        let object: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]
        let message = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        let (number, old, sent) = lock.withLock { () -> (Int, [Turn], Bool) in
            count += 1
            let new = Turn(number: count, message: message, onText: onText, onEnd: onEnd)
            let old = [turn, next].compactMap { $0 }
            turn = nil
            next = nil
            if busy != nil { next = new; return (count, old, true) }
            turn = new
            busy = count
            return (count, old, write(message))
        }
        for turn in old { turn.onEnd(CancellationError()) }
        if !sent { failed() }
        return number
    }

    /// Nobody listens to this answer any more. From here on not one word of it is passed on.
    func quiet(_ number: Int) {
        let stillBusy = lock.withLock { () -> Bool in
            if turn?.number == number { turn = nil }
            if next?.number == number { next = nil }
            return busy == number
        }
        guard stillBusy else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(Self.momentMs)) { [weak self] in
            guard let self, lock.withLock({ self.busy == number && self.write(Self.interrupt) }) else { return }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(Self.interruptLimitMs)) { [weak self] in
                // It doesn't listen. End it. The next request gets a new one.
                if let self, lock.withLock({ self.busy == number }) { stop() }
            }
        }
    }
    private static let interrupt = Data(#"{"type":"control_request","request_id":"stop","request":{"subtype":"interrupt"}}"#.utf8)

    func stop() {
        failed(CancellationError())
        if process.isRunning { process.terminate() }
    }

    /// Only while holding the lock, so that lines stay in order.
    private func write(_ line: Data) -> Bool {
        (try? input.fileHandleForWriting.write(contentsOf: line + Data([0x0A]))) != nil
    }

    private func failed(_ error: Error = QuickModelError.unavailable) {
        let open = lock.withLock { () -> [Turn] in
            defer { turn = nil; next = nil; busy = nil }
            return [turn, next].compactMap { $0 }
        }
        for turn in open { turn.onEnd(error) }
    }

    private func read(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = object["type"] as? String else { return }
        if type == "stream_event", let event = object["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
           let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
            let tell = lock.withLock { () -> (@Sendable (String) -> Void)? in
                turn?.gotText = true
                return turn?.onText
            }
            tell?(text)
        } else if type == "result" {
            let (ended, sent) = lock.withLock { () -> (Turn?, Bool) in
                let ended = turn
                turn = next
                next = nil
                busy = turn?.number
                return (ended, turn.map { write($0.message) } ?? true)
            }
            if object["is_error"] as? Bool == true {
                ended?.onEnd(QuickModelError.from(object["result"] as? String ?? ""))
            } else if let ended {
                if !ended.gotText, let whole = object["result"] as? String, !whole.isEmpty { ended.onText(whole) }
                ended.onEnd(nil)
            }
            if !sent { failed() }
        }
    }
}
