import CloudglideUI
import Foundation
import CloudglideCore
import CloudglideProviders
import CloudglideMacOS
import SkybreakPage

// MARK: - Lightweight Assertion Harness (works on macOS CommandLineTools without full Xcode/XCTest)

struct TestFailure: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func expect(_ condition: Bool, _ message: String = "Assertion failed", file: String = #fileID, line: Int = #line) throws {
    if !condition {
        throw TestFailure(message: "\(file):\(line) - \(message)")
    }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
    if a != b {
        throw TestFailure(message: "\(file):\(line) - Expected \(b), got \(a). \(message)")
    }
}

func expectApprox(_ a: Double, _ b: Double, accuracy: Double, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
    if abs(a - b) > accuracy {
        throw TestFailure(message: "\(file):\(line) - Expected \(b) +/- \(accuracy), got \(a). \(message)")
    }
}

// MARK: - Tests

@main
struct CloudglideTestRunner {
    static func main() async {
        startClean()
        if CommandLine.arguments.contains(MadeUpWindow.argument) { return await MadeUpWindow.run() }
        if CommandLine.arguments.contains(MadeUpQuestion.argument) { return await MadeUpQuestion.run() }
        if CommandLine.arguments.contains(IslandClicks.argument) { return await runIsland() }
        if CommandLine.arguments.contains(QuitsWithWindowsOpen.argument) { return await runQuit() }
        await APIKeyKeychainStore.$disableKeychainReads.withValue(true) { await runSuite() }
    }

    /// Nothing of the app that is on this Mac too. What a test starts has the same folder.
    private static func startClean() {
        guard getenv("SKYBREAK_SUPPORT") == nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-tests", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        setenv("SKYBREAK_SUPPORT", folder.path, 1)
    }

