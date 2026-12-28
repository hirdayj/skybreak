import CloudglideCore
import Foundation

/// The engine with made-up screens and models. From Cloudglide's own test file, so that they run on Linux too.
enum EngineTests {
    static var all: [(String, () async throws -> Void)] { [
        ("multi display coordinate mapping", testMultiDisplayCoordinateMapping),
        ("safety policy and input ledger release", testSafetyPolicyAndInputLedgerRelease),
        ("confirmation intent classifier", testConfirmationIntentClassifier),
        ("memory store persistence and restart recovery", testMemoryStorePersistenceAndRestartRecovery),
        ("barge in cancellation prevents late actions", testBargeInCancellationPreventsLateActions),
        ("preemption by new instruction", testPreemptionByNewInstruction),
        ("stale frame rejection triggers reobservation", testStaleFrameRejectionTriggersReobservation),
        ("expired frame revalidation succeeds within25s", testExpiredFrameRevalidationSucceedsWithin25s),
        ("expired frame revalidation reobserves on any detail change", testExpiredFrameRevalidationReobservesOnAnyDetailChange),
        ("a long expired frame still counts when nothing changed", testLongExpiredFrameStillCountsWhenNothingChanged),
        ("decision frame acquisition uses latest only at start under250ms", testDecisionFrameAcquisitionUsesLatestOnlyAtStartUnder250ms),
        ("verification capture failure and action failure never succeed or repeat clicks", testVerificationCaptureFailureAndActionFailureNeverSucceedOrRepeatClicks),
        ("immediate cancellation during verification", testImmediateCancellationDuringVerification),
        ("consequential action denied by user is blocked", testConsequentialActionDeniedByUserIsBlocked),
        ("consequential action cancelled while awaiting confirmation", testConsequentialActionCancelledWhileAwaitingConfirmation),
        ("out of turn and mismatched confirmation rejected", testOutOfTurnAndMismatchedConfirmationRejected),
        ("early confirmation before continuation succeeds", testEarlyConfirmationBeforeContinuationSucceeds),
        ("frame revalidation after confirmation approval", testFrameRevalidationAfterConfirmationApproval),
    ] }

    static func testMultiDisplayCoordinateMapping() async throws {
        let primary = makeDisplay(id: 1, x: 0, y: 0, w: 1512, h: 982, scale: 2.0, primary: true)
        let leftExternal = makeDisplay(id: 2, x: -1920, y: 0, w: 1920, h: 1080, scale: 1.0, primary: false)
        let mapper = CoordinateMapper(primaryDisplayHeight: primary.cgBounds.height)

        let pCenter = mapper.imagePixelToCGScreenPoint(pixel: Point2D(x: 720, y: 450), imageWidth: 1440, imageHeight: 900, display: primary)
        try expectApprox(pCenter.x, 756.0, accuracy: 0.5)
        try expectApprox(pCenter.y, 491.0, accuracy: 0.5)

        let extPt = mapper.imagePixelToCGScreenPoint(pixel: Point2D(x: 960, y: 540), imageWidth: 1920, imageHeight: 1080, display: leftExternal)
        try expectApprox(extPt.x, -960.0, accuracy: 0.5)
        try expectApprox(extPt.y, 540.0, accuracy: 0.5)

        let clamped = mapper.imagePixelToCGScreenPoint(pixel: Point2D(x: 99999, y: -50), imageWidth: 1440, imageHeight: 900, display: primary)
        try expect(clamped.x < primary.cgBounds.maxX, "clamped X must stay inside display")
        try expect(clamped.y >= 0, "clamped Y must be non-negative")

        let appKitTop = mapper.cgPointToAppKitPoint(Point2D(x: 100, y: 0))
        try expectApprox(appKitTop.y, 982.0, accuracy: 0.01)
    }

    static func testSafetyPolicyAndInputLedgerRelease() async throws {
        let policy = SafetyPolicy()
        let credBlock = policy.assess(
            action: DesktopAction(kind: .click, x: 10, y: 10, reason: "Click unlock"),
            targetApp: "Passwords",
            bundleID: "com.apple.Passwords"
        )
        try expectEqual(credBlock.tier, .forbidden)

        let deleteConfirm = policy.assess(
            action: DesktopAction(kind: .pressKey, key: "backspace", modifiers: ["cmd"], reason: "Delete selected file"),
            targetApp: "Finder",
            bundleID: "com.apple.finder"
        )
        try expectEqual(deleteConfirm.tier, .consequential)

        let safeTyping = policy.assess(
            action: DesktopAction(kind: .typeText, text: "Hello Skybreak", reason: "Type greeting"),
            targetApp: "TextEdit",
            bundleID: "com.apple.TextEdit"
        )
        try expectEqual(safeTyping.tier, .reversible)

        let ledger = InputStateLedger()
        await ledger.markKeyDown("a")
        await ledger.markModifierDown("cmd")
        await ledger.markMouseDown("left")
        let hasHeld = await ledger.hasHeldInputs()
        try expect(hasHeld)

        let plan = await ledger.drainReleasePlan()
        try expectEqual(plan.keysToRelease, ["a"])
        try expectEqual(plan.modifiersToRelease, ["cmd"])
        try expectEqual(plan.mouseButtonsToRelease, ["left"])
        let emptyAfter = await ledger.hasHeldInputs()
        try expect(!emptyAfter)
    }

