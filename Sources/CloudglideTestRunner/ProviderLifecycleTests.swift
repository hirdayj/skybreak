import Foundation
import CloudglideCore
import CloudglideProviders

enum ProviderLifecycleTests {
    static func process() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CancellableProcess.run(executablePath: "/usr/bin/touch", arguments: [marker.path])
        }
        do {
            _ = try await task.value
            throw TestFailure(message: "Pre-cancelled process launched")
        } catch is CancellationError {}
        try expect(!FileManager.default.fileExists(atPath: marker.path))

        // A 1 MiB write cannot fit in the pipe before the reader exits.
        do {
            _ = try await CancellableProcess.run(executablePath: "/usr/bin/true", arguments: [],
                                                  stdinData: Data(repeating: 65, count: 1 << 20))
            throw TestFailure(message: "An incomplete write was reported as successful")
        } catch ProviderError.processFailed {}
    }

    static func pipeLifetime() async throws {
        // Reading and writing more than a pipe can hold must still give back every byte.
        let text = String(repeating: "draft Δ\n", count: 65_536)
        let copy = try await CancellableProcess.run(executablePath: "/bin/cat", arguments: [], stdinData: Data(text.utf8))
        try expect(copy.exitCode == 0 && copy.stdout == text && copy.stderr.isEmpty, "Lost the end of a provider response")

        // The first program leaves both outputs open in its child. The second ignores normal termination.
        for command in ["sleep 4 & printf partial", "trap '' TERM; exec /bin/sleep 4"] {
            let clock = ContinuousClock()
            let start = clock.now
            do {
                _ = try await CancellableProcess.run(executablePath: "/bin/sh", arguments: ["-c", command], timeoutSeconds: 1)
                throw TestFailure(message: "An incomplete provider reply was accepted")
            } catch ProviderError.processFailed {}
            try expect(start.duration(to: clock.now) < .seconds(3), "Waited for a helper beyond the timeout")
        }
    }

    static func cancel() async throws {
        for useACP in [true, false] {
            let acp = ACPPersistentSession(commandPath: "/bin/sleep", commandArgs: ["5"])
            let codex = CodexAppServerSession(codexPath: "/bin/sleep", model: "test", overrideArguments: ["5"])
            let task = Task {
                if useACP {
                    _ = try await acp.prompt(systemInstructions: "", userPrompt: "test", imageBase64: "")
                } else {
                    _ = try await codex.decide(promptText: "test", imageURL: nil)
                }
            }
            try await Task.sleep(for: .milliseconds(120))
            let clock = ContinuousClock()
            let start = clock.now
            task.cancel()
            let result = await task.result
            let duration = start.duration(to: clock.now)
            await acp.shutdown()
            await codex.shutdown()
            guard case .failure(let error) = result, error is CancellationError else {
                throw TestFailure(message: "Handshake cancellation was not propagated")
            }
            try expect(duration < .seconds(1), "Cancelled initialization waited for the process")
        }
    }

    static func catalog() async throws {
        let empty = ACPProvider(agentID: "opencode", displayName: "OpenCode", commandPath: "/usr/bin/true",
                                availableModels: ["fallback/model"])
        let health = await empty.healthCheck()
        try expect(!health.available)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await empty.healthCheck()
        }.value
        try expect(!cancelled.available)
        for id in ["kimi-k2.6", "kimi-k2.7-code"] {
            let go = OpenCodeGoProvider(model: id, key: nil)
            try expectEqual(go.capabilities.defaultModel, OpenCodeGoProvider.defaultModel)
        }
        try expect(!OpenCodeGoProvider(model: "unknown", key: nil).capabilities.supportsImages)
    }

    static func http() async throws {
        let context = TurnContext(turnID: "test", taskID: 1, taskTitle: "", userInstruction: "Help",
            frame: makeFrame(jpegData: Data()), recentHistory: [], memoryContext: "", previousOutcomes: [],
            stepIndex: 0, maxSteps: 3, displayChangedSinceLastStep: false)
        let blocks = [["type": "thinking", "text": "ignored"],
                      ["type": "text", "text": #"{"actions":[],"spokenReply":"OK","done":true,"needsVerification":false}"#]]
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": blocks]]]])
        let provider = OpenAICompatibleProvider(apiKey: "test") { request in
            let data = request.httpBody ?? Data()
            try expect(!String(decoding: data, as: UTF8.self).contains("image_url"))
            try expect(request.timeoutInterval <= 40)
            return (body, 200)
        }
        let go = OpenCodeGoProvider(key: "test") { _ in (body, 200) }
        try expectEqual(try await provider.decide(context: context).spokenReply, "OK")
        try expectEqual(try await go.decide(context: context).spokenReply, "OK")
        let limited = OpenCodeGoProvider(key: "test") { _ in (Data("private".utf8), 429) }
        let engine = TurnEngine(provider: limited, screen: FakeScreenCapture(frames: [makeFrame()]),
                                desktop: FakeDesktopExecutor(), memory: try MemoryStore(databasePath: ":memory:"))
        let outcome = await engine.submitInstruction("Review the screen")
        try expect(!outcome.succeeded)
        try expectEqual(outcome.finalReply, OpenCodeGoProvider.Failure.busy.localizedDescription)
        // The same number means a busy minute, an empty account or a used up plan. Only the first is worth another try.
        for (words, trouble) in [("Rate limit reached for requests", ModelTrouble.busy), ("You exceeded your current quota", .noCredit)] {
            do { _ = try await OpenAICompatibleProvider(apiKey: "test") { _ in (Data(words.utf8), 429) }.decide(context: context) } catch {
                try expectEqual(ModelTrouble.of(error), trouble, words)
            }
        }
        for (words, trouble) in [("Rate limit reached for requests", ModelTrouble.busy), ("Weekly limit reached", .limit)] {
            do { _ = try await OpenCodeGoProvider(key: "test") { _ in (Data(words.utf8), 429) }.decide(context: context) } catch {
                try expectEqual(ModelTrouble.of(error), trouble, words)
            }
        }
        try expectEqual(ModelTrouble.of(DirectAPIError.invalidKey(.gemini)), .wrongKey)
        for code in [302, 401, 403, 429, 500] {
            let bad = OpenAICompatibleProvider(apiKey: "test") { _ in (Data("sensitive response".utf8), code) }
            do {
                _ = try await bad.decide(context: context)
                throw TestFailure(message: "HTTP failure treated as success")
            } catch let error as UserFacingProviderError {
                try expect(!error.localizedDescription.contains("sensitive response"))
            }
        }
    }
}