    static func runSuite() async {
        // Only the test program's own settings. On a Mac that runs them again and again, the last run would still be known.
        for key in UserDefaults.standard.dictionaryRepresentation().keys { UserDefaults.standard.removeObject(forKey: key) }
        // Off here, or every app a test makes would switch the microphone on by itself. What is on for people is tested with it.
        UserDefaults.standard.register(defaults: [WakeWord.alwaysKey: false])
        var suite: [(String, () async throws -> Void)] = [
            ("Broken provider input and pre-launch cancellation", ProviderLifecycleTests.process),
            ("Provider pipes drain completely and stop waiting for inherited descriptors", ProviderLifecycleTests.pipeLifetime),
            ("Cancel pending Codex and ACP initialization", ProviderLifecycleTests.cancel),
            ("OpenCode health and retired Go models", ProviderLifecycleTests.catalog),
            ("Text-only requests, block replies and API errors", ProviderLifecycleTests.http),
            ("Voice model download streams off the main thread and resumes", { try await VoiceModelDownloadTests.runAll() }),
            ("OpenRouter, Claude and Gemini API connections", { try await DirectAPITests.runAll() }),
            ("OpenCode Go subscription and visual requests", { try await OpenCodeGoTests.runAll() }),
            ("Spanish local commands and URL encoding", testLocal),
            ("Installed app names, localization and ambiguity", { try await InstalledApplicationIndexTests.runAll() }),
            ("YouTube intents & BrowserLauncher", { try await BrowserLauncherTests.runAll() }),
            ("Pointer trajectory across displays", { try await PointerTrajectoryTests.runAll() }),
            ("Drag gesture timing, file drops and drag prompt", { try await DragAndDropTests.runAll() }),
            ("TurnEngine cross-app reliability & replanning", { try await TurnEngineReliabilityTests.runAll() }),
            ("Interruption during cursor movement", testCursorStop),
            ("Input waits for the pointer glide and never dispatches mid-flight", testInputWaitsForPointerGlide),
            ("Interruption during the pointer glide never presses", testCursorStopDuringGlide),
            ("A streamed click runs once even when the UI is slow to show it", testStreamedClickRunsOnce),
            ("Interrupting a streamed click mid-glide stops it before any press", testStreamedGlideStopsOnInterrupt),
            ("Multi-display & Retina coordinate mapping", EngineTests.testMultiDisplayCoordinateMapping),
            ("SafetyPolicy & InputStateLedger release", EngineTests.testSafetyPolicyAndInputLedgerRelease),
            ("ConfirmationIntentClassifier zero-token bilingual approval & safety", EngineTests.testConfirmationIntentClassifier),
            ("MemoryStore durability, FTS5 search, secret guard & restart recovery", EngineTests.testMemoryStorePersistenceAndRestartRecovery),
            ("Barge-in cancellation prevents late actions & releases inputs", EngineTests.testBargeInCancellationPreventsLateActions),
            ("Preempting in-flight turn with new user instruction", EngineTests.testPreemptionByNewInstruction),
            ("FrameFence rejects stale/mutated screen and triggers re-observation", EngineTests.testStaleFrameRejectionTriggersReobservation),
            ("Expired frame up to 25s revalidates when fresh capture strictly matches", EngineTests.testExpiredFrameRevalidationSucceedsWithin25s),
            ("Expired frame revalidation re-observes on any changed or missing detail", EngineTests.testExpiredFrameRevalidationReobservesOnAnyDetailChange),
            ("Expired frame beyond 25s ceiling is rejected even when screen is unchanged", EngineTests.testLongExpiredFrameStillCountsWhenNothingChanged),
            ("Decision frame uses latestFrame only at turn start under 250ms", EngineTests.testDecisionFrameAcquisitionUsesLatestOnlyAtStartUnder250ms),
            ("Verification capture failure and action failure never succeed or repeat clicks", EngineTests.testVerificationCaptureFailureAndActionFailureNeverSucceedOrRepeatClicks),
            ("Immediate cancellation during verification settle wait", EngineTests.testImmediateCancellationDuringVerification),
            ("Consequential action confirmation gating blocks denied actions", EngineTests.testConsequentialActionDeniedByUserIsBlocked),
            ("Consequential action cancelled while awaiting confirmation", EngineTests.testConsequentialActionCancelledWhileAwaitingConfirmation),
            ("Out-of-turn and mismatched confirmation approvals are rejected", EngineTests.testOutOfTurnAndMismatchedConfirmationRejected),
            ("Early confirmation approval before continuation registration succeeds", EngineTests.testEarlyConfirmationBeforeContinuationSucceeds),
            ("Frame revalidation after confirmation approval blocks mutated screen", EngineTests.testFrameRevalidationAfterConfirmationApproval),
            ("DesktopRequest parsing and risky action guards", testDesktopRequestParsingAndSafety),
            ("DecisionPrompt JSON parser & LatencySummary p50/p95", testDecisionParsingAndLatencyMetrics),
            ("ACP JSON-RPC 2.0 stdio protocol round-trip with test double", testACPRoundTrip),
            ("CodexAppServerSession JSON-RPC warm thread reuse & ultrafast tier", testCodexAppServerWarmReuse),
            ("CodexAppServerSession cancellation sends turn/interrupt", testCodexAppServerInterruptOnCancel),
            ("ClaudePersistentSession warm stream-json multi-turn reuse", testClaudePersistentWarmReuse),
            ("ACPPersistentSession warm session/new multi-turn reuse", testACPPersistentWarmReuse),
            ("ACP auth, mode/model config, thought filtering & usage parsing", testACPSubscriptionsAuthConfigAndThoughtFiltering),
            ("StreamingDecisionParser & TurnEngine live streaming dispatch overlap", testStreamingActionDispatchStartsBeforeTurnCompletes),
            ("SpeechVADEngine rejects background noise/clicks while preserving natural pauses", testSpeechVADNoiseRejectionAndNaturalPauses),
            ("Speculative intent prediction, preparation and ordering", { try await SpeculativeIntentTests.runAll() }),
            ("DecisionPrompt parses Spanish & English annotation requests", testAnnotationDecisionParsing),
            ("StrokeTrajectory Catmull-Rom splines & drawPath JSON/streaming parser", testStrokeTrajectoryAndDrawPathParsing),
            ("TurnEngine multi-stroke canvas drawPath continuity & app-switch guard", testMultiStrokeCanvasDrawingContinuity),
            ("Annotations complete in 1 turn, accumulate inline & support multi-stroke freehand", testAnnotationNoLoopAndMultiStroke),
            ("InputController key chord aliases, move fallback & safe move replan", testKeyChordsAndMoveRecovery),
            ("OnboardingEvaluator Flow A auto-detect, Flow B manual fallback & credential redaction", testOnboardingFlowsAndCredentialRedaction),
            ("SafetyPolicy reduces friction on explicit routine sends while blocking accidental drafts & high-impact actions", testRoutineSendConfirmationPolicy),
            ("LocalVoiceModelOption catalog (Cohere 2 default + Parakeet/Whisper/Moonshine) & OpenAI API registry", testVoiceCatalogAndOpenAIRegistry),
            ("Zero-latency native findInPage & OS keyboard shortcuts parsing", testNativeFindInPageAndKeyboardShortcuts),
            ("Patience waits when speech sounds unfinished", testPatienceWaitsForUnfinishedSpeech),
            ("Half a sentence is never acted on", testOnlyTheBeginning),
            ("Quiet and short speech is heard, rooms are not", testHearsQuietAndShortSpeech),
            ("Speech split by a pause is joined", testSplitSpeechIsJoined),
            ("Speech during a task stops, changes or queues", testSpeechDuringATask),
            ("A follow-up stands on its own", testFollowUpsStandOnTheirOwn),
            ("Asking can be turned off, password apps stay blocked", testAskingCanBeTurnedOff),
            ("Words in a language the owner doesn't speak are heard again", { try VoiceModelTests.heardAgain() }),
            ("A new voice model takes over when it is ready, not before", { try await VoiceModelTests.keepsListening() }),
            ("The first voice model knows the Mac's language", VoiceModelTests.firstChoice)
        ] + skybreakPageTests + listenerTests + browserHandsTests + agentBrowserTests + engineRepairTests + skybreakBrowserTests + updateTests + islandPlaceTests + hearingTests + rememberingTests + appPageTests + macAppTests + sameTasksTests + islandTests + auditTests + ownSoundTests + microphoneTests + liveWritingTests + wakeWordTests + smarterTests
        // With a real browser open, only the test that uses it.
        if ProcessInfo.processInfo.environment["SKYBREAK_E2E_BASE"] != nil { suite = skybreakBrowserTests }
        if let both = ProcessInfo.processInfo.environment["SKYBREAK_UPDATE"] { suite = [("Updates: from an older version to this one and back, with the real apps", { try await tryRealUpdate(both) })] }
        if let both = ProcessInfo.processInfo.environment["SKYBREAK_OFFICIAL_APP"] { suite = [("Updates: the official app looks in the public repo, without a key", { try await tryOfficial(both) })] }
        if ProcessInfo.processInfo.environment["SKYBREAK_VOICES"] != nil { suite = VoiceModelTests.all }
        if ProcessInfo.processInfo.environment["SKYBREAK_HEARING"] != nil { suite = HearingBench.all }
        if ProcessInfo.processInfo.environment["SKYBREAK_PICTURES"] != nil { suite = islandPictures }
        if ProcessInfo.processInfo.environment["SKYBREAK_APPS"] != nil { suite = realAppTests }
        if ProcessInfo.processInfo.environment["SKYBREAK_CONNECT"] != nil { suite = connectTests }
        if ProcessInfo.processInfo.environment["SKYBREAK_ISLAND"] != nil { suite = islandInMotion + everyWay + [("The pointer and the keys in a real app, TextEdit", testPointerInTextEdit), ("Light and quiet, at rest and at work", testLightAndQuiet), ("Clicks on the island", testIslandClicks), ("Who gets the keys", testIslandKeys)] }
        if ProcessInfo.processInfo.environment["SKYBREAK_CHATGPT"] != nil { suite = realChatGPTTests }

        print("=== Skybreak Automated Test Suite (\(suite.count) tests) ===")
        var passed = 0
        var failed = 0
        setvbuf(stdout, nil, _IOLBF, 0)
        FreezeWatch().start()

        for (name, fn) in suite {
            let t0 = MonotonicClock.nowMs()
            let clock = HangClock(name, seconds: suite.count > 10 ? 45 : 300)
            defer { clock.stop() }
            do {
                try await fn()
                let ms = MonotonicClock.nowMs() - t0
                print("  [PASS] \(name) (\(String(format: "%.1f", ms)) ms)")
                passed += 1
            } catch {
                let ms = MonotonicClock.nowMs() - t0
                print("  [FAIL] \(name) (\(String(format: "%.1f", ms)) ms): \(error.localizedDescription)")
                failed += 1
            }
        }

        print("\nSummary: \(passed)/\(suite.count) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    static func testLocal() async throws {
        try expectEqual(LocalIntent.parse("¡Hey, ábreme Spotify!"), .launch("Spotify"))
        try expectEqual(LocalIntent.parse("Abra YouTube."), .youtube(""))
        try expectEqual(LocalIntent.parse("Abre mi youtube y abre karol g"), .youtube("karol g"))
        try expectEqual(LocalIntent.parse("Busca R&B en YouTube"), .youtube("R&B"))
        try expectEqual(LocalIntent.youtubeURL(query: "a+b & c").absoluteString, "https://www.youtube.com/results?search_query=a%2Bb%20%26%20c")
        try expectEqual(LocalIntent.parse("abre /tmp/demo"), nil)
        try expectEqual(LocalIntent.parse("abre Spotify; echo hola"), nil)
        try expectEqual(LocalIntent.parse("señala el cursor"), .locatePointer)
    }

    /// The owner moves the mouse after the pointer is ready and before the click. An exact moment, not a guess with a timer.
    private actor InterruptedDesktop: DesktopToolExecutor {
        private(set) var executed = 0
        private(set) var asked = 0
        private var interrupt: (@Sendable () async -> Void)?
        func interrupted(by action: @escaping @Sendable () async -> Void) { interrupt = action }
        func preparePointer(for action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> Bool {
            asked += 1
            await interrupt?()
            return false
        }
        func execute(action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> ActionOutcome {
            executed += 1
            return ActionOutcome(actionID: action.id, kind: action.kind, succeeded: true, detail: "Executed", durationMs: 1)
        }
        func releaseAllHeldInputs() async {}
    }

    static func testCursorStop() async throws {
        let desktop = InterruptedDesktop()
        let provider = ScriptedModelProvider(decisions: [ModelDecision(spokenReply: "", actions: [DesktopAction(kind: .click, x: 120, y: 200)], done: true)])
        let engine = TurnEngine(provider: provider, screen: FakeScreenCapture(frames: [makeFrame(seq: 1)]), desktop: desktop, memory: try MemoryStore(databasePath: ":memory:"))
        await desktop.interrupted { await engine.notifyPhysicalUserInput() }
        let result = await engine.submitInstruction("Click")
        try expect(result.cancelled)
        try expectEqual(await desktop.asked, 1)
        try expectEqual(await desktop.executed, 0)
    }

    static func testInputWaitsForPointerGlide() async throws {
        for (kind, glides) in [(DesktopActionKind.click, true), (.doubleClick, true), (.rightClick, true), (.move, true), (.scroll, false)] {
            let desktop = GlidingDesktopExecutor(glideNs: 160_000_000)
            let action = DesktopAction(kind: kind, x: 120, y: 200)
            let provider = ScriptedModelProvider(decisions: [ModelDecision(spokenReply: "", actions: [action], done: true)])
            let engine = TurnEngine(provider: provider, screen: FakeScreenCapture(frames: [makeFrame(seq: 1)]), desktop: desktop, memory: try MemoryStore(databasePath: ":memory:"))
            let result = await engine.submitInstruction("Act once")
            try expect(!result.cancelled)
            let log = await desktop.log
            try expectEqual(Array(log.prefix(2)), ["prepare:\(kind.rawValue)", "execute:\(kind.rawValue)"])
            guard let prepared = await desktop.glideFinishedAtMs.first, let executed = await desktop.executedAtMs.first else {
                throw TestFailure(message: "Missing timing for \(kind.rawValue)")
            }
            try expect(executed >= prepared, "Input must follow the completed glide")
            if glides {
                try expect(executed - prepared < 150, "A completed glide must not add the fixed dwell (\(kind.rawValue))")
            } else {
                try expect(executed - prepared >= 55, "Actions without a glide keep the fixed dwell (\(kind.rawValue))")
            }
        }
    }

    static func testCursorStopDuringGlide() async throws {
        let desktop = GlidingDesktopExecutor(glideNs: 2_000_000_000)
        let provider = ScriptedModelProvider(decisions: [ModelDecision(spokenReply: "", actions: [DesktopAction(kind: .click, x: 120, y: 200)], done: true)])
        let engine = TurnEngine(provider: provider, screen: FakeScreenCapture(frames: [makeFrame(seq: 1)]), desktop: desktop, memory: try MemoryStore(databasePath: ":memory:"))
        let turn = Task { await engine.submitInstruction("Click") }
        try await waitUntil { await desktop.glideStarted }
        await engine.notifyPhysicalUserInput()
        try expect(await turn.value.cancelled)
        try expectEqual(await desktop.log, ["prepare:click", "glide-cancelled"])
    }

    /// Streams one click chunk from a detached task, as the subscription providers do, and
    /// returns the final decision before the UI has finished presenting the streamed action.
    private final class FireAndForgetClickProvider: ModelProvider, @unchecked Sendable {
        let holdDecisionMs: Int
        init(holdDecisionMs: Int) { self.holdDecisionMs = holdDecisionMs }
        var capabilities: ProviderCapabilities {
            ProviderCapabilities(
                providerID: "fire-and-forget-double", displayName: "Fire and forget double", authMode: .subscriptionCLI,
                streamingAudioInput: false, streamingAudioOutput: false, streamingVideoInput: false,
                supportsImages: true, supportsTools: true, supportsStructuredOutput: true, supportsCancellation: true,
                recommendedPipeline: .hybridProgressiveCascaded, defaultModel: "double", availableModels: ["double"], notes: "Test double"
            )
        }
        func healthCheck() async -> ProviderHealth {
            ProviderHealth(providerID: "fire-and-forget-double", available: true, reason: "OK", capabilities: capabilities)
        }
        func decide(context: TurnContext) async throws -> ModelDecision {
            try await decideStreaming(context: context, onChunk: { _ in })
        }
        func decideStreaming(context: TurnContext, onChunk: @escaping @Sendable (StreamingDecisionChunk) async -> Void) async throws -> ModelDecision {
            let action = DesktopAction(id: "streamed-click", kind: .click, x: 120, y: 200, reason: "Click once")
            Task { await onChunk(.action(action, index: 0)) }
            try await Task.sleep(for: .milliseconds(holdDecisionMs))
            return ModelDecision(spokenReply: "", actions: [action], needsVerification: false, done: true)
        }
    }

    private struct SlowActionStartListener: TurnEventListener {
        func onEvent(_ event: TurnEvent) async {
            if case .actionStarted = event { try? await Task.sleep(for: .milliseconds(120)) }
        }
    }

    static func testStreamedClickRunsOnce() async throws {
        let desktop = GlidingDesktopExecutor(glideNs: 20_000_000)
        let engine = TurnEngine(provider: FireAndForgetClickProvider(holdDecisionMs: 5), screen: FakeScreenCapture(frames: [makeFrame(seq: 1)]),
                                desktop: desktop, memory: try MemoryStore(databasePath: ":memory:"), config: TurnEngineConfig(verificationSettleMs: 0))
        _ = await engine.addListener(SlowActionStartListener())
        _ = await engine.submitInstruction("Click once")
        let executions = await desktop.log.filter { $0.hasPrefix("execute:") }
        try expectEqual(executions, ["execute:click"], "The streamed click must run exactly once")
    }

    static func testStreamedGlideStopsOnInterrupt() async throws {
        let desktop = GlidingDesktopExecutor(glideNs: 2_000_000_000)
        let engine = TurnEngine(provider: FireAndForgetClickProvider(holdDecisionMs: 50), screen: FakeScreenCapture(frames: [makeFrame(seq: 1)]),
                                desktop: desktop, memory: try MemoryStore(databasePath: ":memory:"), config: TurnEngineConfig(verificationSettleMs: 0))
        let turn = Task { await engine.submitInstruction("Click once") }
        try await waitUntil { await desktop.glideStarted }
        // Let the decision return so the loop is waiting on the streamed execution, not the provider.
        try await Task.sleep(for: .milliseconds(150))
        _ = await engine.interrupt(reason: "Stop")
        try await waitUntil { await desktop.log.contains("glide-cancelled") }
        try expect(await turn.value.cancelled)
        try expect(!(await desktop.log.contains("execute:click")), "No press may follow an interrupted glide")
    }

    private static func waitUntil(timeoutMs: Int = 3_000, _ condition: () async -> Bool) async throws {
        let deadline = MonotonicClock.nowMs() + Double(timeoutMs)
        while !(await condition()) {
            guard MonotonicClock.nowMs() < deadline else { throw TestFailure(message: "Timed out waiting for the condition") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func testDesktopRequestParsingAndSafety() async throws {
        try expectEqual(
            DesktopRequest.parse("pulsa el botón 7"),
            .click(target: "7", hint: .button)
        )
        try expectEqual(
            DesktopRequest.parse("escribe Hola mundo"),
            .typeText("Hola mundo")
        )

        // Direct send/delete or submit/compound instructions must not execute directly.
        try expectEqual(DesktopRequest.parse("envía el correo"), nil)
        try expectEqual(DesktopRequest.parse("borra el archivo"), nil)
        try expectEqual(DesktopRequest.parse("escribe Hola mundo y envíalo"), nil)
        try expectEqual(DesktopRequest.parse("pulsa el botón 7 y borra todo"), nil)
        try expectEqual(DesktopRequest.parse("no pulses el botón 7"), nil)

        // Risky click guard must block direct send/delete clicks and allow benign button clicks.
        let benignRisk = DesktopRequest.riskyClickReason(
            userText: "pulsa el botón 7",
            controlLabels: ["7"],
            windowTitle: "Calculadora",
            dialogTexts: [],
            windowRole: "AXWindow",
            windowSubrole: "AXStandardWindow"
        )
        try expectEqual(benignRisk, nil, "Benign button '7' should not be flagged as risky")

        let sendRisk = DesktopRequest.riskyClickReason(
            userText: "pulsa Enviar",
            controlLabels: ["Enviar"],
            windowTitle: "Nuevo mensaje",
            dialogTexts: [],
            windowRole: "AXWindow",
            windowSubrole: "AXStandardWindow"
        )
        try expect(sendRisk != nil, "Send control must be blocked from direct execution")

        let deleteRisk = DesktopRequest.riskyClickReason(
            userText: "pulsa el botón Borrar",
            controlLabels: ["Borrar"],
            windowTitle: "Documentos",
            dialogTexts: [],
            windowRole: "AXWindow",
            windowSubrole: "AXStandardWindow"
        )
        try expect(deleteRisk != nil, "Delete control must be blocked from direct execution")

        let dialogDeleteRisk = DesktopRequest.riskyClickReason(
            userText: "pulsa Aceptar",
            controlLabels: ["Aceptar"],
            windowTitle: "Confirmar",
            dialogTexts: ["¿Eliminar archivo definitivamente?"],
            windowRole: "AXSheet",
            windowSubrole: "AXDialog"
        )
        try expect(dialogDeleteRisk != nil, "Generic confirm button in delete dialog must be blocked")
    }

    static func testDecisionParsingAndLatencyMetrics() async throws {
        let raw = """
        ```json
        {
          "taskTitle": "Open Notes",
          "spokenReply": "Opening TextEdit now.",
          "statusLabel": "Opening TextEdit",
          "actions": [
            {"kind": "openApp", "appName": "TextEdit", "reason": "Launch editor"},
            {"kind": "typeText", "text": "Hello", "reason": "Write greeting"}
          ],
          "annotations": [
            {"kind": "targetRing", "point": {"x": 200, "y": 150}, "label": "Composer", "colorHex": "#38BDF8", "ttlSeconds": 5.0}
          ],
          "memoryUpdates": [
            {"scope": "preference", "key": "editor", "value": "TextEdit"}
          ],
          "needsVerification": true,
          "done": false
        }
        ```
        """
        let decision = try DecisionPrompt.parseDecision(from: raw)
        try expectEqual(decision.taskTitle, "Open Notes")
        try expectEqual(decision.actions.count, 2)
        try expectEqual(decision.annotations.count, 1)
        try expectEqual(decision.memoryUpdates.count, 1)
        try expect(decision.needsVerification)
        try expect(!decision.done)

        let systemPrompt = DecisionPrompt.buildSystemInstructions()
        try expect(systemPrompt.contains("concise English"), "System prompt must require English UI outputs")
        try expect(systemPrompt.contains("literally"), "System prompt must preserve user-requested typed text literally")
        try expect(!systemPrompt.contains("Spanish status"), "System prompt must not request Spanish status labels")
        try expect(systemPrompt.contains("Answer in the user's language"), "Conversational replies must follow the user’s language")
        try expect(!systemPrompt.contains("Spanish action label"), "System prompt must not request Spanish action labels")

        let summary = LatencySummary.compute(from: [10, 20, 30, 40, 50, 60, 70, 80, 90, 100])
        try expectEqual(summary.count, 10)
        try expectEqual(summary.p50Ms, 50.0)
        try expectEqual(summary.p95Ms, 100.0)
        try expectEqual(summary.meanMs, 55.0)
    }

    static func testACPRoundTrip() async throws {
        // Launch a minimal Python mock ACP stdio server to verify initialize -> session/new -> session/prompt JSON-RPC 2.0
        let mockScript = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-acp-\(UUID().uuidString).py")
        let py = """
        import sys, json
        for line in sys.stdin:
            msg = json.loads(line)
            mid = msg.get("id")
            m = msg.get("method")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1}}), flush=True)
            elif m == "session/new":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"sess-42"}}), flush=True)
            elif m == "session/prompt":
                payload = json.dumps({"spokenReply":"ACP reply ok","statusLabel":"Ready","actions":[],"annotations":[],"memoryUpdates":[],"needsVerification":False,"done":True})
                print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess-42","update":{"content":{"type":"text","text":payload}}}}), flush=True)
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}}), flush=True)
                break
        """
        try py.write(to: mockScript, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: mockScript) }

        let pythonBin = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
        let acp = ACPProvider(agentID: "mock", displayName: "Mock ACP", commandPath: pythonBin, commandArgs: [mockScript.path])
        let ctx = TurnContext(
            turnID: "t1", taskID: 1, taskTitle: "ACP Test", userInstruction: "Say hello",
            frame: makeFrame(seq: 1), recentHistory: [], memoryContext: "", previousOutcomes: [],
            stepIndex: 0, maxSteps: 1, displayChangedSinceLastStep: false
        )
        let dec = try await acp.decide(context: ctx)
        try expectEqual(dec.spokenReply, "ACP reply ok")
        try expect(dec.done)
    }

    static func testCodexAppServerWarmReuse() async throws {
        let mockScript = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-codex-appserver-\(UUID().uuidString).py")
        let logFile = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-codex-log-\(UUID().uuidString).jsonl")
        let py = """
        import sys, json
        log_path = sys.argv[1]
        turn_idx = 0
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            with open(log_path, "a") as lf:
                lf.write(json.dumps(msg) + "\\n")
            mid = msg.get("id")
            m = msg.get("method")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"userAgent":"mock"}}), flush=True)
            elif m == "thread/start":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"thread":{"id":"thr-warm-1"}}}), flush=True)
            elif m == "turn/start":
                turn_idx += 1
                tid = f"turn-{turn_idx}"
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"turn":{"id":tid}}}), flush=True)
                payload = json.dumps({
                    "spokenReply": f"Warm turn {turn_idx}",
                    "statusLabel": "Ready",
                    "actions": [],
                    "annotations": [{"kind":"highlightBox","rect":{"x":10,"y":20,"width":200,"height":80},"label":"Focus","colorHex":"#38BDF8","ttlSeconds":5}],
                    "memoryUpdates": [],
                    "needsVerification": False,
                    "done": True
                })
                print(json.dumps({"jsonrpc":"2.0","method":"item/agentMessage/delta","params":{"delta":payload}}), flush=True)
                print(json.dumps({"jsonrpc":"2.0","method":"thread/tokenUsage/updated","params":{"tokenUsage":{"last":{"inputTokens":500,"cachedInputTokens":400,"outputTokens":40}}}}), flush=True)
                print(json.dumps({"jsonrpc":"2.0","method":"turn/completed","params":{"turn":{"id":tid,"status":"completed"}}}), flush=True)
        """
        try py.write(to: mockScript, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: mockScript)
            try? FileManager.default.removeItem(at: logFile)
        }

        let pythonBin = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
        let session = CodexAppServerSession(
            codexPath: pythonBin,
            model: "gpt-6.2-sol",
            reasoningEffort: "low",
            serviceTier: "ultrafast",
            overrideArguments: [mockScript.path, logFile.path]
        )
        defer { Task { await session.shutdown() } }

        let r1 = try await session.decide(promptText: "First prompt", imageURL: nil, timeoutSeconds: 5.0)
        let r2 = try await session.decide(promptText: "Second prompt", imageURL: nil, timeoutSeconds: 5.0)

        let d1 = try DecisionPrompt.parseDecision(from: r1.text)
        let d2 = try DecisionPrompt.parseDecision(from: r2.text)
        try expectEqual(d1.spokenReply, "Warm turn 1")
        try expectEqual(d2.spokenReply, "Warm turn 2")
        try expectEqual(d1.annotations.count, 1)
        try expectEqual(r2.usage?.cachedInputTokens, 400)

        let logLines = (try String(contentsOf: logFile, encoding: .utf8))
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let threadStarts = logLines.filter { ($0["method"] as? String) == "thread/start" }
        let turnStarts = logLines.filter { ($0["method"] as? String) == "turn/start" }
        try expectEqual(threadStarts.count, 1, "Persistent session must reuse a single warm thread across turns")
        try expectEqual(turnStarts.count, 2)
        let tier = (turnStarts.first?["params"] as? [String: Any])?["serviceTier"] as? String
        try expectEqual(tier, "ultrafast", "gpt-6.2-sol must request ultrafast serviceTier")
    }

    static func testCodexAppServerInterruptOnCancel() async throws {
        let mockScript = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-codex-cancel-\(UUID().uuidString).py")
        let logFile = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-codex-cancel-log-\(UUID().uuidString).jsonl")
        let py = """
        import sys, json
        log_path = sys.argv[1]
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            with open(log_path, "a") as lf:
                lf.write(json.dumps(msg) + "\\n")
            mid = msg.get("id")
            m = msg.get("method")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"userAgent":"mock"}}), flush=True)
            elif m == "thread/start":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"thread":{"id":"thr-cancel"}}}), flush=True)
            elif m == "turn/start":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"turn":{"id":"turn-slow"}}}), flush=True)
            elif m == "turn/interrupt":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{}}), flush=True)
                break
        """
        try py.write(to: mockScript, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: mockScript)
            try? FileManager.default.removeItem(at: logFile)
        }

        let pythonBin = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
        let session = CodexAppServerSession(
            codexPath: pythonBin,
            model: "gpt-6.2-sol",
            overrideArguments: [mockScript.path, logFile.path]
        )
        defer { Task { await session.shutdown() } }

        let task = Task {
            try await session.decide(promptText: "Long slow prompt", imageURL: nil, timeoutSeconds: 10.0)
        }
        try await Task.sleep(for: .milliseconds(160))
        task.cancel()

        var threwCancel = false
        do {
            _ = try await task.value
        } catch is CancellationError {
            threwCancel = true
        } catch ProviderError.cancelled {
            threwCancel = true
        }
        try expect(threwCancel, "Cancelling decide() must throw CancellationError or ProviderError.cancelled")
        try await Task.sleep(for: .milliseconds(80))
        let logText = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        try expect(logText.contains("\"turn/interrupt\""), "Cancelling active turn must send turn/interrupt over JSON-RPC")
    }

    static func testClaudePersistentWarmReuse() async throws {
        let mockScript = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-claude-stream-\(UUID().uuidString).py")
        let py = """
        import sys, json
        idx = 0
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            _ = json.loads(line)
            idx += 1
            payload = json.dumps({
                "spokenReply": f"Claude warm {idx}",
                "statusLabel": "Ready",
                "actions": [],
                "annotations": [],
                "memoryUpdates": [],
                "needsVerification": False,
                "done": True
            })
            print(json.dumps({
                "type": "result",
                "is_error": False,
                "result": payload,
                "usage": {"input_tokens": 300, "cache_read_input_tokens": 250 if idx > 1 else 0, "output_tokens": 30}
            }), flush=True)
        """
        try py.write(to: mockScript, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: mockScript) }

        let pythonBin = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
        let session = ClaudePersistentSession(claudePath: pythonBin, model: "sonnet", overrideArguments: [mockScript.path])
        defer { Task { await session.shutdown() } }

        let r1 = try await session.sendTurn(userText: "One", imageBase64: "AA==", timeoutSeconds: 5.0)
        let r2 = try await session.sendTurn(userText: "Two", imageBase64: "AA==", timeoutSeconds: 5.0)
        try expectEqual(try DecisionPrompt.parseDecision(from: r1.text).spokenReply, "Claude warm 1")
        try expectEqual(try DecisionPrompt.parseDecision(from: r2.text).spokenReply, "Claude warm 2")
        try expectEqual(r2.usage?.cachedInputTokens, 250)
    }

    static func testACPPersistentWarmReuse() async throws {
        let mockScript = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-acp-warm-\(UUID().uuidString).py")
        let logFile = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-acp-warm-log-\(UUID().uuidString).jsonl")
        let py = """
        import sys, json
        log_path = sys.argv[1]
        turn = 0
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            with open(log_path, "a") as lf:
                lf.write(json.dumps(msg) + "\\n")
            mid = msg.get("id")
            m = msg.get("method")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1}}), flush=True)
            elif m == "session/new":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"warm-acp-1"}}), flush=True)
            elif m == "session/prompt":
                turn += 1
                payload = json.dumps({"spokenReply":f"ACP warm {turn}","statusLabel":"Ready","actions":[],"annotations":[],"memoryUpdates":[],"needsVerification":False,"done":True})
                print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"warm-acp-1","update":{"content":{"type":"text","text":payload}}}}), flush=True)
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}}), flush=True)
        """
        try py.write(to: mockScript, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: mockScript)
            try? FileManager.default.removeItem(at: logFile)
        }

        let pythonBin = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
        let provider = ACPProvider(agentID: "mock-warm", displayName: "Mock Warm ACP", commandPath: pythonBin, commandArgs: [mockScript.path, logFile.path])
        defer { Task { await provider.shutdown() } }

        let ctx = TurnContext(
            turnID: "t1", taskID: 1, taskTitle: "ACP Warm", userInstruction: "Check",
            frame: makeFrame(seq: 1), recentHistory: [], memoryContext: "", previousOutcomes: [],
            stepIndex: 0, maxSteps: 1, displayChangedSinceLastStep: false
        )
        let d1 = try await provider.decide(context: ctx)
        let d2 = try await provider.decide(context: ctx)
        try expectEqual(d1.spokenReply, "ACP warm 1")
        try expectEqual(d2.spokenReply, "ACP warm 2")

        let logLines = (try String(contentsOf: logFile, encoding: .utf8))
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let sessionNews = logLines.filter { ($0["method"] as? String) == "session/new" }
        try expectEqual(sessionNews.count, 1, "Persistent ACP provider must reuse a single warm session across turns")
    }

    static func testACPSubscriptionsAuthConfigAndThoughtFiltering() async throws {
        // 1. OpenCode-style ACP: configOptions (mode=plan, model=...) + agent_thought_chunk filtering + usage parsing
        let mockOpenCode = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-opencode-\(UUID().uuidString).py")
        let logOpenCode = FileManager.default.temporaryDirectory.appendingPathComponent("cg-mock-opencode-log-\(UUID().uuidString).jsonl")
        let pyOpenCode = """
        import sys, json
        log_path = sys.argv[1]
        for line in sys.stdin:
            line = line.strip()
            if not line: continue
            msg = json.loads(line)
            with open(log_path, "a") as lf:
                lf.write(json.dumps(msg) + "\\n")
            mid = msg.get("id")
            m = msg.get("method")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":True}}}}), flush=True)
            elif m == "authenticate":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"authenticated":True}}), flush=True)
            elif m == "session/new":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"oc-1","configOptions":[{"id":"mode","type":"select","currentValue":"build"},{"id":"model","type":"select","currentValue":"opencode/big-pickle"}]}}), flush=True)
            elif m == "session/set_config_option":
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"ok":True}}), flush=True)
            elif m == "session/prompt":
                # Emit a thought chunk with bogus JSON that MUST be ignored
                print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"oc-1","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Thinking about {\\"spokenReply\\":\\"WRONG THOUGHT\\"}"}}}}), flush=True)
                payload = json.dumps({"spokenReply":"OpenCode VL ready","statusLabel":"Ready","actions":[],"annotations":[],"memoryUpdates":[],"needsVerification":False,"done":True})
                print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"oc-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":payload}}}}), flush=True)
                print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn","usage":{"inputTokens":410,"cachedReadTokens":180,"outputTokens":24}}}), flush=True)
        """
        try pyOpenCode.write(to: mockOpenCode, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: mockOpenCode)
            try? FileManager.default.removeItem(at: logOpenCode)
        }

        let pythonBin = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
        let provider = ACPProvider(
            agentID: "mock-opencode",
            displayName: "Mock OpenCode",
            commandPath: pythonBin,
            commandArgs: [mockOpenCode.path, logOpenCode.path],
            modelID: "opencode/nemotron-3.5-super-vl-free",
            preferredMode: "plan",
            authenticateMethodID: "cursor_login"
        )
        defer { Task { await provider.shutdown() } }

        let ctx = TurnContext(
            turnID: "t-oc", taskID: 1, taskTitle: "OpenCode", userInstruction: "Check",
            frame: makeFrame(seq: 1), recentHistory: [], memoryContext: "", previousOutcomes: [],
            stepIndex: 0, maxSteps: 1, displayChangedSinceLastStep: false
        )
        let decision = try await provider.decide(context: ctx)
        try expectEqual(decision.spokenReply, "OpenCode VL ready", "Thought chunk JSON must never corrupt agent_message_chunk")
        try expectEqual(decision.usage?.inputTokens, 410)
        try expectEqual(decision.usage?.cachedInputTokens, 180)
        try expectEqual(decision.usage?.outputTokens, 24)

        let logLines = (try String(contentsOf: logOpenCode, encoding: .utf8))
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let methods = logLines.compactMap { $0["method"] as? String }
        try expect(methods.contains("authenticate"), "authenticate RPC must be called when authenticateMethodID is set")
        let configCalls = logLines.filter { ($0["method"] as? String) == "session/set_config_option" }
        try expectEqual(configCalls.count, 2, "Both mode and model configOptions must be applied")
        let configValues = Set(configCalls.compactMap { ($0["params"] as? [String: Any])?["value"] as? String })
        try expect(configValues.contains("plan"), "OpenCode session must switch to plan mode")
        try expect(configValues.contains("opencode/nemotron-3.5-super-vl-free"), "OpenCode session must apply selected model")

        // 2. Verify ProviderRegistry factory creates all T3 Code subscription transports cleanly
        try expectEqual(ProviderRegistry.makeProvider(id: "codex-subscription", model: "gpt-6.2-sol").capabilities.providerID, "codex-subscription")
        try expectEqual(ProviderRegistry.makeProvider(id: "claude-subscription", model: "sonnet").capabilities.providerID, "claude-subscription")
        try expectEqual(ProviderRegistry.makeProvider(id: "acp-opencode", model: "opencode/nemotron-3.5-super-vl-free").capabilities.providerID, "acp-opencode")
        try expectEqual(ProviderRegistry.makeProvider(id: "acp-antigravity", model: "gemini-4-neon-low").capabilities.providerID, "acp-antigravity")
        try expectEqual(ProviderRegistry.makeProvider(id: "acp-cursor").capabilities.providerID, "acp-cursor")
        try expectEqual(ProviderRegistry.makeProvider(id: "acp-devin").capabilities.providerID, "acp-devin")
    }

