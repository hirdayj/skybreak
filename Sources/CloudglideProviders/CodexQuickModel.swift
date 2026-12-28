import CloudglideCore
import Foundation
import os
import SkybreakPage

/// GPT-6 Luna through the owner's own ChatGPT login, over the same `codex app-server` as the agent, in a process of its own.
///
/// One conversation stays open and only hears what is new (`OpenSession`). After a stop or an error the next request starts a
/// new conversation with the notes from `Conversation`, so nothing of a cut-off answer can reach it.
public final class CodexQuickModel: QuickModel, @unchecked Sendable {
    public static let model = "gpt-6-luna"
    static let other = "gpt-6.2-sol"
    public let name: String
    public let firstWordLimitMs: Double

    /// What its program said the last time it didn't work, for the report. It never holds words of a request.
    private static let trouble = OSAllocatedUnfairLock<String?>(initialState: nil)
    public static var lastTrouble: String? { trouble.withLock { $0 } }
    /// What it said to our settings.
    public static var start: String? { CodexLaunch.lastNote }

    private let talk: Talk
    private let lock = NSLock()
    /// One thing at a time, in order.
    private var last: Task<Void, Never>?
    private var answering: Task<Void, Never>?

    /// `model`: Luna, or the agent's own one for big jobs in the browser.
    public init(path: String? = nil, arguments: [String]? = nil, model: String = CodexQuickModel.model,
                system: String = QuickPromptBuilder.system, shortQuestions: Bool = false) {
        talk = Talk(path: path, arguments: arguments, model: model, system: system, shortQuestions: shortQuestions)
        name = "ChatGPT " + (model == Self.model ? "Luna" : model)
        firstWordLimitMs = model == Self.model ? 6_000 : 20_000
    }

    public func warmUp() async {
        lock.withLock {
            let before = last
            last = Task { [talk] in
                await before?.value
                await talk.prepare()
            }
        }
    }

    public func finished() async { await warmUp() }

    public func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            let task = lock.withLock { () -> Task<Void, Never> in
                answering?.cancel()
                let before = last
                let task = Task { [talk] in
                    await before?.value
                    do {
                        try Task.checkCancellation()
                        try await talk.answer(prompt) { out.yield($0) }
                        out.finish()
                    } catch {
                        if !Task.isCancelled { Self.trouble.withLock { $0 = String(error.localizedDescription.prefix(200)) } }
                        out.finish(throwing: Task.isCancelled ? CancellationError() : (error as? QuickModelError) ?? QuickModelError.from(error.localizedDescription))
                    }
                }
                last = task
                answering = task
                return task
            }
            out.onTermination = { if case .cancelled = $0 { task.cancel() } }
        }
    }

    private actor Talk {
        /// Every question makes the conversation longer, and a long one is slower to read.
        private static let mostShortCharacters = 40_000
        private let path: String?
        private let arguments: [String]?
        private var model: String
        private let system: String
        private let shortQuestions: Bool
        private var server: CodexAppServerSession?
        /// The conversation `session` belongs to.
        private var thread: String?
        private var session = OpenSession()

        init(path: String?, arguments: [String]?, model: String, system: String, shortQuestions: Bool) {
            self.path = path
            self.arguments = arguments
            self.model = model
            self.system = system
            self.shortQuestions = shortQuestions
        }

        private func open() throws -> CodexAppServerSession {
            if let server { return server }
            guard let path = path ?? CancellableProcess.findExecutable("codex") else { throw QuickModelError.notInstalled }
            let made = CodexAppServerSession(codexPath: path, model: model, reasoningEffort: "low", overrideArguments: arguments,
                                             instructions: system, maxTurnsPerThread: .max)
            server = made
            return made
        }

        private func isOpen(_ server: CodexAppServerSession) async -> Bool {
            guard let thread else { return false }
            return await server.openThread == thread
        }

        func prepare() async {
            guard let server = try? open() else { return }
            if await isOpen(server), shortQuestions ? session.characters < Self.mostShortCharacters / 2 : session.staysOpen() { return }
            thread = try? await server.freshThread()
            session = OpenSession()
        }

        func answer(_ prompt: QuickPrompt, say: @escaping @Sendable (String) -> Void) async throws {
            let server = try open()
            let goesOn = await isOpen(server) && session.canTake(prompt) && (!shortQuestions || session.characters < Self.mostShortCharacters)
            if !goesOn {
                thread = nil
                thread = try await server.freshThread()
                session = OpenSession()
            }
            let words = session.next(prompt), heard = Heard()
            do {
                let result = try await server.decide(promptText: words, imageURL: nil, timeoutSeconds: 60) {
                    heard.mark()
                    say($0)
                }
                guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickModelError.unavailable }
                if !heard.any { say(result.text) }
            } catch {
                thread = nil
                // Not every account has the small one. Then the agent's own, for as long as the app runs.
                guard model == CodexQuickModel.model, !heard.any, !Task.isCancelled, CodexLaunch.lacksModel(error) else { throw error }
                model = CodexQuickModel.other
                await server.shutdown()
                self.server = nil
                try await answer(prompt, say: say)
            }
        }
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func mark() { lock.withLock { value = true } }
        var any: Bool { lock.withLock { value } }
    }
}