    static func testConfirmationIntentClassifier() async throws {
        let sendPending = PendingConfirmation(
            action: DesktopAction(kind: .click, x: 400, y: 300, reason: "Send message in Mail"),
            riskReason: "Sending message requires confirmation.",
            targetApp: "Mail"
        )
        for yesPhrase in [
            "dale hazlo", "sí", "sí dale", "hágale de una", "hazlo ya porfa",
            "claro, envíalo", "húndelo", "yes", "yeah go ahead", "go for it",
            "do it", "just do it", "let's do it", "sounds good", "sure thing",
            "uh-huh", "yep send it", "all good", "you're good", "ok confirm",
            "no problem, send it", "no hay problema, hazlo", "sí, manda el correo en Mail",
            "yes go ahead and send that message please", "Yes sir", "yes you can", "Yes, I said yes", "Yess", "yeah you may"
        ] {
            try expectEqual(
                ConfirmationIntentClassifier.classify(yesPhrase, pending: sendPending),
                .approve,
                "Expected '\(yesPhrase)' to approve confirmation"
            )
        }
        for noPhrase in [
            "no", "mejor no", "espérate", "cancela", "no lo hagas", "para",
            "wait a second", "hold on", "hold up", "not yet", "not now",
            "don't do it", "never mind", "scratch that", "skip it", "cancel",
            "no envíes eso", "sí pero no", "todavía no"
        ] {
            try expectEqual(
                ConfirmationIntentClassifier.classify(noPhrase, pending: sendPending),
                .deny,
                "Expected '\(noPhrase)' to deny confirmation"
            )
        }
        for newOrder in [
            "abre Spotify", "sí, mejor abre Chrome y busca noticias", "busca Karol G en YouTube",
            "yes open Chrome instead", "scroll down", "yes scroll down", "actually search YouTube", "go ahead and open Finder"
        ] {
            try expectEqual(
                ConfirmationIntentClassifier.classify(newOrder, pending: sendPending),
                .newInstruction,
                "Expected '\(newOrder)' to route as newInstruction"
            )
        }
        // Ambiguous replies must ask for clarification without executing or silently cancelling
        for unclear in [
            "maybe", "not sure", "I don't know", "hmm", "depends", "Guess.", "yes the blue", "this",
            "quizás", "tal vez", "no sé", "puede ser", "depende", "a ver"
        ] {
            try expectEqual(
                ConfirmationIntentClassifier.classify(unclear, pending: sendPending),
                .ambiguous,
                "Expected '\(unclear)' to route as ambiguous"
            )
        }
        try expectEqual(ConfirmationIntentClassifier.confirmationPromptHint(needsClarification: false), "Continue? Yes or no")
        try expectEqual(ConfirmationIntentClassifier.confirmationPromptHint(needsClarification: true), "Not clear. Continue? Yes or no")

        // Verify zero-token bilingual VoiceSleepClassifier (English + Spanish)
        for sleepPhrase in [
            "apágate", "apágate ya porfa", "quita el modo de voz", "desactiva el micro",
            "deja de escuchar", "duérmete", "silénciate", "hasta luego",
            "turn off", "turn yourself off", "turn off the mic please", "shut down",
            "shut off", "stop listening", "pause voice mode", "go to sleep",
            "stand down", "mute yourself", "mute the microphone", "exit voice mode",
            "disable voice", "i'm done", "that's all", "okay goodbye", "bye-bye"
        ] {
            try expect(
                VoiceSleepClassifier.shouldStopVoiceSession(sleepPhrase),
                "Expected '\(sleepPhrase)' to turn off voice mode"
            )
        }
        for nonSleepPhrase in [
            "apaga el Mac", "apaga la música", "para Spotify", "cierra Chrome",
            "abre YouTube", "apaga las notificaciones", "quita esa ventana",
            "turn off the Mac", "turn off Wi-Fi", "turn off the lights",
            "mute", "mute YouTube", "mute volume", "stop", "close Safari", "stop music",
            "that's it", "that's it, thank you", "turn that off", "turn this off please"
        ] {
            try expect(
                !VoiceSleepClassifier.shouldStopVoiceSession(nonSleepPhrase),
                "Expected '\(nonSleepPhrase)' NOT to falsely shut down voice mode"
            )
        }
    }

    static func testMemoryStorePersistenceAndRestartRecovery() async throws {
        let dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("cg-test-mem-\(UUID().uuidString).sqlite3").path
        defer { try? FileManager.default.removeItem(atPath: dbPath) }

        do {
            let store = try MemoryStore(databasePath: dbPath)
            let task = try await store.createTask(title: "Organize invoices", state: "interrupted", summary: "Paused before step 3")
            _ = try await store.upsertNote(scope: .preference, key: "language", content: "Prefer concise English replies")
            _ = try await store.upsertNote(scope: .global, key: "workspace", content: "Default editor is TextEdit")
            _ = try await store.upsertNote(scope: .task(task.id), key: "progress", content: "Completed April folder, May pending")
            try await store.appendHistory(taskID: task.id, role: "user", text: "Organize my April and May invoices")

            var rejected = false
            do {
                _ = try await store.upsertNote(scope: .global, key: "leak", content: "sk-1234567890abcdefghijklmnop")
            } catch MemoryError.secretRejected {
                rejected = true
            }
            try expect(rejected, "Secret guard must reject API keys")
        }

        let reopened = try MemoryStore(databasePath: dbPath)
        let resumable = try await reopened.latestResumableTask()
        try expectEqual(resumable?.title, "Organize invoices")
        try expectEqual(resumable?.state, "interrupted")

        let ftsHits = try await reopened.searchNotes(query: "English")
        try expectEqual(ftsHits.count, 1)
        try expectEqual(ftsHits.first?.key, "language")

        let ctxBlock = try await reopened.renderContextBlock(forTaskID: resumable!.id, queryHint: "invoices")
        try expect(ctxBlock.contains("Prefer concise English replies"))
        try expect(ctxBlock.contains("Completed April folder, May pending"))

        try await reopened.forgetNote(scope: .preference, key: "language")
        let remainingPrefs = try await reopened.listNotes(scope: .preference)
        try expect(remainingPrefs.isEmpty)
    }