    static func testStreamingActionDispatchStartsBeforeTurnCompletes() async throws {
        // 1. Unit test StreamingDecisionParser on chunked JSON deltas
        var parser = StreamingDecisionParser()
        let deltas = [
            "{\"actions\":[{\"kind\":\"click\",\"x\":320,\"y\":210,\"reason\":\"Click search\"",
            "}],\"annotations\":[{\"kind\":\"targetRing\",\"point\":{\"x\":320,\"y\":210},\"colorHex\":\"#F7D96E\"",
            "}],\"statusLabel\":\"Clicking search\",",
            "\"spokenReply\":\"Opening search now.\",\"taskTitle\":\"Search\",\"memoryUpdates\":[],\"needsVerification\":false,\"done\":true}"
        ]
        var chunks: [StreamingDecisionChunk] = []
        let c0 = parser.feed(deltas[0])
        try expectEqual(c0.count, 0, "Incomplete action object must not emit prematurely")
        let c1 = parser.feed(deltas[1])
        try expectEqual(c1.count, 1, "Action must emit the instant its closing brace arrives")
        chunks.append(contentsOf: c1)
        let c2 = parser.feed(deltas[2])
        try expectEqual(c2.count, 2, "Annotation and statusLabel must emit before spokenReply finishes")
        chunks.append(contentsOf: c2)
        let c3 = parser.feed(deltas[3])
        try expectEqual(c3.count, 0, "Already emitted items must not duplicate at end of stream")

        // 2. End-to-end TurnEngine test proving streaming dispatches cursor + action BEFORE trailing 450ms tokens finish
        final class DelayedTrailingStreamProvider: ModelProvider, @unchecked Sendable {
            var capabilities: ProviderCapabilities {
                ProviderCapabilities(
                    providerID: "streaming-double",
                    displayName: "Streaming Double",
                    authMode: .subscriptionCLI,
                    streamingAudioInput: false,
                    streamingAudioOutput: false,
                    streamingVideoInput: false,
                    supportsImages: true,
                    supportsTools: true,
                    supportsStructuredOutput: true,
                    supportsCancellation: true,
                    recommendedPipeline: .hybridProgressiveCascaded,
                    defaultModel: "stream-v1",
                    availableModels: ["stream-v1"],
                    notes: "Test double"
                )
            }
            func healthCheck() async -> ProviderHealth {
                ProviderHealth(providerID: "streaming-double", available: true, reason: "OK", capabilities: capabilities)
            }
            func decide(context: TurnContext) async throws -> ModelDecision {
                try await decideStreaming(context: context, onChunk: { _ in })
            }
            func decideStreaming(
                context: TurnContext,
                onChunk: @escaping @Sendable (StreamingDecisionChunk) async -> Void
            ) async throws -> ModelDecision {
                let action = DesktopAction(kind: .scroll, deltaY: -300, reason: "Scroll down")
                try await Task.sleep(for: .milliseconds(30))
                await onChunk(.action(action, index: 0))
                // Simulate 450ms of trailing spokenReply/memoryUpdates tokens still streaming
                try await Task.sleep(for: .milliseconds(450))
                return ModelDecision(
                    taskTitle: "Scroll",
                    spokenReply: "Scrolled down to show more content.",
                    statusLabel: "Scrolling",
                    actions: [action],
                    annotations: [],
                    memoryUpdates: [],
                    needsVerification: false,
                    done: true
                )
            }
        }

        let desktop = FakeDesktopExecutor()
        let engine = TurnEngine(
            provider: DelayedTrailingStreamProvider(),
            screen: FakeScreenCapture(frames: [makeFrame(seq: 1)]),
            desktop: desktop,
            memory: try MemoryStore(databasePath: ":memory:"),
            config: TurnEngineConfig(verificationSettleMs: 0)
        )
        let res = await engine.submitInstruction("Scroll down")
        try expect(res.succeeded, "Streaming turn must succeed")
        let executed = await desktop.executedActions
        try expectEqual(executed.count, 1, "Streamed action must execute exactly once without duplicate replay")
        let metrics = await engine.metricsSnapshot()
        try expect(metrics.intentToFirstAction.p50Ms < 250.0, "TTFA (\(metrics.intentToFirstAction.p50Ms)ms) must fire BEFORE the 450ms trailing token stream finishes")
    }

    static func testSpeechVADNoiseRejectionAndNaturalPauses() async throws {
        // Deterministic pseudo-random generator for reproducible synthetic broadband noise
        var seed: UInt64 = 0x5EED_CAFE_1234_5678
        func nextNoise(_ amp: Float) -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Float((seed >> 33) & 0xFFFF) / 32768.0 - 1.0
            return u * amp
        }

        // Synthetic human vowel waveform (155 Hz fundamental + formants at 465 Hz & 930 Hz) + optional room noise
        func makeSpeechFrames(count: Int, voiceAmp: Float, noiseAmp: Float, startIdx: Int) -> [[Float]] {
            var frames: [[Float]] = []
            for f in 0..<count {
                var buf = [Float](repeating: 0, count: SpeechVADEngine.frameSamples)
                for i in 0..<SpeechVADEngine.frameSamples {
                    let t = Float((startIdx + f) * SpeechVADEngine.frameSamples + i) / 16000.0
                    let v = sin(2 * .pi * 155 * t) * 0.50
                          + sin(2 * .pi * 465 * t) * 0.35
                          + sin(2 * .pi * 930 * t) * 0.15
                    buf[i] = v * voiceAmp + nextNoise(noiseAmp)
                }
                frames.append(buf)
            }
            return frames
        }