    static func testBargeInCancellationPreventsLateActions() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1)])
        let desktop = FakeDesktopExecutor()
        let speech = FakeSpeechSink()

        let slowProvider = ScriptedModelProvider(
            decisions: [
                ModelDecision(
                    spokenReply: "Clicking now",
                    actions: [DesktopAction(kind: .click, x: 100, y: 100, reason: "Obsolete click")],
                    done: true
                )
            ],
            delayNs: 400_000_000
        )

        let engine = TurnEngine(provider: slowProvider, screen: screen, desktop: desktop, memory: store, speech: speech)
        let turnTask = Task { await engine.submitInstruction("Click the old button") }

        try await Task.sleep(nanoseconds: 50_000_000)
        let cancelMs = await engine.interrupt(reason: "User said stop")
        let result = await turnTask.value

        try expect(result.cancelled, "Turn should be marked cancelled")
        try expect(cancelMs < 100.0, "Cancel latency should be well under 100ms, got \(cancelMs)")

        let executed = await desktop.executedActions
        try expect(executed.isEmpty, "No late actions should execute after cancellation")
        let releases = await desktop.releaseCount
        try expect(releases >= 1, "releaseAllHeldInputs must be called on cancel")
        let stops = await speech.stopCount
        try expect(stops >= 1, "Speech must stop immediately on cancel")

        let task = try await store.latestResumableTask()
        try expectEqual(task?.state, "interrupted")
    }

    static func testPreemptionByNewInstruction() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1)])
        let desktop = FakeDesktopExecutor()

        let provider = ScriptedModelProvider(
            decisions: [
                ModelDecision(
                    spokenReply: "Old task",
                    actions: [DesktopAction(kind: .typeText, text: "OBSOLETE", reason: "Old typing")],
                    done: true
                ),
                ModelDecision(
                    spokenReply: "New corrected task",
                    actions: [DesktopAction(kind: .typeText, text: "CORRECTED", reason: "New typing")],
                    done: true
                )
            ],
            delayNs: 180_000_000
        )

        let engine = TurnEngine(provider: provider, screen: screen, desktop: desktop, memory: store, config: TurnEngineConfig(verificationSettleMs: 0))

        let first = Task { await engine.submitInstruction("Write OBSOLETE") }
        try await Task.sleep(nanoseconds: 40_000_000)
        let secondResult = await engine.submitInstruction("Actually write CORRECTED instead")
        let firstResult = await first.value

        try expect(firstResult.cancelled, "First turn should be preempted")
        try expect(secondResult.succeeded, "Second turn should succeed")
        let executed = await desktop.executedActions
        try expectEqual(executed.count, 1)
        try expectEqual(executed.first?.text, "CORRECTED")
    }

    static func testStaleFrameRejectionTriggersReobservation() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let initialFrame = makeFrame(seq: 1, hash: 0x0000_0000_0000_0000)
        let screen = FakeScreenCapture(frames: [initialFrame])
        let desktop = FakeDesktopExecutor()

        let provider = ScriptedModelProvider(
            decisions: [
                ModelDecision(
                    spokenReply: "Clicking button",
                    actions: [DesktopAction(kind: .click, x: 300, y: 300, reason: "Click target")],
                    needsVerification: false,
                    done: true
                ),
                ModelDecision(
                    spokenReply: "Re-observed new screen and clicked safely",
                    actions: [DesktopAction(kind: .click, x: 500, y: 500, reason: "Updated target")],
                    needsVerification: false,
                    done: true
                )
            ],
            onDecideHook: { ctx in
                if ctx.stepIndex == 0 {
                    let mutated = ScreenFrame(
                        sequence: 2,
                        monotonicMs: MonotonicClock.nowMs(),
                        display: ctx.frame.display,
                        imageWidth: 1440,
                        imageHeight: 900,
                        jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                        perceptualHash: 0xFFFF_FFFF_FFFF_FFFF,
                        frontmostApp: "TextEdit",
                        frontmostBundleID: "com.apple.TextEdit"
                    )
                    await screen.pushFrame(mutated)
                }
            }
        )

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            config: TurnEngineConfig(maxPreActionHashDelta: 8, maxStepsPerTurn: 3, verificationSettleMs: 10)
        )

        let result = await engine.submitInstruction("Click the save button")
        try expect(result.succeeded)
        try expectEqual(result.stepsExecuted, 2, "Engine should re-observe after stale frame rejection")

        let metrics = await engine.metricsSnapshot()
        try expectEqual(metrics.staleFrameRejections, 1)

        let executed = await desktop.executedActions
        try expectEqual(executed.count, 1)
        try expectEqual(executed.first?.x, 500.0)
    }

    static func testExpiredFrameRevalidationSucceedsWithin25s() async throws {
        let ax = "[0] Window \"Draft\" @(0,0 1440x900pt)\n  [1] Button \"Save\" @(420,260 80x32pt)"
        let hash: UInt64 = 0x1234_5678_9ABC_DEF0

        for expiredAgeMs in [12_000.0, 24_000.0] {
            let store = try MemoryStore(databasePath: ":memory:")
            let decisionFrame = makeFrame(
                seq: 10,
                hash: hash,
                ageMs: expiredAgeMs,
                app: "TextEdit",
                bundleID: "com.apple.TextEdit",
                windowTitle: "Draft",
                axSummary: ax
            )
            let revalFrame1 = makeFrame(
                seq: 11,
                hash: hash,
                ageMs: 0,
                app: "TextEdit",
                bundleID: "com.apple.TextEdit",
                windowTitle: "Draft",
                axSummary: ax
            )
            let revalFrame2 = makeFrame(
                seq: 12,
                hash: hash,
                ageMs: 0,
                app: "TextEdit",
                bundleID: "com.apple.TextEdit",
                windowTitle: "Draft",
                axSummary: ax
            )
            let verifyFrame = makeFrame(
                seq: 13,
                hash: 0x0F0F_0F0F_0F0F_0F0F,
                ageMs: 0,
                app: "TextEdit",
                bundleID: "com.apple.TextEdit",
                windowTitle: "Draft",
                axSummary: ax
            )
            // Initial latestFrame is >250ms old so TurnEngine takes the fresh decision frame.
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(makeFrame(seq: 9, hash: hash, ageMs: 500, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: ax))],
                freshFrames: [.success(decisionFrame), .success(revalFrame1), .success(revalFrame2), .success(verifyFrame)]
            )
            let desktop = FakeDesktopExecutor()
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(
                    spokenReply: "Clicking Save",
                    actions: [DesktopAction(kind: .click, x: 460, y: 276, reason: "Click Save")],
                    needsVerification: false,
                    done: true
                )
            ])

            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: store,
                config: TurnEngineConfig(maxFrameAgeMs: 8_000, maxStepsPerTurn: 3, verificationSettleMs: 0)
            )

            let result = await engine.submitInstruction("Click Save")
            try expect(result.succeeded, "Expired frame at \(Int(expiredAgeMs)) ms should revalidate when strictly unchanged")
            try expect(!result.cancelled)
            try expectEqual(result.stepsExecuted, 1, "Should execute in 1 step without re-observing")

            let metrics = await engine.metricsSnapshot()
            try expectEqual(metrics.staleFrameRejections, 0)
            let executed = await desktop.executedActions
            try expectEqual(executed.count, 1)
            try expectEqual(executed.first?.x, 460.0)
        }
    }

    static func testExpiredFrameRevalidationReobservesOnAnyDetailChange() async throws {
        let baseDisplay = makeDisplay(id: 1, x: 0, y: 0, w: 1440, h: 900, scale: 2.0, primary: true)
        let altDisplay = makeDisplay(id: 2, x: 1440, y: 0, w: 1440, h: 900, scale: 2.0, primary: false)
        let baseHash: UInt64 = 0x1234_5678_9ABC_DEF0
        let oneBitHash: UInt64 = baseHash ^ 0x1
        let baseAX = "[0] Window \"Draft\"\n  [1] Button \"Save\" @(300,300 60x28pt)"

        struct CaseSpec {
            let label: String
            let decisionFrame: ScreenFrame
            let revalResult: Result<ScreenFrame, Error>
        }

        let baseDecision = makeFrame(
            seq: 10, hash: baseHash, ageMs: 12_000,
            app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX,
            imageWidth: 1440, imageHeight: 900, display: baseDisplay
        )
        let cases: [CaseSpec] = [
            CaseSpec(
                label: "sequence not greater",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 10, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "revalidation frame also expired",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 12_000, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "empty app name",
                decisionFrame: makeFrame(seq: 10, hash: baseHash, ageMs: 12_000, app: "   ", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay),
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "   ", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "empty bundleID",
                decisionFrame: makeFrame(seq: 10, hash: baseHash, ageMs: 12_000, app: "TextEdit", bundleID: "", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay),
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "empty window title",
                decisionFrame: makeFrame(seq: 10, hash: baseHash, ageMs: 12_000, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "  ", axSummary: baseAX, display: baseDisplay),
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "  ", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "changed window title",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft - Edited", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "changed app bundle",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "Notes", bundleID: "com.apple.Notes", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "changed image size",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, imageWidth: 1280, imageHeight: 800, display: baseDisplay))
            ),
            CaseSpec(
                label: "changed display",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, display: altDisplay))
            ),
            CaseSpec(
                label: "1-bit perceptual hash diff",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: oneBitHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX, display: baseDisplay))
            ),
            CaseSpec(
                label: "empty axSummary",
                decisionFrame: makeFrame(seq: 10, hash: baseHash, ageMs: 12_000, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: "  \n ", display: baseDisplay),
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: "  \n ", display: baseDisplay))
            ),
            CaseSpec(
                label: "changed axSummary",
                decisionFrame: baseDecision,
                revalResult: .success(makeFrame(seq: 11, hash: baseHash, ageMs: 0, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: "[0] Window \"Draft\"\n  [1] Button \"Cancel\"", display: baseDisplay))
            ),
            CaseSpec(
                label: "capture error during revalidation",
                decisionFrame: baseDecision,
                revalResult: .failure(ScriptedTestError.captureUnavailable("Temporary capture error"))
            )
        ]

        for item in cases {
            let store = try MemoryStore(databasePath: ":memory:")
            let reobservedFrame = makeFrame(
                seq: 12, hash: baseHash, ageMs: 0,
                app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Draft", axSummary: baseAX,
                display: baseDisplay
            )
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(makeFrame(seq: 9, ageMs: 500, display: baseDisplay))],
                freshFrames: [.success(item.decisionFrame), item.revalResult, .success(reobservedFrame)],
                topology: [baseDisplay]
            )
            let desktop = FakeDesktopExecutor()
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(
                    spokenReply: "",
                    actions: [DesktopAction(kind: .click, x: 320, y: 310, reason: "Click Save")],
                    done: true
                ),
                ModelDecision(
                    spokenReply: "Re-observed",
                    actions: [],
                    done: true
                )
            ])

            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: store,
                config: TurnEngineConfig(maxFrameAgeMs: 8_000, maxPreActionHashDelta: 10, maxStepsPerTurn: 2, verificationSettleMs: 0)
            )

            let result = await engine.submitInstruction("Click Save (\(item.label))")
            try expect(result.succeeded, "Case '\(item.label)' should recover via re-observation on step 2")
            try expectEqual(result.stepsExecuted, 2, "Case '\(item.label)' must re-observe on step 2")
            try expect(await desktop.executedActions.isEmpty, "Case '\(item.label)' must not execute expired action")
            try expectEqual(result.outcomes.first?.skippedDueToStaleFrame, true, "Case '\(item.label)' must mark skippedDueToStaleFrame")
            let metrics = await engine.metricsSnapshot()
            try expectEqual(metrics.staleFrameRejections, 1, "Case '\(item.label)' must record 1 stale rejection")
        }
    }

    static func testLongExpiredFrameStillCountsWhenNothingChanged() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let ax = "[0] Window \"Editor\"\n  [1] Button \"Run\""
        let hash: UInt64 = 0xABCD_EF01_2345_6789
        let decisionFrame = makeFrame(
            seq: 20, hash: hash, ageMs: 26_000,
            app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Editor", axSummary: ax
        )
        let identicalFresh = makeFrame(
            seq: 21, hash: hash, ageMs: 0,
            app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Editor", axSummary: ax
        )
        let screen = ScriptedScreenCapture(
            latestFrames: [.success(makeFrame(seq: 19, hash: hash, ageMs: 500, app: "TextEdit", bundleID: "com.apple.TextEdit", windowTitle: "Editor", axSummary: ax))],
            freshFrames: [.success(decisionFrame), .success(identicalFresh)]
        )
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "Running",
                actions: [DesktopAction(kind: .click, x: 200, y: 200, reason: "Click Run")],
                done: true
            ),
            ModelDecision(
                spokenReply: "Should not re-observe",
                actions: [],
                done: true
            )
        ])

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            config: TurnEngineConfig(maxFrameAgeMs: 8_000, maxStepsPerTurn: 3, verificationSettleMs: 0)
        )

        let result = await engine.submitInstruction("Click Run")
        // A model or a question may take half a minute. The very same screen is still good.
        try expect(result.succeeded, result.finalReply)
        try expectEqual(result.stepsExecuted, 1)
        try expectEqual(await desktop.executedActions.count, 1)

        let metrics = await engine.metricsSnapshot()
        try expectEqual(metrics.staleFrameRejections, 0)
        try expectEqual(metrics.succeededTurns, 1)
    }

    static func testDecisionFrameAcquisitionUsesLatestOnlyAtStartUnder250ms() async throws {
        // 1. Warm latestFrame (<250ms) at turn start is reused with 0 fresh captures.
        do {
            let store = try MemoryStore(databasePath: ":memory:")
            let warmLatest = makeFrame(seq: 5, ageMs: 80)
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(warmLatest)],
                freshFrames: [.success(makeFrame(seq: 6, ageMs: 0))]
            )
            let desktop = FakeDesktopExecutor()
            actor ContextRecorder {
                var sequences: [UInt64] = []
                func record(_ seq: UInt64) { sequences.append(seq) }
            }
            let recorder = ContextRecorder()
            let provider = ScriptedModelProvider(
                decisions: [ModelDecision(spokenReply: "Done", actions: [], done: true)],
                onDecideHook: { ctx in await recorder.record(ctx.frame.sequence) }
            )
            let engine = TurnEngine(provider: provider, screen: screen, desktop: desktop, memory: store)

            let result = await engine.submitInstruction("What is on screen?")
            try expect(result.succeeded)
            try expectEqual(await screen.latestFrameCalls, 1)
            try expectEqual(await screen.freshFrameCalls, 0)
            try expectEqual(await recorder.sequences, [5])
        }

        // 2. Stale latestFrame (>=250ms) at turn start falls back to captureFreshFrame().
        do {
            let store = try MemoryStore(databasePath: ":memory:")
            let oldLatest = makeFrame(seq: 5, ageMs: 300)
            let freshStart = makeFrame(seq: 6, ageMs: 0)
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(oldLatest)],
                freshFrames: [.success(freshStart)]
            )
            let desktop = FakeDesktopExecutor()
            actor ContextRecorder {
                var sequences: [UInt64] = []
                func record(_ seq: UInt64) { sequences.append(seq) }
            }
            let recorder = ContextRecorder()
            let provider = ScriptedModelProvider(
                decisions: [ModelDecision(spokenReply: "Done", actions: [], done: true)],
                onDecideHook: { ctx in await recorder.record(ctx.frame.sequence) }
            )
            let engine = TurnEngine(provider: provider, screen: screen, desktop: desktop, memory: store)

            let result = await engine.submitInstruction("What is on screen?")
            try expect(result.succeeded)
            try expectEqual(await screen.latestFrameCalls, 1)
            try expectEqual(await screen.freshFrameCalls, 1)
            try expectEqual(await recorder.sequences, [6])
        }

        // 3. Subsequent decision steps (step > 0) always capture fresh and never call latestFrame() again.
        do {
            let store = try MemoryStore(databasePath: ":memory:")
            let warmLatest = makeFrame(seq: 10, hash: 0x0000_0000_0000_0000, ageMs: 50)
            let preActionFresh = makeFrame(seq: 11, hash: 0x0000_0000_0000_0000, ageMs: 0)
            let verifyFresh = makeFrame(seq: 12, hash: 0x0000_0000_0000_0000, ageMs: 0)
            let step1Fresh = makeFrame(seq: 13, hash: 0x0000_0000_0000_0000, ageMs: 0)
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(warmLatest)],
                freshFrames: [.success(preActionFresh), .success(verifyFresh), .success(step1Fresh)]
            )
            let desktop = FakeDesktopExecutor()
            actor ContextRecorder {
                var sequences: [UInt64] = []
                func record(_ seq: UInt64) { sequences.append(seq) }
            }
            let recorder = ContextRecorder()
            let provider = ScriptedModelProvider(
                decisions: [
                    ModelDecision(
                        spokenReply: "Typing",
                        actions: [DesktopAction(kind: .typeText, text: "hi", reason: "Type text")],
                        needsVerification: true,
                        done: false
                    ),
                    ModelDecision(
                        spokenReply: "Verified",
                        actions: [],
                        needsVerification: false,
                        done: true
                    )
                ],
                onDecideHook: { ctx in await recorder.record(ctx.frame.sequence) }
            )
            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: store,
                config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 0)
            )

            let result = await engine.submitInstruction("Type hi and verify")
            try expect(result.succeeded)
            try expectEqual(result.stepsExecuted, 2)
            try expectEqual(await screen.latestFrameCalls, 1, "latestFrame must only be used at step 0")
            try expectEqual(await screen.freshFrameCalls, 3, "pre-action + verification + step 1 decision must be fresh")
            try expectEqual(await recorder.sequences, [10, 13])
        }
    }

    static func testVerificationCaptureFailureAndActionFailureNeverSucceedOrRepeatClicks() async throws {
        // 1. Verification capture failure after click must fail turn and never repeat click.
        do {
            let store = try MemoryStore(databasePath: ":memory:")
            let startFrame = makeFrame(seq: 1, ageMs: 50)
            let preAction1 = makeFrame(seq: 2, ageMs: 0)
            let preAction2 = makeFrame(seq: 3, ageMs: 0)
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(startFrame)],
                freshFrames: [
                    .success(preAction1),
                    .success(preAction2),
                    .failure(ScriptedTestError.captureUnavailable("Display disconnected"))
                ]
            )
            let desktop = ControllableDesktopExecutor(behaviors: [.succeed])
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(
                    spokenReply: "Clicking button",
                    actions: [
                        DesktopAction(kind: .click, x: 200, y: 200, reason: "Click submit"),
                        DesktopAction(kind: .finish, reason: "Done")
                    ],
                    needsVerification: true,
                    done: true
                )
            ])
            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: store,
                config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 0)
            )

            let result = await engine.submitInstruction("Click submit")
            try expect(!result.succeeded, "Verification capture failure must not mark turn as succeeded")
            try expect(!result.cancelled)
            try expect(result.finalReply.hasPrefix(TurnEngine.screenProblem), result.finalReply)
            try expectEqual(await desktop.executedActions.count, 1, "Must never repeat click after verification capture failure")
            let metrics = await engine.metricsSnapshot()
            try expectEqual(metrics.succeededTurns, 0)
        }

        // 2. Action returning succeeded=false stops immediately without executing remaining clicks or looping.
        do {
            let store = try MemoryStore(databasePath: ":memory:")
            let frame = makeFrame(seq: 1, ageMs: 50)
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(frame)],
                freshFrames: [.success(makeFrame(seq: 2, ageMs: 0))]
            )
            let desktop = ControllableDesktopExecutor(behaviors: [.returnFailure("Target not clickable")])
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(
                    spokenReply: "Clicking twice",
                    actions: [
                        DesktopAction(kind: .click, x: 150, y: 150, reason: "First click"),
                        DesktopAction(kind: .click, x: 250, y: 250, reason: "Second click")
                    ],
                    needsVerification: true,
                    done: true
                )
            ])
            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: store,
                config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 0)
            )

            let result = await engine.submitInstruction("Click both")
            try expect(!result.succeeded, "Failed action outcome must fail the turn")
            try expect(!result.cancelled)
            try expectEqual(result.finalReply, "That didn't work. Target not clickable")
            try expectEqual(await desktop.executedActions.count, 1, "Must not execute follow-up or retry clicks after failure")
            try expect(await desktop.releaseCount >= 1, "Held inputs must be released on action failure")
            let metrics = await engine.metricsSnapshot()
            try expectEqual(metrics.succeededTurns, 0)
        }

        // 3. Action throwing error stops immediately without repeating clicks.
        do {
            let store = try MemoryStore(databasePath: ":memory:")
            let frame = makeFrame(seq: 1, ageMs: 50)
            let screen = ScriptedScreenCapture(
                latestFrames: [.success(frame)],
                freshFrames: [.success(makeFrame(seq: 2, ageMs: 0))]
            )
            let desktop = ControllableDesktopExecutor(behaviors: [.throwError("AX click denied")])
            let provider = ScriptedModelProvider(decisions: [
                ModelDecision(
                    spokenReply: "Clicking",
                    actions: [
                        DesktopAction(kind: .click, x: 150, y: 150, reason: "First click"),
                        DesktopAction(kind: .click, x: 250, y: 250, reason: "Second click")
                    ],
                    done: true
                )
            ])
            let engine = TurnEngine(
                provider: provider,
                screen: screen,
                desktop: desktop,
                memory: store,
                config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 0)
            )

            let result = await engine.submitInstruction("Click once")
            try expect(!result.succeeded, "Thrown action error must fail the turn")
            try expect(!result.cancelled)
            try expectEqual(result.finalReply, "That didn't work. AX click denied")
            try expectEqual(await desktop.executedActions.count, 1, "Must not repeat click after thrown error")
            try expect(await desktop.releaseCount >= 1)
            let metrics = await engine.metricsSnapshot()
            try expectEqual(metrics.succeededTurns, 0)
        }
    }

    static func testImmediateCancellationDuringVerification() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let frame = makeFrame(seq: 1, ageMs: 50)
        let screen = ScriptedScreenCapture(
            latestFrames: [.success(frame)],
            freshFrames: [.success(makeFrame(seq: 2, ageMs: 0))]
        )
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "",
                actions: [DesktopAction(kind: .typeText, text: "hello", reason: "Type")],
                needsVerification: true,
                done: false
            )
        ])
        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            config: TurnEngineConfig(maxStepsPerTurn: 3, verificationSettleMs: 600)
        )

        let turnTask = Task { await engine.submitInstruction("Type and verify") }
        try await Task.sleep(for: .milliseconds(80))
        let cancelMs = await engine.interrupt(reason: "Stop during verification")
        let result = await turnTask.value

        try expect(result.cancelled, "Turn cancelled during verification must return cancelled=true")
        try expect(!result.succeeded)
        try expect(cancelMs < 100.0, "Cancel latency must be under 100ms, got \(cancelMs)")
        try expect(await desktop.releaseCount >= 1)
        let metrics = await engine.metricsSnapshot()
        try expectEqual(metrics.cancelledTurns, 1)
        try expectEqual(metrics.succeededTurns, 0)
    }

    static func testConsequentialActionDeniedByUserIsBlocked() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1, app: "Finder", bundleID: "com.apple.finder")])
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "Deleting file",
                actions: [DesktopAction(kind: .pressKey, key: "backspace", modifiers: ["cmd"], reason: "Move file to Trash")],
                done: true
            )
        ])

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            safety: SafetyPolicy(requireConfirmationForConsequential: true),
            config: TurnEngineConfig(verificationSettleMs: 0)
        )

        let turnTask = Task { await engine.submitInstruction("Delete this file") }
        try await Task.sleep(nanoseconds: 60_000_000)

        let currentState = await engine.currentState()
        if case .awaitingConfirmation = currentState {
            await engine.respondToConfirmation(approved: false)
        } else {
            throw TestFailure(message: "Expected awaitingConfirmation state, got \(currentState)")
        }

        let result = await turnTask.value
        try expect(!result.succeeded)
        try expectEqual(result.finalReply, TurnEngine.deniedReply)
        let executed = await desktop.executedActions
        try expect(executed.isEmpty, "Denied consequential action must never execute")
        try expect(result.outcomes.first?.detail.hasPrefix("The person said no to this.") == true)
    }

    static func testConsequentialActionCancelledWhileAwaitingConfirmation() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1, app: "Finder", bundleID: "com.apple.finder")])
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "",
                actions: [DesktopAction(kind: .pressKey, key: "backspace", modifiers: ["cmd"], reason: "Delete file")],
                done: true
            )
        ])

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            safety: SafetyPolicy(requireConfirmationForConsequential: true),
            config: TurnEngineConfig(verificationSettleMs: 0)
        )

        let turnTask = Task { await engine.submitInstruction("Elimina este archivo") }
        try await Task.sleep(nanoseconds: 60_000_000)

        let pendingID: String
        if case .awaitingConfirmation(let pending) = await engine.currentState() {
            pendingID = pending.id
        } else {
            throw TestFailure(message: "Expected awaitingConfirmation state before cancellation")
        }

        _ = await engine.interrupt(reason: "User cancelled authorization")
        await engine.respondToConfirmation(approved: true, id: pendingID)
        await engine.respondToConfirmation(approved: true)

        let result = await turnTask.value
        try expect(result.cancelled, "Cancelled confirmation must mark turn as cancelled")
        try expect(!result.succeeded, "Cancelled confirmation must not succeed")
        let executed = await desktop.executedActions
        try expect(executed.isEmpty, "Cancelled consequential action must never execute")
    }

    static func testOutOfTurnAndMismatchedConfirmationRejected() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1, app: "Finder", bundleID: "com.apple.finder")])
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "",
                actions: [DesktopAction(kind: .pressKey, key: "backspace", modifiers: ["cmd"], reason: "Delete file 1")],
                done: true
            ),
            ModelDecision(
                spokenReply: "",
                actions: [DesktopAction(kind: .pressKey, key: "q", modifiers: ["cmd"], reason: "Quit app")],
                done: true
            )
        ])

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            safety: SafetyPolicy(requireConfirmationForConsequential: true),
            config: TurnEngineConfig(verificationSettleMs: 0)
        )

        // Out-of-turn approval before any pending confirmation exists must be ignored.
        await engine.respondToConfirmation(approved: true)
        await engine.respondToConfirmation(approved: true, id: "stray-id")

        let turn1 = Task { await engine.submitInstruction("Elimina archivo 1") }
        try await Task.sleep(nanoseconds: 60_000_000)

        let pending1ID: String
        if case .awaitingConfirmation(let p1) = await engine.currentState() {
            pending1ID = p1.id
        } else {
            throw TestFailure(message: "Out-of-turn approval should not auto-approve pending 1")
        }

        // Mismatched id must not resolve pending 1.
        await engine.respondToConfirmation(approved: true, id: "non-matching-id")
        try await Task.sleep(nanoseconds: 30_000_000)
        if case .awaitingConfirmation(let stillP1) = await engine.currentState() {
            try expectEqual(stillP1.id, pending1ID)
        } else {
            throw TestFailure(message: "Mismatched confirmation ID should not resolve active pending")
        }
        try expect(await desktop.executedActions.isEmpty)

        // Interrupt turn 1 and start turn 2; old pending1ID must not transfer to pending 2.
        _ = await engine.interrupt(reason: "Switching tasks")
        let res1 = await turn1.value
        try expect(res1.cancelled)

        let turn2 = Task { await engine.submitInstruction("Cierra Finder") }
        try await Task.sleep(nanoseconds: 60_000_000)

        let pending2ID: String
        if case .awaitingConfirmation(let p2) = await engine.currentState() {
            pending2ID = p2.id
            try expect(pending2ID != pending1ID, "Each confirmation must have a distinct id")
        } else {
            throw TestFailure(message: "Expected awaitingConfirmation for turn 2")
        }

        await engine.respondToConfirmation(approved: true, id: pending1ID)
        try await Task.sleep(nanoseconds: 30_000_000)
        if case .awaitingConfirmation(let stillP2) = await engine.currentState() {
            try expectEqual(stillP2.id, pending2ID)
        } else {
            throw TestFailure(message: "Old pending ID must not transfer approval to pending 2")
        }
        try expect(await desktop.executedActions.isEmpty)

        await engine.respondToConfirmation(approved: false, id: pending2ID)
        let res2 = await turn2.value
        try expect(!res2.succeeded)
        try expect(await desktop.executedActions.isEmpty)
    }

    static func testEarlyConfirmationBeforeContinuationSucceeds() async throws {
        struct ImmediateApprover: TurnEventListener {
            let engine: TurnEngine
            func onEvent(_ event: TurnEvent) async {
                if case .confirmationRequired(let pending) = event {
                    await engine.respondToConfirmation(approved: true, id: pending.id)
                }
            }
        }

        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1, app: "Finder", bundleID: "com.apple.finder")])
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "",
                actions: [DesktopAction(kind: .pressKey, key: "backspace", modifiers: ["cmd"], reason: "Delete file")],
                done: true
            )
        ])

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            safety: SafetyPolicy(requireConfirmationForConsequential: true),
            config: TurnEngineConfig(verificationSettleMs: 0)
        )
        _ = await engine.addListener(ImmediateApprover(engine: engine))

        let result = await engine.submitInstruction("Elimina archivo con aprobación inmediata")
        try expect(result.succeeded, "Approval during confirmationRequired listener must not be lost")
        try expect(!result.cancelled)
        let executed = await desktop.executedActions
        try expectEqual(executed.count, 1)
    }

    static func testFrameRevalidationAfterConfirmationApproval() async throws {
        let store = try MemoryStore(databasePath: ":memory:")
        let screen = FakeScreenCapture(frames: [makeFrame(seq: 1, hash: 0x0000_0000_0000_0000, app: "Finder", bundleID: "com.apple.finder")])
        let desktop = FakeDesktopExecutor()
        let provider = ScriptedModelProvider(decisions: [
            ModelDecision(
                spokenReply: "",
                actions: [DesktopAction(kind: .pressKey, key: "backspace", modifiers: ["cmd"], reason: "Delete file")],
                done: true
            ),
            ModelDecision(
                spokenReply: "",
                actions: [],
                done: true
            )
        ])

        let engine = TurnEngine(
            provider: provider,
            screen: screen,
            desktop: desktop,
            memory: store,
            safety: SafetyPolicy(requireConfirmationForConsequential: true),
            config: TurnEngineConfig(maxPreActionHashDelta: 8, maxStepsPerTurn: 2, verificationSettleMs: 0)
        )

        let turnTask = Task { await engine.submitInstruction("Elimina archivo") }
        try await Task.sleep(nanoseconds: 60_000_000)

        let pendingID: String
        if case .awaitingConfirmation(let pending) = await engine.currentState() {
            pendingID = pending.id
        } else {
            throw TestFailure(message: "Expected awaitingConfirmation state")
        }

        // Mutate the active screen while waiting for approval.
        await screen.pushFrame(makeFrame(seq: 2, hash: 0xFFFF_FFFF_FFFF_FFFF, app: "TextEdit", bundleID: "com.apple.TextEdit"))
        await engine.respondToConfirmation(approved: true, id: pendingID)

        let result = await turnTask.value
        try expect(result.succeeded)
        try expectEqual(result.stepsExecuted, 2, "Stale frame after approval must trigger re-observation")
        let executed = await desktop.executedActions
        try expect(executed.isEmpty, "Approved consequential action must not execute after window changed")
        let metrics = await engine.metricsSnapshot()
        try expectEqual(metrics.staleFrameRejections, 1)
    }
}