        func makeNoiseFrames(count: Int, noiseAmp: Float) -> [[Float]] {
            (0..<count).map { _ in (0..<SpeechVADEngine.frameSamples).map { _ in nextNoise(noiseAmp) } }
        }

        // Case 1: Speech followed by steady elevated background noise (AC/fan ~0.025) MUST finalize promptly (no hang!)
        do {
            var vad = SpeechVADEngine()
            var started = 0
            var completedAtMs: Double?
            let frames = makeNoiseFrames(count: 30, noiseAmp: 0.015)
                       + makeSpeechFrames(count: 100, voiceAmp: 0.14, noiseAmp: 0.015, startIdx: 30)
                       + makeNoiseFrames(count: 160, noiseAmp: 0.032) // loud steady room/fan noise after speaking!
            for (idx, f) in frames.enumerated() {
                let ts = Double(idx) * 10.0
                let (_, evs) = vad.processFrame(f[...], timestampMs: ts)
                for ev in evs {
                    if case .speechStarted = ev { started += 1 }
                    if case .utteranceCompleted = ev { completedAtMs = ts }
                }
            }
            try expectEqual(started, 1, "Must trigger once on clear speech")
            try expect(completedAtMs != nil, "Elevated background noise after speaking must NEVER hang the utterance")
            let endMs = completedAtMs!
            // Speech ended at frame 130 (1300 ms); must finalize within 850 ms (<= 2150 ms)
            try expect(endMs <= 2150.0, "Utterance must end promptly after speech ends despite background noise (got \(endMs)ms)")
        }

        // Case 2: Loud 20 ms keyboard click during trailing silence MUST NOT reset the countdown
        do {
            var vad = SpeechVADEngine()
            var completedAtMs: Double?
            let clickFrames = makeNoiseFrames(count: 2, noiseAmp: 0.25)
            let frames = makeNoiseFrames(count: 20, noiseAmp: 0.005)
                       + makeSpeechFrames(count: 90, voiceAmp: 0.14, noiseAmp: 0.005, startIdx: 20)
                       + makeNoiseFrames(count: 20, noiseAmp: 0.005)
                       + clickFrames
                       + makeNoiseFrames(count: 80, noiseAmp: 0.005)
            for (idx, f) in frames.enumerated() {
                let ts = Double(idx) * 10.0
                let (_, evs) = vad.processFrame(f[...], timestampMs: ts)
                for ev in evs {
                    if case .utteranceCompleted = ev { completedAtMs = ts }
                }
            }
            try expect(completedAtMs != nil, "20ms keyboard click must not hang utterance")
            let endMs = completedAtMs!
            // Speech ended at 1100 ms; even with 20 ms click at 1300 ms, should finalize by ~1550 ms
            try expect(endMs <= 1650.0, "Keyboard click must not reset trailing silence countdown (got \(endMs)ms)")
        }

        // Case 3: Natural 280 ms mid-sentence pause MUST stay ONE single utterance (never cut off!)
        do {
            var vad = SpeechVADEngine()
            var utterances = 0
            let frames = makeNoiseFrames(count: 20, noiseAmp: 0.004)
                       + makeSpeechFrames(count: 80, voiceAmp: 0.13, noiseAmp: 0.004, startIdx: 20)
                       + makeNoiseFrames(count: 28, noiseAmp: 0.004) // 280 ms natural pause
                       + makeSpeechFrames(count: 80, voiceAmp: 0.13, noiseAmp: 0.004, startIdx: 128)
                       + makeNoiseFrames(count: 80, noiseAmp: 0.004)
            for (idx, f) in frames.enumerated() {
                let (_, evs) = vad.processFrame(f[...], timestampMs: Double(idx) * 10.0)
                for ev in evs {
                    if case .utteranceCompleted = ev { utterances += 1 }
                }
            }
            try expectEqual(utterances, 1, "Natural 280ms mid-sentence pause must stay one intact utterance")
        }

        // Case 4: Pure broadband fan/room noise + clicks with NO speech MUST NOT falsely trigger
        do {
            var vad = SpeechVADEngine()
            var falseTriggers = 0
            let frames = makeNoiseFrames(count: 100, noiseAmp: 0.025)
                       + makeNoiseFrames(count: 2, noiseAmp: 0.22)
                       + makeNoiseFrames(count: 120, noiseAmp: 0.030)
            for (idx, f) in frames.enumerated() {
                let (_, evs) = vad.processFrame(f[...], timestampMs: Double(idx) * 10.0)
                for ev in evs {
                    if case .speechStarted = ev { falseTriggers += 1 }
                }
            }
            try expectEqual(falseTriggers, 0, "Broadband background noise and clicks must never falsely trigger speech")
        }
    }

    static func testAnnotationDecisionParsing() async throws {
        let raw = """
        {
          "spokenReply": "Aquí tienes el botón de enviar.",
          "statusLabel": "Highlighting",
          "actions": [],
          "annotations": [
            {"kind": "highlightBox", "rect": {"x": 120, "y": 240, "width": 180, "height": 48}, "label": "Send button", "colorHex": "#38BDF8", "ttlSeconds": 6.0},
            {"kind": "arrow", "point": {"x": 210, "y": 264}, "toPoint": {"x": 260, "y": 280}, "label": "Click here", "colorHex": "#F7D96E", "ttlSeconds": 5.0},
            {"kind": "underline", "rect": {"x": 100, "y": 140, "width": 220, "height": 22}, "colorHex": "#FF5C5C", "ttlSeconds": 6.0},
            {"kind": "freehand", "points": [{"x": 300, "y": 300}, {"x": 340, "y": 320}, {"x": 380, "y": 290}], "colorHex": "#C084FC", "ttlSeconds": 6.0},
            {"kind": "callout", "point": {"x": 400, "y": 300}, "label": "Status summary", "colorHex": "#34D399", "ttlSeconds": 6.0}
          ],
          "memoryUpdates": [],
          "needsVerification": false,
          "done": true
        }
        """
        let decision = try DecisionPrompt.parseDecision(from: raw)
        try expectEqual(decision.annotations.count, 5)
        try expectEqual(decision.annotations[0].kind, .highlightBox)
        try expectEqual(decision.annotations[0].colorHex, "#38BDF8")
        try expectEqual(decision.annotations[1].kind, .arrow)
        try expectEqual(decision.annotations[2].kind, .underline)
        try expectEqual(decision.annotations[2].colorHex, "#FF5C5C")
        try expectEqual(decision.annotations[3].kind, .freehand)
        try expectEqual(decision.annotations[3].points?.count, 3)
        try expectEqual(decision.annotations[3].colorHex, "#C084FC")
        try expectEqual(decision.annotations[4].kind, .callout)
        let prompt = DecisionPrompt.buildSystemInstructions()
        try expect(prompt.contains("highlightBox"), "System prompt must document highlightBox annotation")
        try expect(prompt.contains("freehand"), "System prompt must document freehand pencil annotation")
        try expect(prompt.contains("https://"), "System prompt must document direct URL openApp support")

        // Verify whole-word SafetyPolicy avoids false positives on native macOS menus/popups
        let policy = SafetyPolicy()
        let formatMenu = policy.assess(
            action: DesktopAction(kind: .click, x: 50, y: 12, reason: "Open Formatting menu"),
            targetApp: "TextEdit",
            bundleID: "com.apple.TextEdit"
        )
        try expectEqual(formatMenu.tier, .reversible, "Benign Formatting menu must not false-trigger confirmation")
        let closePopup = policy.assess(
            action: DesktopAction(kind: .click, x: 200, y: 200, reason: "Click Close button on native alert"),
            targetApp: "Finder",
            bundleID: "com.apple.finder"
        )
        try expectEqual(closePopup.tier, .reversible, "Closing a native popup must remain reversible")
    }

    static func testStrokeTrajectoryAndDrawPathParsing() async throws {
        // 1. Open smooth curve passes cleanly through start/end with high sample density & zero overshoot
        let arcWaypoints = [
            Point2D(x: 100, y: 200),
            Point2D(x: 160, y: 120),
            Point2D(x: 240, y: 120),
            Point2D(x: 300, y: 200)
        ]
        let bounds = Rect2D(x: 0, y: 0, width: 1440, height: 900)
        let arcSamples = StrokeTrajectory.resample(points: arcWaypoints, spacing: 6.0, maxSamples: 200, bounds: bounds)
        try expect(arcSamples.count >= 25, "Arc spline should produce smooth dense samples (got \(arcSamples.count))")
        try expect(hypot(arcSamples.first!.x - 100, arcSamples.first!.y - 200) < 0.5, "Arc starts at first waypoint")
        try expect(hypot(arcSamples.last!.x - 300, arcSamples.last!.y - 200) < 0.5, "Arc ends at final waypoint")
        let midPeak = arcSamples.map(\.y).min() ?? 999
        try expect(midPeak < 125 && midPeak > 95, "Centripetal Catmull-Rom arc should curve smoothly without wild overshoot (minY=\(midPeak))")

        // 2. Closed circle loop closes smoothly back to start
        var circlePts: [Point2D] = []
        for i in 0...12 {
            let a = Double(i) * (2.0 * .pi / 12.0)
            circlePts.append(Point2D(x: 400 + 80 * cos(a), y: 400 + 80 * sin(a)))
        }
        let circleSamples = StrokeTrajectory.resample(points: circlePts, spacing: 6.0, maxSamples: 220, bounds: bounds)
        try expect(circleSamples.count >= 55, "Closed circle should resample densely (got \(circleSamples.count))")
        try expect(hypot(circleSamples.first!.x - circleSamples.last!.x, circleSamples.first!.y - circleSamples.last!.y) < 0.5, "Closed loop must close back to start")

        // 3. Single-point dot produces a 2-point micro-drag so canvases register visible dots
        let dotSamples = StrokeTrajectory.resample(points: [Point2D(x: 250, y: 250)], bounds: bounds)
        try expectEqual(dotSamples.count, 2, "Single-point dot emits a tiny 2-point micro-drag")

        // 4. DecisionPrompt parses drawPath with `points`, `strokes`, and compact [x, y] pairs
        let raw = """
        {
          "actions": [
            {
              "kind": "drawPath",
              "points": [{"x": 100, "y": 100}, {"x": 150, "y": 140}, {"x": 200, "y": 100}],
              "reason": "Draw curved smile"
            },
            {
              "kind": "drawPath",
              "strokes": [
                [[300, 300], [340, 260], [380, 300]],
                [{"x": 320, "y": 330}, {"x": 360, "y": 330}]
              ],
              "reason": "Draw house roof and base"
            }
          ],
          "annotations": [],
          "statusLabel": "Drawing",
          "spokenReply": "",
          "needsVerification": false,
          "done": true
        }
        """
        let decision = try DecisionPrompt.parseDecision(from: raw)
        try expectEqual(decision.actions.count, 2)
        try expectEqual(decision.actions[0].kind, .drawPath)
        try expectEqual(decision.actions[0].resolvedStrokes.count, 1)
        try expectEqual(decision.actions[0].resolvedStrokes[0].count, 3)
        try expectEqual(decision.actions[0].primaryPoint, Point2D(x: 100, y: 100))
        try expectEqual(decision.actions[1].resolvedStrokes.count, 2)
        try expectEqual(decision.actions[1].resolvedStrokes[0].count, 3)
        try expectEqual(decision.actions[1].resolvedStrokes[1].count, 2)

        // 5. StreamingDecisionParser emits drawPath immediately as tokens arrive
        var parser = StreamingDecisionParser()
        var streamedActions: [DesktopAction] = []
        for idx in stride(from: 0, to: raw.count, by: 27) {
            let s = raw.index(raw.startIndex, offsetBy: idx)
            let e = raw.index(s, offsetBy: min(27, raw.count - idx))
            for chunk in parser.feed(String(raw[s..<e])) {
                if case .action(let a, _) = chunk { streamedActions.append(a) }
            }
        }
        try expectEqual(streamedActions.count, 2, "StreamingDecisionParser must emit both drawPath actions incrementally")
        try expectEqual(streamedActions[0].kind, .drawPath)
        try expectEqual(streamedActions[1].resolvedStrokes.count, 2)
    }

    static func testMultiStrokeCanvasDrawingContinuity() async throws {
        // Case A: Consecutive drawPath strokes on the same canvas app execute in ONE turn
        // even when canvas pixels mutate (different perceptual hash) after stroke 1!
        do {
            let memory = try MemoryStore(databasePath: ":memory:")
            let f1 = makeFrame(seq: 1, hash: 0x1111_1111_1111_1111, app: "Safari", bundleID: "com.apple.Safari", windowTitle: "tldraw")
            // Simulated frame after stroke 1 drew ink on canvas: hash mutated heavily, same app!
            let f2 = makeFrame(seq: 2, hash: 0xFFFF_FFFF_0000_0000, app: "Safari", bundleID: "com.apple.Safari", windowTitle: "tldraw")
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(f1), .success(f2)],
                freshFrames: [.success(f1), .success(f1), .success(f2)]
            )
            let desktop = FakeDesktopExecutor()
            let stroke1 = DesktopAction(
                kind: .drawPath,
                points: [Point2D(x: 300, y: 300), Point2D(x: 350, y: 260), Point2D(x: 400, y: 300)],
                reason: "Draw outer arc"
            )
            let stroke2 = DesktopAction(
                kind: .drawPath,
                points: [Point2D(x: 320, y: 340), Point2D(x: 350, y: 370), Point2D(x: 380, y: 340)],
                reason: "Draw smile"
            )
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(spokenReply: "", statusLabel: "Drawing", actions: [stroke1, stroke2], needsVerification: false, done: true)
            ])
            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: memory,
                config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 10)
            )
            let result = await engine.submitInstruction("Draw a smiley face in tldraw")
            try expect(result.succeeded, "Multi-stroke canvas drawPath should succeed in one turn")
            let executed = await desktop.executedActions
            try expectEqual(executed.count, 2, "Both consecutive drawPath strokes must execute without false stale-frame abort")
            try expectEqual(await provider.callCount, 1, "Both strokes should complete in a single model turn")
        }

        // Case B: If the frontmost app switches mid-drawing, stroke 2 MUST still abort safely!
        do {
            let memory = try MemoryStore(databasePath: ":memory:")
            let f1 = makeFrame(seq: 1, hash: 0x1111_1111_1111_1111, app: "Safari", bundleID: "com.apple.Safari", windowTitle: "tldraw")
            let fOtherApp = makeFrame(seq: 2, hash: 0xAAAA_BBBB_CCCC_DDDD, app: "Finder", bundleID: "com.apple.finder", windowTitle: "Desktop")
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(f1), .success(fOtherApp)],
                freshFrames: [.success(f1), .success(f1), .success(fOtherApp)]
            )
            let desktop = FakeDesktopExecutor()
            let stroke1 = DesktopAction(
                kind: .drawPath,
                points: [Point2D(x: 300, y: 300), Point2D(x: 350, y: 260), Point2D(x: 400, y: 300)],
                reason: "Draw arc 1"
            )
            let stroke2 = DesktopAction(
                kind: .drawPath,
                points: [Point2D(x: 320, y: 340), Point2D(x: 350, y: 370), Point2D(x: 380, y: 340)],
                reason: "Draw arc 2"
            )
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(spokenReply: "", statusLabel: "Drawing", actions: [stroke1, stroke2], needsVerification: false, done: true),
                ModelDecision(spokenReply: "Switched away from tldraw.", statusLabel: "Stopped", actions: [], needsVerification: false, done: true)
            ])
            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: memory,
                config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 10)
            )
            _ = await engine.submitInstruction("Draw in tldraw")
            let executed = await desktop.executedActions
            try expectEqual(executed.count, 1, "Stroke 2 must be skipped safely when frontmost app switches mid-drawing")
        }
    }

    static func testAnnotationNoLoopAndMultiStroke() async throws {
        // 1. Parse multi-stroke freehand annotation + compact [x, y] points
        let raw = """
        {
          "actions": [],
          "annotations": [
            {
              "kind": "freehand",
              "strokes": [
                [[100, 100], [160, 100], [160, 140]],
                [{"x": 110, "y": 120}, {"x": 150, "y": 120}]
              ],
              "colorHex": "#C084FC",
              "ttlSeconds": 8.0
            },
            {
              "kind": "freehand",
              "points": [[200, 100], [240, 120], [280, 100]],
              "colorHex": "#F7D96E",
              "ttlSeconds": 8.0
            }
          ],
          "statusLabel": "Drawing list",
          "spokenReply": "",
          "needsVerification": true,
          "done": false
        }
        """
        let decision = try DecisionPrompt.parseDecision(from: raw)
        try expectEqual(decision.annotations.count, 2)
        try expectEqual(decision.annotations[0].strokes?.count, 2, "Freehand annotation must parse multi-stroke arrays")
        try expectEqual(decision.annotations[1].points?.count, 3, "Freehand annotation must parse compact [x, y] pairs")

        // 2. TurnEngine MUST finish in 1 model turn when annotations are returned with actions: []
        // even if the model mistakenly sets done: false / needsVerification: true (no 3x redraw loop!).
        let memory = try MemoryStore(databasePath: ":memory:")
        let frame = makeFrame(seq: 1, hash: 0x2222_3333_4444_5555, app: "Safari", bundleID: "com.apple.Safari", windowTitle: "Desktop")
        let screen = ScriptedScreenCapture(latestFrames: [.success(frame)], freshFrames: [.success(frame)])
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [decision, decision, decision])
        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: memory,
            config: TurnEngineConfig(maxStepsPerTurn: 4, verificationSettleMs: 10)
        )
        let result = await engine.submitInstruction("Draw a handwritten to-do list with annotations")
        try expect(result.succeeded, "Annotation-only decision must succeed cleanly")
        try expectEqual(await provider.callCount, 1, "Annotation-only turn must NEVER loop 3 times even if done=false")

        // 3. Multiple inline `.annotate` actions accumulate rather than wiping previous annotations.
        actor AnnotationRecorder: TurnEventListener {
            private(set) var batches: [[ScreenAnnotation]] = []
            func onEvent(_ event: TurnEvent) async {
                if case .annotationsUpdated(let anns, _, _) = event {
                    batches.append(anns)
                }
            }
        }
        let recorder = AnnotationRecorder()
        let a1 = ScreenAnnotation(kind: .freehand, points: [Point2D(x: 10, y: 10), Point2D(x: 50, y: 10)])
        let a2 = ScreenAnnotation(kind: .freehand, points: [Point2D(x: 10, y: 30), Point2D(x: 50, y: 30)])
        let inlineDecision = ModelDecision(
            spokenReply: "",
            statusLabel: "Annotating",
            actions: [
                DesktopAction(kind: .annotate, annotation: a1, reason: "Stroke 1"),
                DesktopAction(kind: .annotate, annotation: a2, reason: "Stroke 2")
            ],
            needsVerification: false,
            done: true
        )
        let engine2 = TurnEngine(
            provider: ScriptedModelProvider(decisions: [inlineDecision]),
            screen: ScriptedScreenCapture(latestFrames: [.success(frame)], freshFrames: [.success(frame)]),
            desktop: FakeDesktopExecutor(),
            memory: try MemoryStore(databasePath: ":memory:"),
            config: TurnEngineConfig(maxStepsPerTurn: 2, verificationSettleMs: 10)
        )
        _ = await engine2.addListener(recorder)
        let r2 = await engine2.submitInstruction("Draw two strokes")
        try expect(r2.succeeded, "Inline annotate actions should succeed")
        let batches = await recorder.batches
        try expectEqual(batches.count, 2)
        try expectEqual(batches[0].map(\.id), [a1.id])
        try expectEqual(batches[1].map(\.id), [a1.id, a2.id], "Second inline annotate must preserve the first annotation ID as prefix")
    }

    static func testKeyChordsAndMoveRecovery() async throws {
        // 1. Key chord splitting & standard macOS/web aliases
        let chord = MacOSInputController.parseKeyChord(key: "cmd+shift+g", modifiers: [])
        try expectEqual(chord.key, "g")
        try expectEqual(chord.modifiers, ["cmd", "shift"])
        try expectEqual(MacOSInputController.keyCode(for: "ArrowDown"), 125)
        try expectEqual(MacOSInputController.keyCode(for: "up_arrow"), 126)
        try expectEqual(MacOSInputController.keyCode(for: "pgdn"), 121)
        try expectEqual(MacOSInputController.keyCode(for: "spacebar"), 49)
        try expectEqual(MacOSInputController.keyCode(for: "del"), 51)
        try expectEqual(MacOSInputController.keyCode(for: " "), 49)

        // 2. DesktopAction.primaryPoint falls back to toX/toY when x/y are omitted on move
        let moveAction = DesktopAction(kind: .move, toX: 420, toY: 260, reason: "Hover Upload")
        try expectEqual(moveAction.primaryPoint, Point2D(x: 420, y: 260))

        // 3. Safe non-mutating `.move` failure lets TurnEngine replan cleanly on the next step
        let memory = try MemoryStore(databasePath: ":memory:")
        let frame = makeFrame(seq: 1, hash: 0x1010_2020_3030_4040, app: "Aside", bundleID: "app.aside", windowTitle: "YouTube Studio")
        let screen = ScriptedScreenCapture(latestFrames: [.success(frame)], freshFrames: [.success(frame)])
        let desktop = ControllableDesktopExecutor(behaviors: [.throwError("Missing x/y coordinates"), .succeed])
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(spokenReply: "", statusLabel: "Moving", actions: [DesktopAction(kind: .move, reason: "Move without coords")], needsVerification: false, done: true),
            ModelDecision(spokenReply: "", statusLabel: "Clicking", actions: [DesktopAction(kind: .click, x: 420, y: 260, reason: "Click upload")], needsVerification: false, done: true)
        ])
        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: memory,
            config: TurnEngineConfig(maxStepsPerTurn: 4, verificationSettleMs: 0)
        )
        let result = await engine.submitInstruction("Click upload")
        try expect(result.succeeded, "Safe .move failure should recover on the next step instead of hard-aborting")
        try expectEqual(await provider.callCount, 2)
    }

    static func testOnboardingFlowsAndCredentialRedaction() async throws {
        let catalog: [OnboardingEvaluator.CatalogEntry] = [
            .init(id: "codex-subscription", title: "ChatGPT / Codex", defaultModel: "gpt-6.2-sol", fallbackModels: ["gpt-6.2-sol"]),
            .init(id: "claude-subscription", title: "Claude Code", defaultModel: "claude-sonnet-4-6", fallbackModels: ["claude-sonnet-4-6"]),
            .init(id: "acp-opencode", title: "OpenCode", defaultModel: "opencode/nemotron-3.5-super-vl-free", fallbackModels: ["opencode/nemotron-3.5-super-vl-free"])
        ]

        func makeHealth(id: String, available: Bool, reason: String, defaultModel: String) -> ProviderHealth {
            ProviderHealth(
                providerID: id,
                available: available,
                reason: reason,
                capabilities: ProviderCapabilities(
                    providerID: id,
                    displayName: id,
                    authMode: .subscriptionCLI,
                    streamingAudioInput: false,
                    streamingAudioOutput: false,
                    streamingVideoInput: false,
                    supportsImages: true,
                    supportsTools: true,
                    supportsStructuredOutput: true,
                    supportsCancellation: true,
                    recommendedPipeline: .cascadedBatch,
                    defaultModel: defaultModel,
                    availableModels: [defaultModel],
                    notes: ""
                )
            )
        }

        // 0. Before diagnostics finish -> .checking
        let checking = OnboardingEvaluator.evaluate(healths: [], hasCheckedDiagnostics: false, catalog: catalog, preferManual: false)
        try expectEqual(checking, .checking, "Before scan finishes, onboarding must be in .checking state")

        // 1. Flow A: Compatible signed-in subscription detected (even if raw reason had email/token!) -> .detected with sanitized status
        let detectedHealths = [
            makeHealth(id: "codex-subscription", available: true, reason: "Signed in as user@example.com with sk-secret1234567890", defaultModel: "gpt-6.2-sol"),
            makeHealth(id: "claude-subscription", available: false, reason: "CLI not found", defaultModel: "claude-sonnet-4-6"),
            makeHealth(id: "acp-opencode", available: true, reason: "Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdef123456", defaultModel: "opencode/nemotron-3.5-super-vl-free")
        ]
        let flowA = OnboardingEvaluator.evaluate(healths: detectedHealths, hasCheckedDiagnostics: true, catalog: catalog, preferManual: false)
        guard case .detected(let candidates) = flowA else {
            throw TestFailure(message: "Flow A must enter .detected when signed-in subscriptions exist")
        }
        try expectEqual(candidates.count, 2, "Flow A should expose both detected compatible subscriptions")
        try expectEqual(candidates[0].id, "codex-subscription")
        try expectEqual(candidates[0].safeStatusLabel, "Signed in on this Mac")
        try expect(!candidates[0].safeStatusLabel.contains("@"), "Must never leak email addresses")
        try expect(!candidates[0].safeStatusLabel.contains("sk-"), "Must never leak API keys/tokens")

        // 2. Flow A -> Flow B override when user clicks Configure manually
        let manualOverride = OnboardingEvaluator.evaluate(healths: detectedHealths, hasCheckedDiagnostics: true, catalog: catalog, preferManual: true)
        try expectEqual(manualOverride, .manual, "User choosing manual setup must enter .manual even when subscriptions are detected")

        // 3. Flow B: No compatible subscription detected -> automatic fallback to .manual
        let noneDetected = [
            makeHealth(id: "codex-subscription", available: false, reason: "Signed out", defaultModel: "gpt-6.2-sol"),
            makeHealth(id: "claude-subscription", available: false, reason: "CLI not found", defaultModel: "claude-sonnet-4-6"),
            makeHealth(id: "acp-opencode", available: false, reason: "CLI not found", defaultModel: "opencode/nemotron-3.5-super-vl-free")
        ]
        let flowB = OnboardingEvaluator.evaluate(healths: noneDetected, hasCheckedDiagnostics: true, catalog: catalog, preferManual: false)
        try expectEqual(flowB, .manual, "Flow B must enter .manual automatically when no compatible subscription is detected")

        // 4. Direct sanitizer redaction checks
        try expectEqual(OnboardingEvaluator.sanitizeCredentialFreeStatus("api_key=abc1234567890"), "Signed in on this Mac")
        try expectEqual(OnboardingEvaluator.sanitizeCredentialFreeStatus("gho_1234567890abcdef"), "Signed in on this Mac")
        try expectEqual(OnboardingEvaluator.sanitizeCredentialFreeStatus("Ready on this Mac"), "Ready on this Mac")

    }

    static func testRoutineSendConfirmationPolicy() async throws {
        let policy = SafetyPolicy()
        let clickSend = DesktopAction(kind: .click, x: 500, y: 780, reason: "Click Send button")
        let pressEnter = DesktopAction(kind: .pressKey, key: "return", reason: "Submit prompt")

        // 1. Explicit routine send in clearly targeted active chat -> NO redundant confirmation
        for explicitSend in [
            "manda este prompt",
            "envía este mensaje",
            "escribe hola y envíalo",
            "send this prompt",
            "submit this in the active chat"
        ] {
            let a1 = policy.assess(action: clickSend, targetApp: "T3 Code", bundleID: "dev.t3.code", userInstruction: explicitSend, windowTitle: "Skybreak")
            try expectEqual(a1.tier, .reversible, "Explicit routine send '\(explicitSend)' in active chat must not ask again")
            let a2 = policy.assess(action: pressEnter, targetApp: "Slack", bundleID: "com.tinyspeck.slackmacgap", userInstruction: explicitSend, windowTitle: "#design")
            try expectEqual(a2.tier, .reversible, "Explicit routine Return send '\(explicitSend)' in clear active Slack channel must not ask again")
        }

        // 2. Draft / dictation only -> MUST keep confirmation (zero accidental sends!)
        for draftOnly in [
            "dicta: llego en diez minutos",
            "prepara un borrador diciendo que lo reviso mañana",
            "solo escribe hola equipo",
            "escribe esto pero no lo envíes",
            "draft a reply saying thanks",
            "just type hello without sending",
            ""
        ] {
            let a1 = policy.assess(action: clickSend, targetApp: "T3 Code", bundleID: "dev.t3.code", userInstruction: draftOnly, windowTitle: "Skybreak")
            try expectEqual(a1.tier, .consequential, "Draft/dictation '\(draftOnly)' must NEVER auto-send without confirmation")
            let a2 = policy.assess(action: pressEnter, targetApp: "Slack", bundleID: "com.tinyspeck.slackmacgap", userInstruction: draftOnly, windowTitle: "#design")
            try expectEqual(a2.tier, .consequential, "Draft/dictation '\(draftOnly)' Return in Slack must require confirmation")
        }

        // 3. Ambiguous destination or uncertain send intent -> MUST ask confirmation
        for ambiguous in [
            "envíalo a algún chat",
            "manda esto a alguien",
            "no sé a quién mandarlo",
            "send it to someone",
            "maybe send this"
        ] {
            let a = policy.assess(action: clickSend, targetApp: "Slack", bundleID: "com.tinyspeck.slackmacgap", userInstruction: ambiguous, windowTitle: "#general")
            try expectEqual(a.tier, .consequential, "Ambiguous send '\(ambiguous)' must ask confirmation")
        }

        // 4. High-impact / sensitive actions (broadcast, payment, delete, Mail, System Settings) -> ALWAYS confirm!
        let broadcast = policy.assess(action: clickSend, targetApp: "Slack", bundleID: "com.tinyspeck.slackmacgap", userInstruction: "manda esto a @everyone en todos los canales", windowTitle: "#announcements")
        try expectEqual(broadcast.tier, .consequential, "Broadcast to @everyone must still require confirmation")

        let payment = policy.assess(action: clickSend, targetApp: "Safari", bundleID: "com.apple.Safari", userInstruction: "envía el pago de 500 dólares", windowTitle: "Checkout")
        try expectEqual(payment.tier, .consequential, "Payment send must still require confirmation")

        let mailSend = policy.assess(action: clickSend, targetApp: "Mail", bundleID: "com.apple.mail", userInstruction: "envía este correo", windowTitle: "New Message")
        try expectEqual(mailSend.tier, .consequential, "External Mail send must still require confirmation")

        let deleteAction = DesktopAction(kind: .click, x: 400, y: 300, reason: "Delete project permanently")
        let delAssess = policy.assess(action: deleteAction, targetApp: "T3 Code", bundleID: "dev.t3.code", userInstruction: "send and delete project", windowTitle: "Skybreak")
        try expectEqual(delAssess.tier, .consequential, "Destructive delete must still require confirmation")

        // 5. End-to-end TurnEngine test: "manda este prompt" sends directly without confirmationRequired event!
        actor ConfirmSpy: TurnEventListener {
            private(set) var confirmationCount = 0
            func onEvent(_ event: TurnEvent) async {
                if case .confirmationRequired = event { confirmationCount += 1 }
            }
        }
        let spy = ConfirmSpy()
        let frame = makeFrame(seq: 1, hash: 0x3333_4444_5555_6666, app: "T3 Code", bundleID: "dev.t3.code", windowTitle: "Skybreak")
        let desktop = FakeDesktopExecutor()
        let engine = TurnEngine(
            provider: ScriptedModelProvider(decisions: [
                ModelDecision(spokenReply: "", statusLabel: "Sending", actions: [clickSend], needsVerification: false, done: true)
            ]),
            screen: ScriptedScreenCapture(latestFrames: [.success(frame)], freshFrames: [.success(frame)]),
            desktop: desktop,
            memory: try MemoryStore(databasePath: ":memory:"),
            safety: SafetyPolicy(requireConfirmationForConsequential: true),
            config: TurnEngineConfig(maxStepsPerTurn: 2, verificationSettleMs: 0)
        )
        _ = await engine.addListener(spy)
        let res = await engine.submitInstruction("manda este prompt")
        try expect(res.succeeded, "Explicit 'manda este prompt' should complete directly")
        try expectEqual(await spy.confirmationCount, 0, "Explicit routine send in active chat must not trigger confirmation dialog")
        try expectEqual(await desktop.executedActions.count, 1)
    }

    static func testVoiceCatalogAndOpenAIRegistry() async throws {
        // 1. Default local voice model MUST be Cohere 2 Nano, with famous fast alternatives including Parakeet v3
        try expectEqual(LocalVoiceModelOption.defaultModel.id, "cohere-transcribe-2.0-nano")
        try expect(LocalVoiceModelOption.defaultModel.isDefault, "Cohere 2 must be flagged as default")
        let ids = LocalVoiceModelOption.catalog.map(\.id)
        try expectEqual(ids, [
            "cohere-transcribe-2.0-nano",
            "parakeet-tdt-0.6b-v3",
            "whisper-large-v3-turbo",
            "moonshine-streaming-small"
        ])
        for option in LocalVoiceModelOption.catalog {
            try expectEqual(option.expectedSHA256.count, 64, "Model \(option.id) must pin a 64-char SHA-256 digest")
            try expect(option.expectedBytes > 100_000_000, "Model \(option.id) must have verified byte size")
            try expect(option.downloadURL.absoluteString.hasPrefix("https://huggingface.co/handy-computer/"))
        }
        try expectEqual(LocalVoiceModelOption.option(id: "unknown-id").id, LocalVoiceModelOption.cohere2.id)

        // 2. OpenAI API provider creation & multi-model list
        let openAI = ProviderRegistry.makeProvider(id: "openai-api", model: "gpt-4.1")
        try expectEqual(openAI.capabilities.providerID, "openai-api")
        try expectEqual(openAI.capabilities.defaultModel, "gpt-6.2-sol")
        try expectEqual(openAI.capabilities.availableModels, OpenAICompatibleProvider.models)
        try expect(!openAI.capabilities.availableModels.contains { $0.hasPrefix("gpt-4") })
    }

    static func testNativeFindInPageAndKeyboardShortcuts() async throws {
        // 1. Spanish & English find-in-page preserves literal query verbatim
        try expectEqual(DesktopRequest.parse("busca la palabra Swift en esta página"), .findInPage(query: "Swift"))
        try expectEqual(DesktopRequest.parse("busca \"API Key\" en la página"), .findInPage(query: "API Key"))
        try expectEqual(DesktopRequest.parse("por favor encuentra Parakeet en esta página"), .findInPage(query: "Parakeet"))
        try expectEqual(DesktopRequest.parse("find the word Skybreak on this page"), .findInPage(query: "Skybreak"))
        try expectEqual(DesktopRequest.parse("search this page for Parakeet"), .findInPage(query: "Parakeet"))
        try expectEqual(DesktopRequest.parse("look for Metal on this page"), .findInPage(query: "Metal"))
        try expectEqual(DesktopRequest.parse("busca eso en esta página"), nil, "Ambiguous pronoun must not trigger literal Cmd+F")
        try expectEqual(DesktopRequest.parse("don't zoom in yet"), nil, "Negated phrase must never trigger fast shortcut")
        try expectEqual(DesktopRequest.parse("zoom in and click on the chart"), nil, "Compound sentence must go to visual model, never trigger mid-sentence")
        try expectEqual(DesktopRequest.parse("acerca de este proyecto"), nil, "Mid-sentence 'acerca de' must never trigger zoom")

        // 2. Zero-latency universal native OS shortcuts
        try expectEqual(DesktopRequest.parse("nueva pestaña"), .shortcut(.newTab))
        try expectEqual(DesktopRequest.parse("new tab"), .shortcut(.newTab))
        try expectEqual(DesktopRequest.parse("cierra esta pestaña"), .shortcut(.closeTab))
        try expectEqual(DesktopRequest.parse("close tab"), .shortcut(.closeTab))
        try expectEqual(DesktopRequest.parse("recarga la página"), .shortcut(.reload))
        try expectEqual(DesktopRequest.parse("reload page"), .shortcut(.reload))
        try expectEqual(DesktopRequest.parse("barra de direcciones"), .shortcut(.addressBar))
        try expectEqual(DesktopRequest.parse("ve atrás"), .shortcut(.goBack))
        try expectEqual(DesktopRequest.parse("go forward"), .shortcut(.goForward))
        try expectEqual(DesktopRequest.parse("next page"), nil)
        try expectEqual(DesktopRequest.parse("open a new window"), .shortcut(.newWindow))
        try expectEqual(DesktopRequest.parse("find the price on this page"), nil)
        try expectEqual(DesktopRequest.parse("guarda"), .shortcut(.save))
        try expectEqual(DesktopRequest.parse("zoom in a bit"), .shortcut(.zoomIn))
        try expectEqual(DesktopRequest.parse("zoom out"), .shortcut(.zoomOut))
        try expectEqual(DesktopRequest.parse("aleja un poco"), .shortcut(.zoomOut))
        try expectEqual(DesktopRequest.parse("make bigger"), nil, "Ambiguous 'make bigger' must go to visual model")
    }
}
