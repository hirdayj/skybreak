import Foundation

// MARK: - Decoupled Service Protocols

public enum StreamingDecisionChunk: Sendable {
    case action(DesktopAction, index: Int)
    case annotation(ScreenAnnotation, index: Int)
    case statusLabel(String)
}

/// Only locally authored, credential-free messages may bypass the generic model error.
public protocol UserFacingProviderError: LocalizedError {}

/// An error that knows whether anything happened before it.
public protocol HarmlessFailure: Error { var didNothing: Bool { get } }

/// A picture that isn't taken on purpose. `why` is for the owner. Nil when it failed for another reason.
public protocol KeptPrivate: Error { var why: String? { get } }

public protocol ModelProvider: Sendable {
    var capabilities: ProviderCapabilities { get }
    func healthCheck() async -> ProviderHealth
    func decide(context: TurnContext) async throws -> ModelDecision
    func decideStreaming(
        context: TurnContext,
        onChunk: @escaping @Sendable (StreamingDecisionChunk) async -> Void
    ) async throws -> ModelDecision
    func warmUp() async
    func shutdown() async
}

public extension ModelProvider {
    func decideStreaming(
        context: TurnContext,
        onChunk: @escaping @Sendable (StreamingDecisionChunk) async -> Void
    ) async throws -> ModelDecision {
        try await decide(context: context)
    }
    func warmUp() async {}
    func shutdown() async {}
}

public protocol ScreenCaptureProvider: Sendable {
    func latestFrame() async throws -> ScreenFrame
    func captureFreshFrame() async throws -> ScreenFrame
    func currentDisplayTopology() async -> [DisplayDescriptor]
    /// The same picture with a sharp close-up of one part below it. The same picture when it can't.
    func closeUp(of region: Rect2D, in frame: ScreenFrame) async throws -> ScreenFrame
}

public extension ScreenCaptureProvider {
    func closeUp(of region: Rect2D, in frame: ScreenFrame) async throws -> ScreenFrame { frame }
}

public protocol DesktopToolExecutor: Sendable {
    func execute(action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> ActionOutcome
    func releaseAllHeldInputs() async
    /// Moves the real pointer to where `action` will act and returns once it has arrived there.
    /// Returns `false` when the executor does not move a pointer for this action; the engine then
    /// falls back to a fixed dwell before revalidating the frame.
    func preparePointer(for action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> Bool
    /// What `action` lands on: the control under a click, or what has the focus for a key. `end`: where a drag ends.
    /// Nil when this executor can't tell, and then the model's own words are all there is.
    func target(of action: DesktopAction, end: Bool, frame: ScreenFrame, mapper: CoordinateMapper) async -> StepTarget?
}

extension DesktopToolExecutor {
    public func preparePointer(for action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> Bool {
        false
    }
    public func target(of action: DesktopAction, end: Bool, frame: ScreenFrame, mapper: CoordinateMapper) async -> StepTarget? { nil }
}

public protocol SpeechOutputSink: Sendable {
    func speak(_ text: String) async
    func stopImmediately() async
}

public protocol TurnEventListener: Sendable {
    func onEvent(_ event: TurnEvent) async
}

public struct NoopSpeechOutput: SpeechOutputSink {
    public init() {}
    public func speak(_ text: String) async {}
    public func stopImmediately() async {}
}

public struct TurnEngineConfig: Sendable {
    /// Maximum age of a frame before pointer/keyboard actions require strict revalidation.
    public let maxFrameAgeMs: Double
    /// Maximum perceptual hash Hamming distance allowed between decision frame and pre-action frame.
    public let maxPreActionHashDelta: Int
    /// Maximum autonomous observe-decide-act-verify cycles per user instruction.
    public let maxStepsPerTurn: Int
    /// Post-action settle wait before capturing the verification frame.
    public let verificationSettleMs: UInt64
    /// Minimum quiet period (ms) after physical user mouse/keyboard input before resuming autonomous clicks.
    public let userInterventionQuietMs: Double
    /// Maximum age (ms) for reusing `latestFrame()` at turn start before capturing a fresh frame.
    public let initialLatestFrameMaxAgeMs: Double
    /// Wall-clock budget (ms) per turn for steps that only wait on a long-running operation (export, render, download).
    /// Waiting steps do not consume `maxStepsPerTurn`; once this budget is spent the turn ends with a resumable reply.
    public let maxWaitPerTurnMs: Double
    /// Delay (ms) between re-observations while the screen shows an operation still progressing.
    public let progressPollMs: UInt64
    /// How long to wait before the one new try after a busy model. A lost one is tried sooner.
    public let modelRetryMs: Int
    /// Steps from one answer, before the model looks again.
    public let mostStepsPerLook: Int
    /// The longest wait for the screen to react to a click or a Return. Other steps wait a third of it.
    public let mostSettleMs: Double
    /// A job that gets somewhere starts its steps again, up to so many looks in all. 0: it ends after `maxStepsPerTurn`.
    public let mostLooks: Int
    /// How often a model that doesn't answer is asked again once the job has begun.
    public let modelTries: Int

    /// For the app. The owner may be away, so a job only ends when it is done, stuck or stopped.
    public static let longWork = TurnEngineConfig(maxWaitPerTurnMs: 1_800_000, mostLooks: 200, modelTries: 5)

    public init(
        maxFrameAgeMs: Double = 8_000,
        maxPreActionHashDelta: Int = 10,
        maxStepsPerTurn: Int = 14,
        verificationSettleMs: UInt64 = 220,
        userInterventionQuietMs: Double = 600,
        initialLatestFrameMaxAgeMs: Double = 250,
        maxWaitPerTurnMs: Double = 300_000,
        progressPollMs: UInt64 = 1_000,
        modelRetryMs: Int = 1_600,
        mostStepsPerLook: Int = 6,
        mostSettleMs: Double = 1_500,
        mostLooks: Int = 0,
        modelTries: Int = 1
    ) {
        self.maxFrameAgeMs = maxFrameAgeMs
        self.maxPreActionHashDelta = maxPreActionHashDelta
        self.maxStepsPerTurn = maxStepsPerTurn
        self.verificationSettleMs = verificationSettleMs
        self.userInterventionQuietMs = userInterventionQuietMs
        self.initialLatestFrameMaxAgeMs = initialLatestFrameMaxAgeMs
        self.maxWaitPerTurnMs = maxWaitPerTurnMs
        self.progressPollMs = progressPollMs
        self.modelRetryMs = modelRetryMs
        self.mostStepsPerLook = mostStepsPerLook
        self.mostSettleMs = mostSettleMs
        self.mostLooks = mostLooks
        self.modelTries = modelTries
    }
}

public struct TurnResult: Sendable {
    public let turnID: String
    public let taskID: Int64
    public let succeeded: Bool
    public let cancelled: Bool
    public let finalReply: String
    public let outcomes: [ActionOutcome]
    public let stepsExecuted: Int
    /// The model or the screen couldn't be reached. Nothing is wrong with the request, so it is worth another try later.
    public let trouble: ModelTrouble?

    public init(
        turnID: String,
        taskID: Int64,
        succeeded: Bool,
        cancelled: Bool,
        finalReply: String,
        outcomes: [ActionOutcome],
        stepsExecuted: Int,
        trouble: ModelTrouble? = nil
    ) {
        self.trouble = trouble
        self.turnID = turnID
        self.taskID = taskID
        self.succeeded = succeeded
        self.cancelled = cancelled
        self.finalReply = finalReply
        self.outcomes = outcomes
        self.stepsExecuted = stepsExecuted
    }
}

/// Real-time turn and task coordinator.
///
/// Guarantees:
/// - Strict turn epochs: an interruption or new instruction immediately invalidates stale work.
/// - FrameFence: never executes coordinate actions against an expired or visually mutated screen.
/// - Safe cancellation: cancels in-flight provider call, halts pending actions, releases held keys/buttons,
///   stops speech output immediately, and checkpoints task continuity to SQLite memory.
/// - Consequential action gating: pauses for explicit user approval when SafetyPolicy flags risk.
public actor TurnEngine {
    private var provider: any ModelProvider
    private let screen: any ScreenCaptureProvider
    private let desktop: any DesktopToolExecutor
    private let memory: MemoryStore
    private var safety: SafetyPolicy
    private let judge: (any StepJudge)?
    private let speech: any SpeechOutputSink
    private let config: TurnEngineConfig

    private var listeners: [UUID: any TurnEventListener] = [:]
    private var state: AssistantState = .idle
    private var currentTask: TaskRecord?
    private var activeEpoch: UInt64 = 0
    private var activeTurnTask: Task<TurnResult, Never>?
    private var paused: Bool = false
    private var lastUserPhysicalInputMs: Double = 0

    /// The picture taken after the last step, for the next look.
    private var nextLook: ScreenFrame?
    /// A close-up is for reading, so it may be a little older.
    private var closeUpTaken = false

    // Confirmation state
    private var pendingConfirmation: PendingConfirmation?
    private var pendingConfirmationEpoch: UInt64?
    private var confirmationDecision: (id: String, approved: Bool)?
    private var confirmationContinuation: (id: String, continuation: CheckedContinuation<Bool, Never>)?

    // Latency & outcome metrics
    private var voiceToIntentSamples: [Double] = []
    private var intentToFirstActionSamples: [Double] = []
    private var actionToVerificationSamples: [Double] = []
    private var cancellationSamples: [Double] = []
    private var totalTurns: Int = 0
    private var succeededTurns: Int = 0
    private var cancelledTurns: Int = 0
    private var staleFrameRejections: Int = 0
    private var totalInputTokens: Int = 0
    private var totalOutputTokens: Int = 0

    public init(
        provider: any ModelProvider,
        screen: any ScreenCaptureProvider,
        desktop: any DesktopToolExecutor,
        memory: MemoryStore,
        safety: SafetyPolicy = SafetyPolicy(),
        judge: (any StepJudge)? = nil,
        speech: any SpeechOutputSink = NoopSpeechOutput(),
        config: TurnEngineConfig = TurnEngineConfig()
    ) {
        self.provider = provider
        self.screen = screen
        self.desktop = desktop
        self.memory = memory
        self.safety = safety
        self.judge = judge
        self.speech = speech
        self.config = config
    }

    public func addListener(_ listener: any TurnEventListener) -> UUID {
        let id = UUID()
        listeners[id] = listener
        return id
    }

    public func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    public func setProvider(_ newProvider: any ModelProvider) {
        self.provider = newProvider
    }

    /// Whether sending, deleting and the like wait for Allow. Paying always does, and password apps stay blocked either way.
    public func setAsksFirst(_ asks: Bool) {
        safety = SafetyPolicy(
            forbiddenBundleIDs: safety.forbiddenBundleIDs,
            consequentialBundleIDs: safety.consequentialBundleIDs,
            requireConfirmationForConsequential: asks
        )
    }

    public func currentState() -> AssistantState {
        state
    }

    /// What was said before is gone, so the next request starts from nothing.
    public func forgetTalk() { currentTask = nil }

    public func currentTaskRecord() -> TaskRecord? {
        currentTask
    }

    public func resumeLastTaskIfAvailable() async -> TaskRecord? {
        if let existing = currentTask { return existing }
        if let resumable = try? await memory.latestResumableTask() {
            currentTask = resumable
            return resumable
        }
        return nil
    }

    public func notifyPhysicalUserInput(isEscape: Bool = false) async {
        lastUserPhysicalInputMs = MonotonicClock.nowMs()
        if activeTurnTask != nil {
            await interrupt(reason: isEscape ? "Escape" : "Manual control")
        }
    }

    public func pause() async {
        paused = true
        await interrupt(reason: "Paused by user")
        await setState(.paused)
    }

    public func respondToConfirmation(approved: Bool, id: String? = nil) async {
        guard let current = pendingConfirmation else { return }
        if let id, id != current.id { return }
        guard pendingConfirmationEpoch == activeEpoch, !paused else {
            cancelConfirmation(id: current.id)
            return
        }

        pendingConfirmation = nil
        pendingConfirmationEpoch = nil

        if let active = confirmationContinuation, active.id == current.id {
            confirmationContinuation = nil
            confirmationDecision = nil
            active.continuation.resume(returning: approved)
        } else {
            confirmationDecision = (id: current.id, approved: approved)
        }
    }

    private func cancelConfirmation(id: String) {
        if pendingConfirmation?.id == id {
            pendingConfirmation = nil
            pendingConfirmationEpoch = nil
        }
        if confirmationDecision?.id == id {
            confirmationDecision = nil
        }
        if let active = confirmationContinuation, active.id == id {
            confirmationContinuation = nil
            active.continuation.resume(returning: false)
        }
    }

    private func waitForConfirmation(pending: PendingConfirmation, epoch: UInt64) async -> Bool {
        if isCancelled(epoch: epoch) {
            cancelConfirmation(id: pending.id)
            return false
        }
        if let decision = confirmationDecision, decision.id == pending.id {
            confirmationDecision = nil
            return decision.approved
        }
        guard pendingConfirmation?.id == pending.id, pendingConfirmationEpoch == epoch else {
            return false
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if isCancelled(epoch: epoch) {
                    cancelConfirmation(id: pending.id)
                    cont.resume(returning: false)
                } else if let decision = confirmationDecision, decision.id == pending.id {
                    confirmationDecision = nil
                    cont.resume(returning: decision.approved)
                } else if pendingConfirmation?.id != pending.id || pendingConfirmationEpoch != epoch {
                    cont.resume(returning: false)
                } else {
                    self.confirmationContinuation = (id: pending.id, continuation: cont)
                }
            }
        } onCancel: {
            Task { await self.cancelConfirmation(id: pending.id) }
        }
    }

    /// Immediately cancels any running turn, releases held keys/mouse buttons, stops speech, and checkpoints state.
    @discardableResult
    public func interrupt(reason: String) async -> Double {
        let t0 = MonotonicClock.nowMs()
        activeEpoch &+= 1
        activeTurnTask?.cancel()
        activeTurnTask = nil
        if let streamState = activeStreamState {
            activeStreamState = nil
            await streamState.cancelRunningAction()
        }

        pendingConfirmation = nil
        pendingConfirmationEpoch = nil
        confirmationDecision = nil
        if let active = confirmationContinuation {
            confirmationContinuation = nil
            active.continuation.resume(returning: false)
        }

        await speech.stopImmediately()
        await desktop.releaseAllHeldInputs()

        if let task = currentTask {
            try? await memory.updateTask(id: task.id, state: "interrupted", summary: "Interrupted: \(reason)")
            _ = try? await memory.upsertNote(
                scope: .task(task.id),
                key: "last_interruption",
                content: "Interrupted (\(reason)) at \(ISO8601DateFormatter().string(from: Date()))"
            )
        }

        let elapsed = MonotonicClock.nowMs() - t0
        cancellationSamples.append(elapsed)
        await emit(.interrupted(reason: reason, cancelLatencyMs: elapsed))
        if !paused {
            await setState(.idle)
        }
        return elapsed
    }

    /// Typed again, opened again or scrolled back in a moment, when the owner goes on talking.
    static func isPutRight(_ action: DesktopAction) -> Bool {
        switch action.kind {
        case .typeText: return action.text?.contains(where: \.isNewline) != true
        // A script for the browser looks at each of its own steps.
        case .openApp, .focusApp, .scroll, .move, .wait, .zoom, .annotate, .clearAnnotations, .finish, .browser: return true
        default: return false
        }
    }

    /// Starts a new instruction turn, preempting (barge-in) any obsolete in-flight turn immediately.
    /// `alreadyDone` goes with every step, `firstLook` only with the first: the page lane fills them when it hands over.
    public func submitInstruction(
        _ instruction: String,
        voiceToIntentMs: Double? = nil,
        alreadyDone: String? = nil,
        firstLook: String? = nil,
        said: String? = nil,
        inbox: TaskInbox? = nil,
        browser: (any AgentBrowser)? = nil
    ) async -> TurnResult {
        paused = false
        if activeTurnTask != nil {
            _ = await interrupt(reason: "Preempted by new user instruction")
        }

        if let vMs = voiceToIntentMs {
            voiceToIntentSamples.append(vMs)
            await emit(.finalTranscript(instruction, voiceToIntentMs: vMs))
        }

        activeEpoch &+= 1
        let myEpoch = activeEpoch
        totalTurns += 1

        if Task.isCancelled {
            return TurnResult(turnID: UUID().uuidString, taskID: currentTask?.id ?? 0, succeeded: false, cancelled: true, finalReply: "Cancelled", outcomes: [], stepsExecuted: 0)
        }
        let task = Task<TurnResult, Never> {
            await self.runTurnLoop(request: TaskRequest(instruction, said: said), epoch: myEpoch, alreadyDone: alreadyDone, firstLook: firstLook, inbox: inbox, browser: browser)
        }
        activeTurnTask = task
        let result = await task.value
        if activeEpoch == myEpoch {
            activeTurnTask = nil
        }
        return result
    }

    public func metricsSnapshot() -> SessionMetricsSnapshot {
        SessionMetricsSnapshot(
            voiceToIntent: LatencySummary.compute(from: voiceToIntentSamples),
            intentToFirstAction: LatencySummary.compute(from: intentToFirstActionSamples),
            actionToVerification: LatencySummary.compute(from: actionToVerificationSamples),
            cancellation: LatencySummary.compute(from: cancellationSamples),
            totalTurns: totalTurns,
            succeededTurns: succeededTurns,
            cancelledTurns: cancelledTurns,
            staleFrameRejections: staleFrameRejections,
            totalInputTokens: totalInputTokens,
            totalOutputTokens: totalOutputTokens
        )
    }

    // MARK: - Core Observe -> Decide -> Fence -> Act -> Verify Loop

    private func isCancelled(epoch: UInt64) -> Bool {
        Task.isCancelled || paused || activeEpoch != epoch
    }

    /// `inbox`: what the owner says while it works. It gets in between two steps, and cuts an answer short that is still coming.
    private func runTurnLoop(
        request: TaskRequest, epoch: UInt64, alreadyDone: String? = nil, firstLook: String? = nil, inbox: TaskInbox? = nil, browser: (any AgentBrowser)? = nil
    ) async -> TurnResult {
        var request = request
        var instruction = request.text
        defer { inbox?.onNews(nil) }
        let turnID = UUID().uuidString
        let turnStartMs = MonotonicClock.nowMs()

        // Ensure an active task exists (resume or create)
        let taskRecord: TaskRecord
        if let existing = currentTask {
            taskRecord = existing
            try? await memory.updateTask(id: existing.id, state: "active")
        } else if let resumable = try? await memory.latestResumableTask(),
                  instruction.lowercased().contains("continu") || instruction.lowercased().contains("resum") || instruction.lowercased().contains("retom") {
            currentTask = resumable
            taskRecord = resumable
            try? await memory.updateTask(id: resumable.id, state: "active")
        } else {
            let shortTitle = String(instruction.prefix(64))
            taskRecord = (try? await memory.createTask(title: shortTitle, state: "active"))
                ?? TaskRecord(id: 1, title: shortTitle, state: "active", lastSummary: "", createdAt: Date(), updatedAt: Date())
            currentTask = taskRecord
        }

        try? await memory.appendHistory(taskID: taskRecord.id, role: "user", text: instruction)

        var allOutcomes: [ActionOutcome] = []
        var finalReply = ""
        var stepsExecuted = 0
        var recordedFirstAction = false
        var previousDisplayBounds: Rect2D?
        var book = StepBook()
        var denied: [(fingerprint: ActionFingerprint, name: String)] = []
        var failures = 0
        var lastFailure: String?
        var modelTries = 0
        var closeUps = 0
        /// It said it was done right after a click that changed nothing, and was told so.
        var refusedDone = false
        var remindedOfPaste = false
        var consecutiveEmptySteps = 0
        var consecutiveDuplicateSteps = 0
        var totalDuplicateSteps = 0
        var step = -1
        var budgetedSteps = 0
        var waitingMs: Double = 0
        var waitBudgetExhausted = false
        var ongoing = EndOfJob.isOngoing(instruction)
        var lastEmptyStepFrame: FrameStateSnapshot?
        /// It said it was done with something still owed to the owner, and was asked once more.
        var askedAgain = false
        /// It only said what it will do, and was told to do it.
        var sentBack = false
        var headway = Headway(most: config.mostLooks)

        func cancelled() -> TurnResult {
            cancelledTurns += 1
            return TurnResult(turnID: turnID, taskID: taskRecord.id, succeeded: false, cancelled: true, finalReply: "Cancelled", outcomes: allOutcomes, stepsExecuted: stepsExecuted)
        }
        /// It can go on with this later. `noted`: for the task's own record, when that is not what the owner reads.
        func unfinished(_ reply: String, noted: String? = nil) async -> TurnResult {
            try? await memory.updateTask(id: taskRecord.id, state: "active", summary: noted ?? reply)
            await setState(.idle)
            return TurnResult(turnID: turnID, taskID: taskRecord.id, succeeded: false, cancelled: false, finalReply: reply, outcomes: allOutcomes, stepsExecuted: stepsExecuted)
        }
        func failed(_ detail: String) async -> TurnResult {
            await unfinished("I tried a few ways and it didn't work. \(detail)", noted: "Action failed: \(detail)")
        }
        func finished(_ reply: String) async -> TurnResult {
            try? await memory.updateTask(id: taskRecord.id, state: "completed", summary: reply)
            succeededTurns += 1
            await setState(.idle)
            return TurnResult(turnID: turnID, taskID: taskRecord.id, succeeded: true, cancelled: false, finalReply: reply, outcomes: allOutcomes, stepsExecuted: stepsExecuted)
        }

        /// A step that has begun is finished, and counts like any other: it isn't done twice after new words, in another try or by "go on".
        /// What it changed is seen in the next look.
        func count(_ begun: StreamedActionExecution, on frame: ScreenFrame) async {
            allOutcomes.append(begun.outcome)
            await emit(.actionCompleted(begun.outcome))
            recordedFirstAction = true
            let fingerprint = ActionFingerprint(action: begun.action, frame: frame), snapshot = FrameStateSnapshot(frame: frame)
            if begun.outcome.succeeded {
                stepsExecuted += 1
                inbox?.worked(in: frame.frontmostApp)
                book.did(begun.action, fingerprint, on: snapshot, in: Self.resolvedAppKey(for: frame), sends: begun.sends)
                if [.openApp, .focusApp].contains(begun.action.kind) { await browser?.somethingElseIsInFront() }
            } else if Self.mayHaveRun(begun.outcome) { book.mayHaveDone(fingerprint, on: snapshot) }
        }

        while budgetedSteps < config.maxStepsPerTurn {
            // The last step of this stretch. Long work that gets somewhere starts another one.
            if budgetedSteps + 1 >= config.maxStepsPerTurn, config.mostLooks > 0, headway.goesOn() {
                budgetedSteps = 0
                totalDuplicateSteps = 0
                failures = 0
            }
            step += 1
            let stepStartMs = MonotonicClock.nowMs()
            var stepWasWaiting = false
            defer {
                if stepWasWaiting {
                    waitingMs += MonotonicClock.nowMs() - stepStartMs
                } else {
                    budgetedSteps += 1
                }
            }
            if isCancelled(epoch: epoch) { return cancelled() }

            if let news = inbox?.take(), !news.isEmpty {
                if news.contains(where: \.changesRequest) { await browser?.changedRequest() }
                remindedOfPaste = false
                request.take(news)
                instruction = request.text
                ongoing = EndOfJob.isOngoing(instruction)
                for item in news { try? await memory.appendHistory(taskID: taskRecord.id, role: "user", text: item.said) }
                // It is a new plan, so what was tried before doesn't count against it.
                budgetedSteps = 0
                consecutiveEmptySteps = 0
                consecutiveDuplicateSteps = 0
                totalDuplicateSteps = 0
                askedAgain = false
                // "Another one", "do it again": then the same step is right.
                if news.contains(where: { TurnTaking.asksForMoreOfIt($0.said) }) { book.startOver() }
                if news.contains(where: { $0.said.lowercased().contains("send") }) { book.deeds.sent = false }
                denied = []
                failures = 0
                refusedDone = false
            }

            await setState(.thinking(label: step == 0 ? "Observing" : "Checking"))

            // 1. Perceive current screen
            let frame: ScreenFrame
            do {
                frame = try await acquireDecisionFrame(step: step)
            } catch {
                if isCancelled(epoch: epoch) { return cancelled() }
                let msg = (error as? any KeptPrivate)?.why ?? Self.screenProblem + error.localizedDescription
                await setState(.error(msg))
                // A page that is kept private stays that way. A screen that is off comes back.
                return TurnResult(turnID: turnID, taskID: taskRecord.id, succeeded: false, cancelled: false, finalReply: msg, outcomes: allOutcomes, stepsExecuted: stepsExecuted,
                                  trouble: error is any KeptPrivate ? nil : .lost)
            }
            if isCancelled(epoch: epoch) { return cancelled() }

            let displayChanged = previousDisplayBounds.map { $0 != frame.display.cgBounds } ?? false
            previousDisplayBounds = frame.display.cgBounds

            let recentHistory = (try? await memory.recentHistory(taskID: taskRecord.id, limit: 10)) ?? []
            let persistentMemoryContext = (try? await memory.renderContextBlock(forTaskID: taskRecord.id, queryHint: instruction)) ?? ""
            let changed = Self.newWordsNote(fresh: request.fresh, owed: inbox?.owed, saidDone: askedAgain)
            request.seen()
            let awaitingPaste = await browser?.hasHeldText() == true
            let transfer = awaitingPaste ? "Text is held for this request. Check the destination and use a browser action with pasteHeld(). Leave it unsent unless asked to send." : nil
            let resume = ongoing && step > 0 ? "Recheck the current state against the whole request. Continue from the last completed step. If still pending, use wait again. Finish only at the requested endpoint." : nil
            let memoryContext = [persistentMemoryContext, alreadyDone, step == 0 ? firstLook : nil, browser?.manual, transfer, changed, resume, Spoken.answerLine(Spoken.speaking())]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")

            let context = TurnContext(
                turnID: turnID,
                taskID: taskRecord.id,
                taskTitle: taskRecord.title,
                userInstruction: instruction,
                frame: frame,
                recentHistory: recentHistory,
                memoryContext: memoryContext,
                previousOutcomes: allOutcomes,
                stepIndex: step,
                maxSteps: config.maxStepsPerTurn + (step - budgetedSteps),
                displayChangedSinceLastStep: displayChanged
            )

            guard !isCancelled(epoch: epoch) else { return cancelled() }
            // 2. Decide next step with active ModelProvider (with real-time incremental action & annotation streaming)
            let displays = await screen.currentDisplayTopology()
            let primaryHeight = displays.first(where: { $0.isPrimary })?.cgBounds.height ?? frame.display.cgBounds.height
            let mapper = CoordinateMapper(primaryDisplayHeight: primaryHeight)
            let currentFrameSnapshot = FrameStateSnapshot(frame: frame)
            let currentAppKey = Self.resolvedAppKey(for: frame)
            headway.look(currentFrameSnapshot.place)

            let streamState = StreamedStepState()
            if isCancelled(epoch: epoch) { return cancelled() }
            activeStreamState = streamState
            let bookSoFar = book, saidNo = !denied.isEmpty
            let decideStartMs = MonotonicClock.nowMs()
            var decision: ModelDecision
            let said = request.said
            let deciding = Task { [weak self, provider] in
                try await provider.decideStreaming(context: context) { [weak self] chunk in
                    guard let self else { return }
                    await self.handleStreamedDecisionChunk(
                        chunk,
                        userInstruction: said,
                        streamState: streamState,
                        epoch: epoch,
                        turnStartMs: turnStartMs,
                        frame: frame,
                        mapper: mapper,
                        currentFrameSnapshot: currentFrameSnapshot,
                        currentAppKey: currentAppKey,
                        book: bookSoFar,
                        saidNo: saidNo
                    )
                }
            }
            // The answer is for the task as it was, so new words end it at once.
            inbox?.onNews { deciding.cancel() }
            if inbox?.hasNews == true { deciding.cancel() }
            do {
                decision = try await withTaskCancellationHandler { try await deciding.value } onCancel: { deciding.cancel() }
                inbox?.onNews(nil)
            } catch {
                inbox?.onNews(nil)
                if !isCancelled(epoch: epoch), let begun = await streamState.awaitCompletedAction() { await count(begun, on: frame) }
                if inbox?.hasNews == true, !isCancelled(epoch: epoch) { continue }
                let trouble = ModelTrouble.of(error)
                // At the very start somebody is waiting for a word. In the middle of a job, patience is better.
                if trouble.passes, modelTries < (stepsExecuted > 0 ? config.modelTries : 1), !isCancelled(epoch: epoch), !(error is CancellationError) {
                    modelTries += 1
                    await setState(.thinking(label: "Trying again"))
                    await rest(ms: Headway.pauseMs(try: modelTries - 1, first: trouble == .busy ? config.modelRetryMs : config.modelRetryMs / 4), epoch: epoch, inbox: inbox)
                    if !isCancelled(epoch: epoch) { continue }
                }
                await streamState.cancelRunningAction()
                if isCancelled(epoch: epoch) {
                    await desktop.releaseAllHeldInputs()
                    return cancelled()
                }
                let msg = (error as? UserFacingProviderError)?.errorDescription ?? Self.modelProblem + error.localizedDescription
                await setState(.error(msg))
                return TurnResult(turnID: turnID, taskID: taskRecord.id, succeeded: false, cancelled: false, finalReply: msg, outcomes: allOutcomes, stepsExecuted: stepsExecuted, trouble: trouble)
            }
            let decideMs = MonotonicClock.nowMs() - decideStartMs
            modelTries = 0

            if isCancelled(epoch: epoch) {
                await streamState.cancelRunningAction()
                await desktop.releaseAllHeldInputs()
                return cancelled()
            }

            if let usage = decision.usage {
                totalInputTokens += usage.inputTokens
                totalOutputTokens += usage.outputTokens
            }

            // The line broke after a first step was done, and the program was asked once more. That answer knows nothing of the step,
            // so it isn't followed. The step counts, and the next look shows what it did.
            if let started = await streamState.close(),
               decision.actions.first.map({ ActionFingerprint(action: $0, frame: frame) }) != ActionFingerprint(action: started, frame: frame) {
                if let begun = await streamState.awaitCompletedAction() { await count(begun, on: frame) }
                continue
            }

            // A description of waiting doesn't schedule another look. Use the
            // normal bounded wait path, without speaking or saving a false ending.
            if decision.unread == nil, decision.annotations.isEmpty, decision.actions.allSatisfy({ $0.kind == .finish }),
               EndOfJob.isWaiting(decision.spokenReply, for: instruction)
                || ongoing && decision.needsVerification && decision.spokenReply.isEmpty {
                decision = ModelDecision(spokenReply: "", actions: [
                    DesktopAction(kind: .wait, durationMs: Int(max(10, min(config.progressPollMs, 5_000))), reason: "Waiting for a change")
                ], needsVerification: true, done: false, usage: decision.usage)
            }
            // A step that only waits on a long-running operation spends the wait budget instead of the step budget.
            let plannedActions = decision.actions.prefix { $0.kind != .finish }
            if !plannedActions.isEmpty && plannedActions.allSatisfy({ $0.kind == .wait }) {
                let remainingWaitMs = config.maxWaitPerTurnMs - waitingMs - (MonotonicClock.nowMs() - stepStartMs)
                if waitBudgetExhausted || remainingWaitMs < Double(Self.minimumWaitMs) {
                    if isCancelled(epoch: epoch) { return cancelled() }
                    return await unfinished(Self.stillWaitingReply)
                }
                stepWasWaiting = true
                // An animation can finish during inference. Recheck locally until
                // the view changes and settles, without sending intermediate images.
                if ongoing, EndOfJob.isInteractive(instruction), plannedActions.count == 1,
                   decision.spokenReply.isEmpty, decision.annotations.isEmpty,
                   TurnTaking.words(instruction).allSatisfy({ !["second", "seconds", "minute", "minutes"].contains($0) }) {
                    let interval = min(5_000, max(1_000, Double(plannedActions.first?.durationMs ?? 1_000)))
                    await emit(.modelDecision(decision, latencyMs: decideMs))
                    let began = MonotonicClock.nowMs()
                    await setState(.verifying)
                    nextLook = await interactiveChange(from: currentFrameSnapshot, within: min(interval, remainingWaitMs),
                                                       slower: waitingMs > Self.slowWaitAfterMs, epoch: epoch, inbox: inbox)
                    if isCancelled(epoch: epoch) { return cancelled() }
                    if inbox?.hasNews == true { nextLook = nil; continue }
                    let outcome = ActionOutcome(actionID: plannedActions[0].id, kind: .wait, succeeded: true,
                        detail: "Checked for the next prompt. Verify the latest view before acting.", durationMs: MonotonicClock.nowMs() - began)
                    allOutcomes.append(outcome)
                    await emit(.actionCompleted(outcome))
                    continue
                }
                // Each look costs a picture. After a minute of waiting, fewer are enough.
                if waitingMs > Self.slowWaitAfterMs { await rest(ms: Int(min(Self.slowWaitMs, remainingWaitMs / 2)), epoch: epoch, inbox: inbox) }
            }

            // A browser task can reach the screen with text still held. Don't announce success until it is delivered.
            if awaitingPaste, decision.done, plannedActions.isEmpty, !decision.needsVerification,
               !TurnTaking.isQuestion(decision.spokenReply), !EndOfJob.givesUp(decision.spokenReply), !EndOfJob.foundNothing(decision.spokenReply) {
                if remindedOfPaste { return await unfinished("I kept the text but couldn't paste it.") }
                remindedOfPaste = true
                allOutcomes.append(ActionOutcome(actionID: UUID().uuidString, kind: .finish, succeeded: false,
                    detail: "The text is still held. Use pasteHeld() in the destination editor or explain what is missing.", durationMs: 0))
                continue
            }

            // "Done", without a step for what the owner just said. Asked once more, before a word of it is shown or spoken.
            if let inbox, let owed = inbox.owed, !inbox.hasNews, !stepWasWaiting, decision.done, !decision.needsVerification, decision.annotations.isEmpty,
               decision.actions.allSatisfy({ $0.kind == .finish || $0.kind == .wait }) {
                let words = decision.spokenReply.trimmingCharacters(in: .whitespacesAndNewlines)
                if words.isEmpty ? !inbox.owesAStep && TurnTaking.onlyHoldsBack(owed) : !inbox.owesAStep && TurnTaking.answersDo(owed) || TurnTaking.isQuestion(words) {
                    inbox.paid()
                } else if !askedAgain {
                    askedAgain = true
                    continue
                } else {
                    // It doesn't happen, so it is said, in the model's words when it has any.
                    let reply = words.isEmpty ? "I couldn't do this: \u{201C}\(owed.prefix(120))\u{201D}." : words
                    await emit(.modelDecision(decision, latencyMs: decideMs))
                    if !words.isEmpty {
                        await emit(.spokenOutput(words))
                        await speech.speak(words)
                    }
                    if isCancelled(epoch: epoch) { return cancelled() }
                    if inbox.hasNews { continue }
                    return await unfinished(reply)
                }
            }

            // "I'll have to find it again", and no step for it. That isn't the end, and not worth showing either.
            // Nor is "I can't reach the weather from here", when nothing was tried yet. That is only said once it was.
            let gaveUp = allOutcomes.isEmpty && !sentBack && !TurnTaking.isQuestion(decision.spokenReply) && EndOfJob.givesUp(decision.spokenReply)
            if decision.unread == nil, decision.annotations.isEmpty, decision.actions.allSatisfy({ $0.kind == .finish }), gaveUp || EndOfJob.isPromise(decision.spokenReply), inbox?.hasNews != true,
               !decision.needsVerification, !decision.done || !sentBack || !allOutcomes.contains(where: \.succeeded) {
                guard !sentBack else { return await unfinished(Self.stuckReply) }
                sentBack = true
                allOutcomes.append(ActionOutcome(
                    actionID: UUID().uuidString, kind: .finish, succeeded: false,
                    detail: gaveUp ? "You gave up before you tried anything. If it can be looked up or done in an app on this Mac, do that now. Only if it can't be done or must not be done, say what is in the way."
                        : "You said what you are going to do, and no step does it. Do it now. If it is done already, set done to true with an empty spokenReply. If it can't be done, say what is in the way.", durationMs: 0))
                continue
            }

            await emit(.modelDecision(decision, latencyMs: decideMs))
            stepsExecuted += 1

            // Apply task title and memory updates
            if let title = decision.taskTitle, !title.isEmpty {
                try? await memory.updateTask(id: taskRecord.id, title: title)
                if let updated = try? await memory.getTask(id: taskRecord.id) {
                    currentTask = updated
                }
            }
            await remember(decision.memoryUpdates, said: request.said, taskID: taskRecord.id)

            // Show visual annotations if any were not already streamed live during token arrival.
            // Preserve the exact IDs of already-streamed annotations so OverlayWindows appends
            // only trailing strokes incrementally instead of wiping and restarting earlier strokes.
            let alreadyStreamedAnnotations = await streamState.emittedAnnotationsSnapshot()
            if !decision.annotations.isEmpty && alreadyStreamedAnnotations.count < decision.annotations.count {
                let merged = alreadyStreamedAnnotations + Array(decision.annotations.dropFirst(alreadyStreamedAnnotations.count))
                await emit(.annotationsUpdated(merged, display: frame.display, imageSize: (frame.imageWidth, frame.imageHeight)))
            }

            // Speak progressive reply immediately while preparing/acting (overlapping voice & action)
            if !decision.spokenReply.isEmpty {
                finalReply = decision.spokenReply
                try? await memory.appendHistory(taskID: taskRecord.id, role: "assistant", text: decision.spokenReply)
                await emit(.spokenOutput(decision.spokenReply))
                await speech.speak(decision.spokenReply)
                if isCancelled(epoch: epoch) {
                    await streamState.cancelRunningAction()
                    await desktop.releaseAllHeldInputs()
                    return cancelled()
                }
            }

            // Resolve any action already dispatched during live token streaming
            let streamedExecution = await streamState.awaitCompletedAction()
            if await streamState.didRecordFirstAction() {
                recordedFirstAction = true
            }

            let executableActions = decision.actions.filter { $0.kind != .finish }
            if let unread = decision.unread, executableActions.isEmpty {
                allOutcomes.append(Self.unreadOutcome(unread))
                consecutiveEmptySteps += 1
                if consecutiveEmptySteps < Self.maxConsecutiveEmptySteps { continue }
            }
            if executableActions.isEmpty {
                // A question ends it for now. The answer is the next request.
                if ((decision.done || TurnTaking.isQuestion(decision.spokenReply)) && !decision.needsVerification) || !decision.annotations.isEmpty {
                    // Something came in at the last moment. The task isn't over yet.
                    if let inbox, !inbox.close() { continue }
                    return await finished(finalReply)
                }
                if !decision.needsVerification {
                    let inconclusiveReply = !decision.spokenReply.isEmpty
                        ? decision.spokenReply
                        : Self.unsureReply
                    return await unfinished(inconclusiveReply)
                }
                let screenProgressed = lastEmptyStepFrame.map {
                    !currentFrameSnapshot.isUnchanged(from: $0, maxHashDelta: config.maxPreActionHashDelta)
                } ?? false
                lastEmptyStepFrame = currentFrameSnapshot
                if screenProgressed {
                    if waitBudgetExhausted || waitingMs >= config.maxWaitPerTurnMs {
                        if isCancelled(epoch: epoch) { return cancelled() }
                        return await unfinished(Self.stillWaitingReply)
                    }
                    stepWasWaiting = true
                    consecutiveEmptySteps = 0
                }
                consecutiveEmptySteps += 1
                let stepBudgetExhausted = !stepWasWaiting && budgetedSteps + 1 >= config.maxStepsPerTurn
                if consecutiveEmptySteps >= Self.maxConsecutiveEmptySteps || stepBudgetExhausted {
                    let fallback = stepBudgetExhausted && consecutiveEmptySteps < Self.maxConsecutiveEmptySteps
                        ? Self.stepLimitReply
                        : Self.unsureReply
                    let inconclusiveReply = !decision.spokenReply.isEmpty && !EndOfJob.isPromise(decision.spokenReply) ? decision.spokenReply : fallback
                    return await unfinished(inconclusiveReply)
                }
                let reobserveDelayMs = stepWasWaiting
                    ? min(max(config.verificationSettleMs, config.progressPollMs), UInt64(max(0, config.maxWaitPerTurnMs - waitingMs - (MonotonicClock.nowMs() - stepStartMs))))
                    : config.verificationSettleMs
                if reobserveDelayMs > 0 {
                    await setState(.verifying)
                    try? await Task.sleep(nanoseconds: reobserveDelayMs * 1_000_000)
                    if isCancelled(epoch: epoch) { return cancelled() }
                }
                continue
            }

            // A closer look at one part. It changes nothing, and the next look has it.
            if let zoom = executableActions.first, zoom.kind == .zoom {
                if closeUps < Self.mostCloseUps, let x = zoom.x, let y = zoom.y {
                    closeUps += 1
                    let half = Double(frame.imageWidth) / 8
                    let region = zoom.toX.flatMap { toX in zoom.toY.map { Rect2D(x: min(x, toX), y: min(y, $0), width: abs(toX - x), height: abs($0 - y)) } }
                        ?? Rect2D(x: x - half, y: y - half * 0.6, width: half * 2, height: half * 1.2)
                    await setState(.thinking(label: "Looking closer"))
                    let near = (try? await screen.closeUp(of: region, in: frame)) ?? frame
                    nextLook = near
                    closeUpTaken = near.closeUpHeight > 0
                    allOutcomes.append(ActionOutcome(
                        actionID: zoom.id, kind: .zoom, succeeded: closeUpTaken,
                        detail: closeUpTaken ? "A close-up is below the screenshot now." : "It can't get sharper. Go by what you see.", durationMs: 0))
                } else {
                    allOutcomes.append(ActionOutcome(actionID: zoom.id, kind: .zoom, succeeded: false, detail: "No more close-ups. Go by what you see.", durationMs: 0))
                    consecutiveEmptySteps += 1
                }
                if consecutiveEmptySteps < Self.maxConsecutiveEmptySteps { continue }
            }

            // 3. Execute planned actions with FrameFence + SafetyPolicy + User Quiet Period
            var needsReobserveDueToStale = false
            var needsReplanAfterAction = false
            var blockedDuplicateAction = false
            var executedMutatingAction = false
            var executedAnyStepAction = false
            var lastExecutedKindInStep: DesktopActionKind? = nil
            var waitBudgetSpentInStep = false
            var stepInlineAnnotations: [ScreenAnnotation] = alreadyStreamedAnnotations.isEmpty ? decision.annotations : alreadyStreamedAnnotations
            // The model planned with `frame`. Between its steps the screen is looked at again, without asking the model.
            var look = frame, lookSnapshot = currentFrameSnapshot
            var stepsOfThisLook = 0

            for (actionIndex, action) in decision.actions.enumerated() {
                if isCancelled(epoch: epoch) {
                    await desktop.releaseAllHeldInputs()
                    return cancelled()
                }

                if action.kind == .finish {
                    break
                }

                // If this action was already dispatched & executed while tokens were streaming, reconcile its outcome cleanly
                if let streamed = streamedExecution, streamed.index == actionIndex {
                    let outcome = streamed.outcome
                    let fingerprint = ActionFingerprint(action: action, frame: look)
                    allOutcomes.append(outcome)
                    await emit(.actionCompleted(outcome))
                    if outcome.cancelled {
                        await desktop.releaseAllHeldInputs()
                        await setState(.idle)
                        return cancelled()
                    }
                    if outcome.skippedDueToStaleFrame {
                        needsReobserveDueToStale = true
                        break
                    }
                    if !outcome.succeeded {
                        await desktop.releaseAllHeldInputs()
                        failures += 1
                        lastFailure = outcome.detail
                        if Self.mayHaveRun(outcome) { book.mayHaveDone(fingerprint, on: lookSnapshot) }
                        if failures < Self.maxFailures {
                            needsReplanAfterAction = true
                            break
                        }
                        return await failed(outcome.detail)
                    }
                    if action.kind != .wait {
                        inbox?.paid()
                        if action.kind != .browser { inbox?.worked(in: look.frontmostApp) }
                    }
                    executedMutatingAction = true
                    executedAnyStepAction = true
                    lastExecutedKindInStep = action.kind
                    book.did(action, fingerprint, on: lookSnapshot, in: currentAppKey, sends: streamed.sends)
                    if [.openApp, .focusApp].contains(action.kind) { await browser?.somethingElseIsInFront() }
                    stepsOfThisLook += 1
                    if Self.changesFocusOrUI(action.kind), actionIndex + 1 < decision.actions.count {
                        let rest = decision.actions[(actionIndex + 1)...].filter { Self.isDependentInputAction($0.kind) }
                        if let next = rest.first {
                            if let now = await lookBetweenSteps(planned: frame, before: look, did: action, next: next, count: stepsOfThisLook, epoch: epoch) {
                                look = now
                                lookSnapshot = FrameStateSnapshot(frame: now)
                            } else {
                                allOutcomes += rest.map {
                                    ActionOutcome(actionID: $0.id, kind: $0.kind, succeeded: false, detail: "Deferred pending fresh observation after \(action.kind.rawValue)", durationMs: 0, skippedDueToStaleFrame: true)
                                }
                                needsReplanAfterAction = true
                                break
                            }
                        }
                    }
                    continue
                }

                // The owner changed the task. What was planned but not done is dropped.
                if inbox?.hasNews == true {
                    needsReplanAfterAction = true
                    break
                }

                var action = action
                if stepWasWaiting && action.kind == .wait {
                    let remainingMs = config.maxWaitPerTurnMs - waitingMs - (MonotonicClock.nowMs() - stepStartMs)
                    if waitBudgetSpentInStep || remainingMs < Double(Self.minimumWaitMs) {
                        waitBudgetSpentInStep = true
                        waitBudgetExhausted = true
                        break
                    }
                    let requestedMs = min(max(action.durationMs ?? 250, Self.minimumWaitMs), Self.maximumWaitMs)
                    if Double(requestedMs) >= remainingMs {
                        action = DesktopAction(id: action.id, kind: .wait, durationMs: Int(remainingMs), reason: action.reason)
                        waitBudgetSpentInStep = true
                        waitBudgetExhausted = true
                    }
                }

                // Prevent replaying already-completed mutations or spinning on unchanged screens
                let fingerprint = ActionFingerprint(action: action, frame: look)
                if let duplicateDetail = book.reasonToSkip(
                    action, fingerprint, frame: look, snapshot: lookSnapshot, appKey: currentAppKey, maxHashDelta: config.maxPreActionHashDelta
                ) {
                    allOutcomes.append(ActionOutcome(
                        actionID: action.id,
                        kind: action.kind,
                        succeeded: false,
                        detail: duplicateDetail,
                        durationMs: 0
                    ))
                    blockedDuplicateAction = true
                    break
                }

                if action.kind == .browser, denied.contains(where: { $0.fingerprint == fingerprint }) {
                    return await unfinished(Self.deniedReply)
                }
                if action.kind == .browser {
                    let start = MonotonicClock.nowMs()
                    await setState(.acting(label: action.reason.isEmpty ? "Working in the browser" : action.reason))
                    await emit(.actionStarted(action, screenPoint: nil))
                    if !recordedFirstAction {
                        recordedFirstAction = true
                        intentToFirstActionSamples.append(start - turnStartMs)
                    }
                    let answer: AgentBrowserAnswer
                    if let browser, let script = action.text, !script.isEmpty {
                        answer = await browser.run(script, said: request.said)
                    } else {
                        answer = AgentBrowserAnswer(.failed, found: "No browser is connected.")
                    }
                    if isCancelled(epoch: epoch) || answer.end == .stopped {
                        return cancelled()
                    }
                    let outcome = ActionOutcome(
                        actionID: action.id, kind: .browser, succeeded: answer.end == .done, detail: answer.detail, durationMs: MonotonicClock.nowMs() - start
                    )
                    allOutcomes.append(outcome)
                    await emit(.actionCompleted(outcome))
                    // The agent hears about a no, and may go another way once.
                    if answer.end == .notAllowed, denied.isEmpty {
                        denied.append((fingerprint, ""))
                        needsReplanAfterAction = true
                        break
                    }
                    if answer.end == .notAllowed || answer.end == .unsure {
                        let reply = answer.end == .notAllowed ? Self.deniedReply : "I'm not sure that worked. Have a look before trying again."
                        return await unfinished(reply)
                    }
                    if !answer.steps.isEmpty { inbox?.paid() }
                    executedAnyStepAction = true
                    book.didAgain(fingerprint, on: lookSnapshot)
                    // What it found, or a problem, is for the agent to look at first. So is the page after a change.
                    let stillHeld = await browser?.hasHeldText() == true
                    if stillHeld || answer.end != .done || !answer.found.isEmpty || decision.actions.dropFirst(actionIndex + 1).contains(where: { $0.kind != .finish }) {
                        needsReplanAfterAction = true
                        break
                    }
                    continue
                }

                if action.kind == .annotate, let ann = action.annotation {
                    stepInlineAnnotations.append(ann)
                    await emit(.annotationsUpdated(stepInlineAnnotations, display: look.display, imageSize: (look.imageWidth, look.imageHeight)))
                    allOutcomes.append(ActionOutcome(actionID: action.id, kind: .annotate, succeeded: true, detail: "Displayed annotation", durationMs: 0))
                    inbox?.paid()
                    executedAnyStepAction = true
                    book.didAgain(fingerprint, on: lookSnapshot)
                    continue
                }

                if action.kind == .clearAnnotations {
                    stepInlineAnnotations.removeAll()
                    await emit(.annotationsUpdated([], display: look.display, imageSize: (look.imageWidth, look.imageHeight)))
                    allOutcomes.append(ActionOutcome(actionID: action.id, kind: .clearAnnotations, succeeded: true, detail: "Cleared annotations", durationMs: 0))
                    executedAnyStepAction = true
                    book.didAgain(fingerprint, on: lookSnapshot)
                    continue
                }

                // Respect user physical input quiet period before pointer/keyboard writes
                let sincePhysicalMs = MonotonicClock.nowMs() - lastUserPhysicalInputMs
                if action.kind != .wait && lastUserPhysicalInputMs > 0 && sincePhysicalMs < config.userInterventionQuietMs {
                    let waitMs = UInt64(max(0, config.userInterventionQuietMs - sincePhysicalMs))
                    try? await Task.sleep(nanoseconds: waitMs * 1_000_000)
                    if isCancelled(epoch: epoch) { return cancelled() }
                }

                // FrameFence check for coordinate-dependent actions.
                // Consecutive canvas strokes (`drawPath` -> `drawPath`) intentionally modify canvas pixels
                // with our own ink, so we still verify app identity and cancellation while skipping the
                // pixel-hash diff check between strokes in the same drawing sequence.
                let isCoordinateAction: Bool = [.click, .doubleClick, .rightClick, .drag, .drawPath, .move, .scroll].contains(action.kind)
                let isConsecutiveCanvasStroke = (action.kind == .drawPath && lastExecutedKindInStep == .drawPath)
                if isConsecutiveCanvasStroke {
                    if let latest = try? await screen.latestFrame(),
                       !look.frontmostBundleID.isEmpty,
                       !latest.frontmostBundleID.isEmpty,
                       latest.frontmostBundleID != look.frontmostBundleID {
                        staleFrameRejections += 1
                        await emit(.staleFrameDetected(expectedSeq: look.sequence, actualSeq: latest.sequence, reason: "Frontmost app changed during drawing"))
                        allOutcomes.append(ActionOutcome(
                            actionID: action.id,
                            kind: action.kind,
                            succeeded: false,
                            detail: "Skipped stale stroke: frontmost app changed",
                            durationMs: 0,
                            skippedDueToStaleFrame: true
                        ))
                        needsReobserveDueToStale = true
                        break
                    }
                } else if isCoordinateAction || [.pressKey, .typeText].contains(action.kind) {
                    let fence = await checkFrameStaleness(decisionFrame: look, near: isCoordinateAction && action.kind != .drag ? action.primaryPoint : nil)
                    if isCancelled(epoch: epoch) {
                        await desktop.releaseAllHeldInputs()
                        return cancelled()
                    }
                    switch fence {
                    case .valid:
                        break
                    case .reobserve(let reason, let actualSeq):
                        staleFrameRejections += 1
                        await emit(.staleFrameDetected(expectedSeq: look.sequence, actualSeq: actualSeq, reason: reason))
                        allOutcomes.append(ActionOutcome(
                            actionID: action.id,
                            kind: action.kind,
                            succeeded: false,
                            detail: "Skipped stale action: \(reason)",
                            durationMs: 0,
                            skippedDueToStaleFrame: true
                        ))
                        needsReobserveDueToStale = true
                        break
                    }
                    if needsReobserveDueToStale {
                        break
                    }
                }

                if isCancelled(epoch: epoch) { return cancelled() }

                // SafetyPolicy check
                let judged = await self.judged(action, fingerprint: fingerprint.hashValue, frame: look, mapper: mapper, said: request.said, deeds: book.deeds)
                let assessment = judged.assessment, target = judged.target
                if isCancelled(epoch: epoch) { return cancelled() }
                // The owner said no to exactly this. It isn't asked a second time.
                if denied.contains(where: { $0.fingerprint == fingerprint || !$0.name.isEmpty && $0.name == target?.name }) {
                    return await unfinished(Self.deniedReply)
                }
                if assessment.tier == .forbidden {
                    let outcome = ActionOutcome(actionID: action.id, kind: action.kind, succeeded: false, detail: "Blocked: \(assessment.reason)", durationMs: 0)
                    allOutcomes.append(outcome)
                    await emit(.actionCompleted(outcome))
                    await setState(.idle)
                    return TurnResult(turnID: turnID, taskID: taskRecord.id, succeeded: false, cancelled: false, finalReply: assessment.reason, outcomes: allOutcomes, stepsExecuted: stepsExecuted)
                }

                // A step that sends, deletes, pays or publishes waits until the owner's last words are sorted. Right after the request a click does too.
                if let inbox, assessment.tier == .consequential || inbox.holdsFinal && !Self.isPutRight(action) {
                    let sorted = await inbox.sorted()
                    if isCancelled(epoch: epoch) { return cancelled() }
                    if !sorted || inbox.hasNews {
                        needsReplanAfterAction = true
                        break
                    }
                }

                // With "Bypass permissions" on only paying and losing typed text ask. An address nobody named and a second send are left out instead, and the model hears why.
                if !safety.requireConfirmationForConsequential, assessment.always, !assessment.asksAnyway {
                    let outcome = ActionOutcome(
                        actionID: action.id, kind: action.kind, succeeded: false,
                        detail: assessment.sends ? Self.sentAlready : "Not opened: the user didn't name that address." + (assessment.frontPage.map { " Open \($0) and go on from there." } ?? ""), durationMs: 0)
                    allOutcomes.append(outcome)
                    await emit(.actionCompleted(outcome))
                    needsReplanAfterAction = true
                    break
                }

                var didWaitForConfirmation = false
                if assessment.tier == .consequential && (safety.requireConfirmationForConsequential || assessment.asksAnyway) {
                    didWaitForConfirmation = true
                    let pending = PendingConfirmation(
                        action: action, riskReason: assessment.reason, targetApp: look.frontmostApp, needs: assessment.pays ? .pay : assessment.signs ? .sign : nil,
                        amount: assessment.pays ? target.flatMap { MoneyWords.amount(in: [$0.name, $0.dialog, $0.around]) } : nil)
                    pendingConfirmation = pending
                    pendingConfirmationEpoch = epoch
                    confirmationDecision = nil
                    await setState(.awaitingConfirmation(pending))
                    await emit(.confirmationRequired(pending))

                    let approved = await waitForConfirmation(pending: pending, epoch: epoch)
                    cancelConfirmation(id: pending.id)
                    if isCancelled(epoch: epoch) { return cancelled() }
                    if !approved, inbox?.hasNews == true {
                        needsReplanAfterAction = true
                        break
                    }
                    if !approved {
                        let outcome = ActionOutcome(actionID: action.id, kind: action.kind, succeeded: false, detail: Self.deniedDetail, durationMs: 0)
                        allOutcomes.append(outcome)
                        await emit(.actionCompleted(outcome))
                        // Once it may go another way or say how far it got. A second no ends it.
                        guard denied.isEmpty, budgetedSteps + 1 < config.maxStepsPerTurn else {
                            return await unfinished(Self.deniedReply)
                        }
                        denied.append((fingerprint, target?.name ?? ""))
                        needsReplanAfterAction = true
                        break
                    }
                    if inbox?.hasNews == true {
                        needsReplanAfterAction = true
                        break
                    }
                }

                // Compute screen point for virtual cursor preview (always provide a sensible anchor for visibility)
                var screenPoint: Point2D?
                if let anchor = action.primaryPoint {
                    screenPoint = mapper.imagePixelToCGScreenPoint(
                        pixel: anchor,
                        imageWidth: look.imageWidth,
                        imageHeight: look.imageHeight,
                        display: look.display
                    )
                } else if [.openApp, .focusApp, .scroll, .typeText, .pressKey].contains(action.kind) {
                    screenPoint = Point2D(
                        x: look.display.cgBounds.x + look.display.cgBounds.width * 0.5,
                        y: look.display.cgBounds.y + look.display.cgBounds.height * 0.45
                    )
                }

                if !recordedFirstAction {
                    recordedFirstAction = true
                    intentToFirstActionSamples.append(MonotonicClock.nowMs() - turnStartMs)
                }

                await setState(.acting(label: action.reason.isEmpty && !["", "Working"].contains(decision.statusLabel) ? decision.statusLabel : action.words))
                await emit(.actionStarted(action, screenPoint: screenPoint))

                // Allow the non-key overlay to arrive and revalidate look after animation or approval.
                var preparationFailure: Error?
                var preparationCancelled = false
                if isCoordinateAction, !isConsecutiveCanvasStroke, action.primaryPoint != nil, screenPoint != nil {
                    do {
                        let glided = try await desktop.preparePointer(for: action, frame: look, mapper: mapper)
                        if !glided {
                            try? await Task.sleep(for: .milliseconds(Self.preDispatchDwellMs))
                        }
                    } catch is CancellationError {
                        preparationCancelled = true
                    } catch {
                        preparationFailure = error
                    }
                }
                if isCancelled(epoch: epoch) { return cancelled() }
                if preparationCancelled {
                    // Cancelled by the executor while this turn is still current: clean up here,
                    // since no interruption will. A superseded turn leaves cleanup to `interrupt`.
                    await desktop.releaseAllHeldInputs()
                    await setState(.idle)
                    return cancelled()
                }
                // The thing itself says more than a picture: is the same one still there? An Allow may take as long as it likes.
                var isStillThere = false
                if let target, target.read == .found, !AppRole.content.contains(target.role), isCoordinateAction || didWaitForConfirmation {
                    let now = await desktop.target(of: action, end: false, frame: look, mapper: mapper)
                    if isCancelled(epoch: epoch) { return cancelled() }
                    guard let now, target.isSame(as: now) else {
                        staleFrameRejections += 1
                        await emit(.staleFrameDetected(expectedSeq: look.sequence, actualSeq: look.sequence, reason: "Something else is there now"))
                        allOutcomes.append(ActionOutcome(
                            actionID: action.id, kind: action.kind, succeeded: false,
                            detail: didWaitForConfirmation ? "Not done: it changed while the person was deciding. Look again." : "Not done: something else is there now. Look again.",
                            durationMs: 0, skippedDueToStaleFrame: true))
                        needsReobserveDueToStale = true
                        break
                    }
                    isStillThere = true
                }
                if !isStillThere, !isConsecutiveCanvasStroke && (isCoordinateAction || didWaitForConfirmation || assessment.tier == .consequential) {
                    let fence = await checkFrameStaleness(decisionFrame: look, near: isCoordinateAction && action.kind != .drag ? action.primaryPoint : nil)
                    if isCancelled(epoch: epoch) {
                        await desktop.releaseAllHeldInputs()
                        return cancelled()
                    }
                    switch fence {
                    case .valid:
                        break
                    case .reobserve(let reason, let actualSeq):
                        staleFrameRejections += 1
                        await emit(.staleFrameDetected(expectedSeq: look.sequence, actualSeq: actualSeq, reason: reason))
                        allOutcomes.append(ActionOutcome(
                            actionID: action.id,
                            kind: action.kind,
                            succeeded: false,
                            detail: "Skipped stale action: \(reason)",
                            durationMs: 0,
                            skippedDueToStaleFrame: true
                        ))
                        needsReobserveDueToStale = true
                        break
                    }
                    if needsReobserveDueToStale {
                        break
                    }
                }
                if isCancelled(epoch: epoch) { return cancelled() }
                // The last moment to notice that the owner changed the task.
                if inbox?.hasNews == true {
                    needsReplanAfterAction = true
                    break
                }
                let actionStartMs = MonotonicClock.nowMs()
                let outcome: ActionOutcome
                do {
                    if let preparationFailure { throw preparationFailure }
                    outcome = try await desktop.execute(action: action, frame: look, mapper: mapper)
                } catch {
                    outcome = ActionOutcome(
                        actionID: action.id,
                        kind: action.kind,
                        succeeded: false,
                        detail: error.localizedDescription,
                        durationMs: MonotonicClock.nowMs() - actionStartMs,
                        safeToReplan: (error as? any HarmlessFailure)?.didNothing == true
                    )
                }
                if isCancelled(epoch: epoch) { break }
                allOutcomes.append(outcome)
                await emit(.actionCompleted(outcome))
                if outcome.cancelled {
                    await desktop.releaseAllHeldInputs()
                    await setState(.idle)
                    return cancelled()
                }
                if !outcome.succeeded {
                    await desktop.releaseAllHeldInputs()
                    // The model sees what went wrong and finds another way. A step that may have run counts as done,
                    // so the same one again needs a screen that has changed.
                    failures += 1
                    lastFailure = outcome.detail
                    if Self.mayHaveRun(outcome) { book.mayHaveDone(fingerprint, on: lookSnapshot) }
                    if failures < Self.maxFailures, budgetedSteps + 1 < config.maxStepsPerTurn {
                        needsReplanAfterAction = true
                        break
                    }
                    return await failed(outcome.detail)
                }
                if action.kind != .wait {
                    inbox?.paid()
                    if action.kind != .browser { inbox?.worked(in: look.frontmostApp) }
                }
                executedMutatingAction = true
                executedAnyStepAction = true
                lastExecutedKindInStep = action.kind
                book.did(action, fingerprint, on: lookSnapshot, in: currentAppKey, sends: assessment.sends)
                if [.openApp, .focusApp].contains(action.kind) { await browser?.somethingElseIsInFront() }

                // The next step runs when the screen is still as it was planned for. Consecutive `drawPath` strokes on the
                // same canvas always go on, so that a sketch finishes in one go.
                let nextIsConsecutiveDraw = (action.kind == .drawPath && actionIndex + 1 < decision.actions.count && decision.actions[actionIndex + 1].kind == .drawPath)
                stepsOfThisLook += 1
                if Self.changesFocusOrUI(action.kind), !nextIsConsecutiveDraw, actionIndex + 1 < decision.actions.count {
                    let rest = decision.actions[(actionIndex + 1)...].filter { Self.isDependentInputAction($0.kind) }
                    if let next = rest.first {
                        if !didWaitForConfirmation, let now = await lookBetweenSteps(planned: frame, before: look, did: action, next: next, count: stepsOfThisLook, epoch: epoch) {
                            look = now
                            lookSnapshot = FrameStateSnapshot(frame: now)
                        } else {
                            allOutcomes += rest.map {
                                ActionOutcome(actionID: $0.id, kind: $0.kind, succeeded: false, detail: "Deferred pending fresh observation after \(action.kind.rawValue)", durationMs: 0, skippedDueToStaleFrame: true)
                            }
                            needsReplanAfterAction = true
                            break
                        }
                    }
                }
            }

            if isCancelled(epoch: epoch) {
                await desktop.releaseAllHeldInputs()
                return cancelled()
            }

            if let unread = decision.unread, !needsReplanAfterAction, !needsReobserveDueToStale, !blockedDuplicateAction {
                allOutcomes.append(Self.unreadOutcome(unread))
                needsReplanAfterAction = true
            }

            // 4. Post-action observation & verification
            var changedNothing = false
            if executedMutatingAction {
                await setState(.verifying)
                let verifyStartMs = MonotonicClock.nowMs()
                let settleMs = stepWasWaiting
                    ? min(config.verificationSettleMs, UInt64(max(0, config.maxWaitPerTurnMs - waitingMs - (verifyStartMs - stepStartMs))))
                    : config.verificationSettleMs
                if look.grid == nil, settleMs > 0 {
                    try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
                }
                if !isCancelled(epoch: epoch) {
                    let last = decision.actions.last { $0.kind != .finish }
                    // Without a picture nothing is known about the step, so the next look has to come first. That one says what is wrong when it fails too.
                    let after = look.grid == nil || lastExecutedKindInStep == .wait
                        ? try? await screen.captureFreshFrame() : await settled(after: last, from: look, epoch: epoch)
                    if after == nil { needsReobserveDueToStale = true }
                    actionToVerificationSamples.append(MonotonicClock.nowMs() - verifyStartMs)
                    // Only said when the pictures are fine enough to tell.
                    if let after, after.grid != nil { nextLook = after }
                    changedNothing = (lastExecutedKindInStep == .click || lastExecutedKindInStep == .doubleClick) && look.grid != nil && after?.grid != nil
                        && after.map { FrameStateSnapshot(frame: $0).isUnchanged(from: currentFrameSnapshot, maxHashDelta: config.maxPreActionHashDelta) } == true
                }
            }

            if isCancelled(epoch: epoch) { return cancelled() }

            if blockedDuplicateAction {
                consecutiveDuplicateSteps += 1
                totalDuplicateSteps += 1
                let duplicateBoundReached = consecutiveDuplicateSteps >= Self.maxConsecutiveDuplicateSteps
                    || totalDuplicateSteps >= Self.maxTotalDuplicateSteps
                if duplicateBoundReached || budgetedSteps + 1 >= config.maxStepsPerTurn {
                    let reply = duplicateBoundReached ? lastFailure.map { "That didn't work. \($0)" } ?? Self.unsureReply : Self.stepLimitReply
                    return await unfinished(reply)
                }
                continue
            }

            if executedAnyStepAction {
                sentBack = false
                consecutiveEmptySteps = 0
                consecutiveDuplicateSteps = 0
                lastEmptyStepFrame = nil
            }

            let stepCompletedCleanly = !needsReobserveDueToStale && !needsReplanAfterAction
            // The model chose these steps before seeing their effect. A wait or
            // a move in an ongoing task must be followed by a fresh observation.
            if stepWasWaiting || ongoing && executedAnyStepAction { continue }
            if decision.done && !decision.needsVerification && stepCompletedCleanly && !waitBudgetSpentInStep {
                if awaitingPaste, await browser?.hasHeldText() == true { continue }
                if changedNothing, !refusedDone, budgetedSteps + 1 < config.maxStepsPerTurn {
                    refusedDone = true
                    allOutcomes.append(ActionOutcome(
                        actionID: UUID().uuidString, kind: .finish, succeeded: false,
                        detail: "Not done yet: the screen looks the same as before that click. Look again. If it is done all the same, say so.", durationMs: 0))
                    continue
                }
                if let inbox, !inbox.close() { continue }
                return await finished(finalReply)
            }
        }

        return await unfinished(Self.stepLimitReply, noted: "Reached step limit: \(finalReply)")
    }

    private static let slowWaitAfterMs = 60_000.0, slowWaitMs = 12_000.0

    /// Keep only the last privacy-filtered frame. A blink or spinner should not
    /// force another model call. A larger change needs two consistent samples.
    private func interactiveChange(from before: FrameStateSnapshot, within ms: Double, slower: Bool,
                                   epoch: UInt64, inbox: TaskInbox?) async -> ScreenFrame? {
        let end = MonotonicClock.nowMs() + ms
        var previous: FrameStateSnapshot?
        var last: ScreenFrame?
        while !isCancelled(epoch: epoch), inbox?.hasNews != true, MonotonicClock.nowMs() < end {
            guard let now = try? await screen.captureFreshFrame() else { return nil }
            last = now
            let snap = FrameStateSnapshot(frame: now)
            if snap.display != before.display || snap.frontmostBundleID != before.frontmostBundleID || snap.windowTitle != before.windowTitle { return now }
            if !snap.isUnchanged(from: before, maxHashDelta: config.maxPreActionHashDelta) {
                if let previous, snap.isStill(since: previous) { return now }
                previous = snap
            } else { previous = nil }
            let pause = previous != nil ? 60.0 : (slower ? 300.0 : 120.0)
            await rest(ms: max(1, Int(min(pause, end - MonotonicClock.nowMs()))), epoch: epoch, inbox: inbox)
        }
        return last
    }

    /// Ends early when it is stopped, or when the owner says something.
    private func rest(ms: Int, epoch: UInt64, inbox: TaskInbox?) async {
        let end = MonotonicClock.nowMs() + Double(ms)
        while MonotonicClock.nowMs() < end, !isCancelled(epoch: epoch), !Task.isCancelled, inbox?.hasNews != true {
            try? await Task.sleep(for: .milliseconds(min(200, max(1, Int(end - MonotonicClock.nowMs())))))
        }
    }

    /// What the model hears about words that came in while it worked. The words are the owner's own.
    static func newWordsNote(fresh: String?, owed: String?, saidDone: Bool) -> String? {
        var out: [String] = []
        if let fresh { out.append("The person just said, while you were working: \"\(fresh)\". The instruction above is how the task is now. Keep what is done, and don't do it again. If it is about something you are making, put it in before you save, send or close that.") }
        if let owed {
            out.append((saidDone ? "You said you were done, but nothing has happened since the person said" : "Not done yet") + ": \"\(owed)\". Do it now. If it can't be done or needs no step, say why in one short sentence.")
        }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    /// What the owner reads after saying no for good.
    public static let deniedReply = "You said no, so I stopped."
    static let deniedDetail = "The person said no to this. Don't do it, and don't do the same thing another way. Go on without it, or say in one sentence what is left."
    private static let maxFailures = 3
    private static let mostCloseUps = 4

    private static func unreadOutcome(_ step: String) -> ActionOutcome {
        ActionOutcome(actionID: UUID().uuidString, kind: .finish, succeeded: false,
                      detail: "This step couldn't be read, so it and everything after it was not done: \(step.prefix(160)). Write it again, complete.", durationMs: 0)
    }

    /// Whether something may have happened all the same.
    private static func mayHaveRun(_ outcome: ActionOutcome) -> Bool {
        !outcome.safeToReplan && [.click, .doubleClick, .rightClick, .drag, .drawPath, .typeText, .pressKey].contains(outcome.kind)
    }

    /// Only what the owner asked for in their own words. A page or an app can't leave a note.
    private func remember(_ updates: [MemoryUpdate], said: String, taskID: Int64) async {
        guard MemoryRule.asks(said) else { return }
        for update in updates.prefix(3) where MemoryRule.fits(update.value, said: said) {
            let scope: MemoryScope = update.scope.lowercased().hasPrefix("pref") ? .preference : .global
            let before = try? await memory.listNotes(scope: scope).first { $0.key == update.key.trimmingCharacters(in: .whitespacesAndNewlines) }?.content
            guard before != update.value, let saved = try? await memory.upsertNote(scope: scope, key: update.key, content: String(update.value.prefix(400))) else { continue }
            await emit(.remembered(saved, before: before))
        }
    }

    /// What this task did that the next step is judged by.
    struct StepDeeds: Sendable {
        /// "Send it" is a yes for one message.
        var sent = false
        /// What was typed since the last Return. Nil after a key that brings back an old line.
        private(set) var line: String? = ""
        private var lastSend: Int?

        func isSecondSend(_ fingerprint: Int) -> Bool { lastSend == fingerprint }

        mutating func did(_ action: DesktopAction, fingerprint: Int, sends: Bool) {
            switch action.kind {
            case .typeText:
                let text = action.text ?? ""
                if let last = text.lastIndex(where: \.isNewline) { line = String(text[text.index(after: last)...]) } else if let line { self.line = line + text }
                if !sends { lastSend = nil }
            case .pressKey:
                let key = (action.key ?? "").lowercased().split(separator: "+").last.map(String.init) ?? ""
                line = ["return", "enter", "kpenter"].contains(key) ? "" : nil
            case .openApp, .focusApp: line = ""
            default: break
            }
            if sends {
                sent = true
                lastSend = fingerprint
            }
        }
    }

    private struct Judged { let assessment: SafetyAssessment, target: StepTarget? }

    /// By the thing it lands on, and by the model's words for it. The stricter one counts.
    private func judged(
        _ action: DesktopAction, fingerprint: Int, frame: ScreenFrame, mapper: CoordinateMapper, said: String, deeds: StepDeeds
    ) async -> Judged {
        var target: StepTarget?
        if judge != nil, [.click, .doubleClick, .rightClick, .drag, .pressKey, .typeText].contains(action.kind) {
            target = await desktop.target(of: action, end: false, frame: frame, mapper: mapper)
        }
        let base = safety.assess(
            action: action, targetApp: frame.frontmostApp, bundleID: frame.frontmostBundleID, userInstruction: said, windowTitle: frame.windowTitle, target: target, maySend: !deeds.sent)
        guard let judge, let target else { return Judged(assessment: again(base, fingerprint, deeds), target: nil) }
        let end = action.kind == .drag ? await desktop.target(of: action, end: true, frame: frame, mapper: mapper) : nil
        let maySend = !deeds.sent && SafetyPolicy.isExplicitRoutineSendAuthorized(
            userInstruction: said, actionReason: action.reason, targetApp: frame.frontmostApp, bundleID: frame.frontmostBundleID, windowTitle: frame.windowTitle)
        let assessment = judge.judge(StepToJudge(
            action: action, target: target, dropsOn: end, app: frame.frontmostApp, bundleID: frame.frontmostBundleID, window: frame.windowTitle, said: said, line: deeds.line ?? "",
            maySend: maySend, base: base))
        return Judged(assessment: again(assessment, fingerprint, deeds), target: target)
    }

    public static let sentAlready = "This was sent already, so it isn't sent again."

    private func again(_ assessment: SafetyAssessment, _ fingerprint: Int, _ deeds: StepDeeds) -> SafetyAssessment {
        guard assessment.sends, assessment.tier != .forbidden, deeds.isSecondSend(fingerprint) else { return assessment }
        return assessment.asking("This was sent already. Send it again?")
    }

    /// Reply when a long-running operation outlasts `maxWaitPerTurnMs`; the task stays active so the next instruction resumes it.
    public static let stillWaitingReply = "Still waiting for the task to finish. Say \"continue\" to keep checking."
    /// Reply when the task needs more than `maxStepsPerTurn` actions; the task stays active so the next instruction resumes it.
    public static let stepLimitReply = "This takes more steps than I do in one go. Say \u{201C}continue\u{201D} to go on."
    /// What the app looks for, to say it in its own words.
    public static let screenProblem = "I couldn't look at the screen: ", modelProblem = "The model had a problem: "
    public static let unsureReply = "I'm not sure this worked. Have a look."
    static let stuckReply = "I got stuck there. Say it once more."

    /// Wait range the desktop executor honours; requests outside it are clamped by `InputController`.
    private static let minimumWaitMs = 10
    private static let maximumWaitMs = 5_000
    private static let maxConsecutiveEmptySteps = 2
    /// Speculative-action slot of the step being decided, cancelled directly on interruption.
    private var activeStreamState: StreamedStepState?
    /// Dwell before revalidating a coordinate action when the executor does not glide the pointer.
    private static let preDispatchDwellMs = 60
    private static let maxConsecutiveDuplicateSteps = 2
    private static let maxTotalDuplicateSteps = 2
    private static let maxConsecutiveRepeatableActions = 3

    private static let repeatableNavigationKeys: Set<String> = [
        "up", "down", "left", "right",
        "uparrow", "downarrow", "leftarrow", "rightarrow",
        "tab", "pageup", "pagedown", "home", "end"
    ]

    private static func changesFocusOrUI(_ kind: DesktopActionKind) -> Bool {
        switch kind {
        case .openApp, .focusApp, .click, .doubleClick, .rightClick, .move, .drag, .drawPath, .scroll, .typeText, .pressKey, .wait:
            return true
        case .annotate, .clearAnnotations, .systemNotify, .browser, .zoom, .finish:
            return false
        }
    }

    private static func isDependentInputAction(_ kind: DesktopActionKind) -> Bool {
        switch kind {
        case .click, .doubleClick, .rightClick, .move, .drag, .drawPath, .scroll, .typeText, .pressKey, .openApp, .focusApp:
            return true
        case .wait, .annotate, .clearAnnotations, .systemNotify, .browser, .zoom, .finish:
            return false
        }
    }

    private static func isRepeatableAction(_ action: DesktopAction) -> Bool {
        switch action.kind {
        case .scroll, .move, .wait, .annotate, .clearAnnotations, .systemNotify, .browser:
            return true
        case .pressKey:
            let modifiers = (action.modifiers ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let key = (action.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return modifiers.isEmpty && repeatableNavigationKeys.contains(key)
        case .click, .doubleClick, .rightClick, .drag, .drawPath, .typeText, .openApp, .focusApp, .zoom, .finish:
            return false
        }
    }

    private static func resolvedAppKey(for frame: ScreenFrame) -> String {
        let bundle = frame.frontmostBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !bundle.isEmpty {
            return bundle
        }
        return frame.frontmostApp.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func frameMatchesApp(_ frame: ScreenFrame, normalizedAppName: String) -> Bool {
        guard !normalizedAppName.isEmpty else { return false }
        let frontApp = frame.frontmostApp.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !frontApp.isEmpty && (frontApp == normalizedAppName || frontApp.contains(normalizedAppName) || normalizedAppName.contains(frontApp)) {
            return true
        }
        let frontBundle = frame.frontmostBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let bundleSuffix = frontBundle.split(separator: ".").last, String(bundleSuffix) == normalizedAppName {
            return true
        }
        return false
    }

    /// What was done in this request, so that nothing is done twice by itself. A step counts the same whether it ran while the answer
    /// was still coming in or after it.
    private struct StepBook: Sendable {
        /// Each with the screen as it was before. The same step again is fine once that has changed.
        private var done: [ActionFingerprint: FrameStateSnapshot] = [:]
        private var last: ActionFingerprint?
        private var openedApps: Set<String> = []
        private var lastOpened: (app: String, cameFrom: String)?
        private var lastRepeat: (fingerprint: ActionFingerprint, frame: FrameStateSnapshot, count: Int)?
        var deeds = StepDeeds()

        /// "Another one", "do it again": then the same step is right.
        mutating func startOver() {
            done = [:]
            last = nil
            deeds.sent = false
        }

        mutating func did(_ action: DesktopAction, _ fingerprint: ActionFingerprint, on frame: FrameStateSnapshot, in appKey: String, sends: Bool) {
            if action.kind == .openApp || action.kind == .focusApp {
                if let app = fingerprint.appName, !app.isEmpty {
                    openedApps.insert(app)
                    lastOpened = (app, appKey)
                }
                lastRepeat = nil
            } else if action.kind == .wait {
                // Waiting leaves the repeat bookkeeping of the surrounding actions untouched.
            } else if TurnEngine.isRepeatableAction(action) {
                // Tab goes to another field, where the same words are right again.
                if action.kind == .pressKey { last = nil }
                didAgain(fingerprint, on: frame)
            } else {
                mayHaveDone(fingerprint, on: frame)
                lastRepeat = nil
            }
            deeds.did(action, fingerprint: fingerprint.hashValue, sends: sends)
        }

        /// It failed, and may have happened all the same.
        mutating func mayHaveDone(_ fingerprint: ActionFingerprint, on frame: FrameStateSnapshot) {
            done[fingerprint] = frame
            last = fingerprint
        }

        /// Something that may be done several times in a row.
        mutating func didAgain(_ fingerprint: ActionFingerprint, on frame: FrameStateSnapshot) {
            lastRepeat = (fingerprint, frame, lastRepeat?.fingerprint == fingerprint ? (lastRepeat?.count ?? 0) + 1 : 1)
        }

        func reasonToSkip(
            _ action: DesktopAction, _ fingerprint: ActionFingerprint, frame: ScreenFrame, snapshot: FrameStateSnapshot, appKey: String, maxHashDelta: Int
        ) -> String? {
            if action.kind == .wait { return nil }
            if action.kind == .openApp || action.kind == .focusApp {
                guard let app = fingerprint.appName, !app.isEmpty else { return nil }
                let isInFront = TurnEngine.frameMatchesApp(frame, normalizedAppName: app)
                guard openedApps.contains(app) && isInFront || lastOpened?.app == app && (isInFront || appKey == lastOpened?.cameFrom) else { return nil }
                return "Skipped already-completed app switch: \(action.appName ?? app)"
            }
            if TurnEngine.isRepeatableAction(action) {
                guard let lastRepeat, lastRepeat.fingerprint == fingerprint else { return nil }
                if snapshot.isUnchanged(from: lastRepeat.frame, maxHashDelta: maxHashDelta) { return "Skipped repeated \(action.kind.rawValue) on unchanged screen" }
                return lastRepeat.count >= TurnEngine.maxConsecutiveRepeatableActions ? "Skipped repeated \(action.kind.rawValue) after reaching repeat bound" : nil
            }
            // "Next" in the same spot is a new step once the window has moved on. The same words right after themselves never are.
            guard let before = done[fingerprint] else { return nil }
            if snapshot.isUnchanged(from: before, maxHashDelta: maxHashDelta) {
                return "Skipped already-completed action: \(action.kind.rawValue). The screen hasn't changed since. Try something else, or say you are done."
            }
            return action.kind == .typeText && last == fingerprint ? "Skipped already-completed action: \(action.kind.rawValue). These words are typed already." : nil
        }
    }

    private struct ActionFingerprint: Hashable {
        let kind: DesktopActionKind
        let targetAppKey: String
        let x: Int?
        let y: Int?
        let toX: Int?
        let toY: Int?
        let deltaX: Int?
        let deltaY: Int?
        let text: String?
        let key: String?
        let modifiers: [String]
        let appName: String?
        let durationMs: Int?
        let annotationSummary: String?

        init(action: DesktopAction, frame: ScreenFrame) {
            let appKey = TurnEngine.resolvedAppKey(for: frame)

            switch action.kind {
            case .openApp, .focusApp:
                self.kind = .openApp
                self.targetAppKey = ""
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = nil
                self.key = nil
                self.modifiers = []
                self.appName = action.appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                self.durationMs = nil
                self.annotationSummary = nil

            case .click, .doubleClick, .rightClick, .move:
                self.kind = action.kind
                self.targetAppKey = appKey
                self.x = action.x.map { Int($0.rounded()) }
                self.y = action.y.map { Int($0.rounded()) }
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = nil
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = nil
                self.annotationSummary = nil

            case .drag, .drawPath:
                self.kind = action.kind
                self.targetAppKey = appKey
                let strokes = action.resolvedStrokes
                let firstPt = strokes.first?.first
                let lastPt = strokes.last?.last
                self.x = (action.x ?? firstPt?.x).map { Int($0.rounded()) }
                self.y = (action.y ?? firstPt?.y).map { Int($0.rounded()) }
                self.toX = (action.toX ?? lastPt?.x).map { Int($0.rounded()) }
                self.toY = (action.toY ?? lastPt?.y).map { Int($0.rounded()) }
                self.deltaX = strokes.isEmpty ? nil : strokes.count
                self.deltaY = strokes.isEmpty ? nil : strokes.reduce(0) { $0 + $1.count }
                if action.isFileDrop {
                    self.text = "files:" + FileDrop.canonicalPaths(action.filePaths ?? []).joined(separator: "\n")
                } else if strokes.count > 1 || (strokes.first?.count ?? 0) > 2 {
                    self.text = strokes.map { stroke in
                        let mid = stroke[stroke.count / 2]
                        return "\(stroke.count):\(Int(mid.x.rounded())),\(Int(mid.y.rounded()))"
                    }.joined(separator: ";")
                } else {
                    self.text = nil
                }
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = nil
                self.annotationSummary = nil

            case .scroll:
                self.kind = .scroll
                self.targetAppKey = appKey
                self.x = action.x.map { Int($0.rounded()) }
                self.y = action.y.map { Int($0.rounded()) }
                self.toX = nil
                self.toY = nil
                self.deltaX = action.deltaX.map { Int($0.rounded()) }
                self.deltaY = action.deltaY.map { Int($0.rounded()) }
                self.text = nil
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = nil
                self.annotationSummary = nil

            case .typeText, .browser:
                self.kind = action.kind
                self.targetAppKey = appKey
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = action.text
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = nil
                self.annotationSummary = nil

            case .pressKey:
                self.kind = .pressKey
                self.targetAppKey = appKey
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = nil
                self.key = action.key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                self.modifiers = (action.modifiers ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
                    .sorted()
                self.appName = nil
                self.durationMs = nil
                self.annotationSummary = nil

            case .wait:
                self.kind = .wait
                self.targetAppKey = appKey
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = nil
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = action.durationMs
                self.annotationSummary = nil

            case .annotate:
                self.kind = .annotate
                self.targetAppKey = appKey
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = nil
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = nil
                if let ann = action.annotation {
                    let pt = ann.point.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" } ?? ""
                    let toPt = ann.toPoint.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" } ?? ""
                    let rect = ann.rect.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded())),\(Int($0.width.rounded())),\(Int($0.height.rounded()))" } ?? ""
                    let pts: String = {
                        let lists: [[Point2D]] = ann.strokes ?? (ann.points.map { [$0] } ?? [])
                        guard !lists.isEmpty else { return "" }
                        return lists.map { stroke in
                            let first = stroke.first.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" } ?? ""
                            let mid = stroke.isEmpty ? "" : "\(Int(stroke[stroke.count / 2].x.rounded())),\(Int(stroke[stroke.count / 2].y.rounded()))"
                            let last = stroke.last.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" } ?? ""
                            return "\(stroke.count):\(first)-\(mid)-\(last)"
                        }.joined(separator: ";")
                    }()
                    self.annotationSummary = "\(ann.kind.rawValue)|\(ann.label ?? "")|\(pt)|\(toPt)|\(rect)|\(pts)"
                } else {
                    self.annotationSummary = nil
                }

            case .clearAnnotations, .zoom, .finish:
                self.kind = action.kind
                self.targetAppKey = ""
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = nil
                self.key = nil
                self.modifiers = []
                self.appName = nil
                self.durationMs = nil
                self.annotationSummary = nil

            case .systemNotify:
                self.kind = .systemNotify
                self.targetAppKey = ""
                self.x = nil
                self.y = nil
                self.toX = nil
                self.toY = nil
                self.deltaX = nil
                self.deltaY = nil
                self.text = action.text ?? action.reason
                self.key = nil
                self.modifiers = []
                self.appName = action.appName
                self.durationMs = nil
                self.annotationSummary = nil
            }
        }
    }

    private struct FrameStateSnapshot: Equatable {
        let display: DisplayDescriptor
        let imageWidth: Int
        let imageHeight: Int
        let frontmostApp: String
        let frontmostBundleID: String
        let windowTitle: String
        let axSummary: String
        let perceptualHash: UInt64
        let grid: FrameGrid?

        /// For `Headway`: the same window with the same things in it is the same place.
        var place: Int {
            var hasher = Hasher()
            hasher.combine(frontmostBundleID)
            hasher.combine(windowTitle)
            hasher.combine(axSummary)
            hasher.combine(perceptualHash)
            return hasher.finalize()
        }

        init(frame: ScreenFrame) {
            self.grid = frame.grid
            self.display = frame.display
            self.imageWidth = frame.imageWidth
            self.imageHeight = frame.imageHeight
            self.frontmostApp = frame.frontmostApp
            self.frontmostBundleID = frame.frontmostBundleID
            self.windowTitle = frame.windowTitle
            self.axSummary = frame.axSummary
            self.perceptualHash = frame.perceptualHash
        }

        func isUnchanged(from other: FrameStateSnapshot, maxHashDelta: Int) -> Bool {
            display == other.display
                && imageWidth == other.imageWidth
                && imageHeight == other.imageHeight
                && frontmostApp == other.frontmostApp
                && frontmostBundleID == other.frontmostBundleID
                && windowTitle == other.windowTitle
                && axSummary == other.axSummary
                && FrameHash.hammingDistance(perceptualHash, other.perceptualHash) <= maxHashDelta
                && !looksDifferent(from: other)
        }

        /// Not one tile different, and the same words.
        func isSame(as other: FrameStateSnapshot) -> Bool {
            guard frontmostBundleID == other.frontmostBundleID, windowTitle == other.windowTitle, axSummary == other.axSummary else { return false }
            guard let grid, let old = other.grid else { return perceptualHash == other.perceptualHash }
            return grid.changes(from: old) == 0
        }

        /// Good enough to act on: a video or a spinner may go on.
        func isStill(since other: FrameStateSnapshot) -> Bool {
            guard frontmostBundleID == other.frontmostBundleID, windowTitle == other.windowTitle else { return false }
            guard let grid, let old = other.grid else { return perceptualHash == other.perceptualHash }
            return grid.changes(from: old) <= FrameGrid.columns * FrameGrid.rows / 50
        }

        /// The hash only sees the whole screen. A new page in a small window shows here. A blinking cursor is one or two tiles.
        private func looksDifferent(from other: FrameStateSnapshot) -> Bool {
            guard let grid, let old = other.grid else { return false }
            return grid.changes(from: old) >= 3
        }
    }

    private enum FrameFenceDecision {
        case valid
        case reobserve(reason: String, actualSeq: UInt64)
    }

    private func acquireDecisionFrame(step: Int) async throws -> ScreenFrame {
        // The picture after the last step, when it is still warm.
        if let ready = nextLook {
            nextLook = nil
            let age = MonotonicClock.nowMs() - ready.monotonicMs
            if step > 0, age >= 0, age < 400 || closeUpTaken { closeUpTaken = false; return ready }
        }
        if step == 0,
           let candidate = try? await screen.latestFrame() {
            let ageMs = MonotonicClock.nowMs() - candidate.monotonicMs
            if ageMs >= 0 && ageMs < config.initialLatestFrameMaxAgeMs {
                return candidate
            }
        }
        try Task.checkCancellation()
        return try await screen.captureFreshFrame()
    }

    /// The picture after a step. It waits until something has moved and then stands still, so a quick app is quick and a slow
    /// one gets its time. The model's next look uses the same picture.
    private func settled(after action: DesktopAction?, from before: ScreenFrame, epoch: UInt64) async -> ScreenFrame? {
        let start = MonotonicClock.nowMs()
        let opens = action.map { [.click, .doubleClick, .rightClick, .drag, .openApp, .focusApp].contains($0.kind) || $0.kind == .pressKey && !Self.isRepeatableAction($0) } ?? true
        let most = opens ? config.mostSettleMs : config.mostSettleMs / 3
        let old = FrameStateSnapshot(frame: before)
        var last: ScreenFrame?, moved = false
        while !isCancelled(epoch: epoch) {
            try? await Task.sleep(for: .milliseconds(last == nil ? 60 : 80))
            guard let now = try? await screen.captureFreshFrame() else { break }
            defer { last = now }
            let snapshot = FrameStateSnapshot(frame: now)
            if !moved { moved = !snapshot.isSame(as: old) }
            if moved, let last, snapshot.isStill(since: FrameStateSnapshot(frame: last)) { return now }
            if MonotonicClock.nowMs() - start >= most { return now }
        }
        return last
    }

    /// A look between two steps of one answer. Nil when the next one has to be planned again: another app or window, a dialog,
    /// something new around the place where it goes, or enough steps for one look.
    private func lookBetweenSteps(planned: ScreenFrame, before: ScreenFrame, did: DesktopAction, next: DesktopAction, count: Int, epoch: UInt64) async -> ScreenFrame? {
        guard planned.grid != nil, count < config.mostStepsPerLook, did.kind != .wait, next.kind != .openApp, next.kind != .focusApp, did.kind != .openApp, did.kind != .focusApp,
              let now = await settled(after: did, from: before, epoch: epoch), now.grid != nil,
              now.display == planned.display, now.imageWidth == planned.imageWidth, now.imageHeight == planned.imageHeight,
              now.frontmostBundleID == planned.frontmostBundleID, now.frontmostApp == planned.frontmostApp,
              // Typing often marks the window as changed.
              now.windowTitle == before.windowTitle || did.kind == .typeText,
              Self.dialogs(in: now) == Self.dialogs(in: planned) else { return nil }
        if let point = next.primaryPoint, !Self.isSameAround(point, now, planned) { return nil }
        if let x = next.toX, let y = next.toY, !Self.isSameAround(Point2D(x: x, y: y), now, planned) { return nil }
        // A scroll moves everything that was planned after it.
        if did.kind == .scroll, next.primaryPoint != nil { return nil }
        return now
    }

    private static func dialogs(in frame: ScreenFrame) -> Int {
        ["AXSheet", "AXDialog", "AXSystemDialog", "AXMenu "].reduce(0) { $0 + frame.axSummary.components(separatedBy: $1).count - 1 }
    }

    /// Whether the picture is the same 48 points around a place. What moves further away, such as a video, doesn't matter.
    private static func isSameAround(_ point: Point2D, _ now: ScreenFrame, _ then: ScreenFrame) -> Bool {
        guard let new = now.grid, let old = then.grid, then.imageWidth > 0, then.imageHeight > 0, now.display.cgBounds.width > 0, now.display.cgBounds.height > 0 else { return false }
        return !new.changed(
            from: old, x: point.x / Double(then.imageWidth), y: point.y / Double(then.imageHeight),
            reachX: 48 / now.display.cgBounds.width, reachY: 48 / now.display.cgBounds.height)
    }

    private func checkFrameStaleness(decisionFrame: ScreenFrame, near: Point2D? = nil) async -> FrameFenceDecision {
        let nowMs = MonotonicClock.nowMs()
        let ageMs = nowMs - decisionFrame.monotonicMs
        // Just looked. A third picture says nothing new.
        if decisionFrame.grid != nil, ageMs >= 0, ageMs < 120 { return .valid }

        guard let latest = try? await screen.captureFreshFrame() else {
            return .reobserve(reason: "No recent screen capture available", actualSeq: decisionFrame.sequence)
        }

        // The same window, and nothing new around the place: the plan is still good, however old it is and whatever moves elsewhere.
        if let near, latest.frontmostBundleID == decisionFrame.frontmostBundleID, latest.windowTitle == decisionFrame.windowTitle, latest.display == decisionFrame.display,
           latest.imageWidth == decisionFrame.imageWidth, latest.imageHeight == decisionFrame.imageHeight, Self.dialogs(in: latest) == Self.dialogs(in: decisionFrame),
           Self.isSameAround(near, latest, decisionFrame) { return .valid }

        if ageMs > config.maxFrameAgeMs {
            let latestAgeMs = MonotonicClock.nowMs() - latest.monotonicMs
            guard latest.sequence > decisionFrame.sequence else {
                return .reobserve(
                    reason: "Frame #\(decisionFrame.sequence) expired (\(Int(ageMs)) ms) without a newer sequence capture (#\(latest.sequence))",
                    actualSeq: latest.sequence
                )
            }
            guard latest.monotonicMs > decisionFrame.monotonicMs, latestAgeMs <= config.maxFrameAgeMs else {
                return .reobserve(
                    reason: "Frame #\(decisionFrame.sequence) expired (\(Int(ageMs)) ms) without a fresh capture (#\(latest.sequence))",
                    actualSeq: latest.sequence
                )
            }

            let decisionApp = decisionFrame.frontmostApp.trimmingCharacters(in: .whitespacesAndNewlines)
            let decisionBundle = decisionFrame.frontmostBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            let decisionWindow = decisionFrame.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decisionApp.isEmpty, !decisionBundle.isEmpty, !decisionWindow.isEmpty else {
                return .reobserve(
                    reason: "Frame #\(decisionFrame.sequence) expired without app or window identity",
                    actualSeq: latest.sequence
                )
            }
            guard latest.frontmostApp == decisionFrame.frontmostApp,
                  latest.frontmostBundleID == decisionFrame.frontmostBundleID,
                  latest.windowTitle == decisionFrame.windowTitle else {
                return .reobserve(reason: "Active window changed", actualSeq: latest.sequence)
            }

            guard decisionFrame.imageWidth > 0,
                  decisionFrame.imageHeight > 0,
                  latest.imageWidth == decisionFrame.imageWidth,
                  latest.imageHeight == decisionFrame.imageHeight,
                  latest.display == decisionFrame.display else {
                return .reobserve(
                    reason: "Display or image geometry changed since frame #\(decisionFrame.sequence)",
                    actualSeq: latest.sequence
                )
            }

            guard latest.perceptualHash == decisionFrame.perceptualHash else {
                let delta = FrameHash.hammingDistance(latest.perceptualHash, decisionFrame.perceptualHash)
                return .reobserve(
                    reason: "Screen visual content changed during expired-frame revalidation (dHash delta \(delta)) between frame #\(decisionFrame.sequence) and #\(latest.sequence)",
                    actualSeq: latest.sequence
                )
            }

            let decisionAX = decisionFrame.axSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decisionAX.isEmpty, latest.axSummary == decisionFrame.axSummary else {
                return .reobserve(
                    reason: "Accessibility summary missing or changed since frame #\(decisionFrame.sequence)",
                    actualSeq: latest.sequence
                )
            }

            return .valid
        }

        if latest.frontmostApp != decisionFrame.frontmostApp
            || latest.frontmostBundleID != decisionFrame.frontmostBundleID
            || latest.windowTitle != decisionFrame.windowTitle {
            return .reobserve(reason: "Active window changed", actualSeq: latest.sequence)
        }
        if latest.display != decisionFrame.display
            || latest.imageWidth != decisionFrame.imageWidth
            || latest.imageHeight != decisionFrame.imageHeight {
            return .reobserve(
                reason: "Display topology or active screen changed since frame #\(decisionFrame.sequence)",
                actualSeq: latest.sequence
            )
        }
        let delta = FrameHash.hammingDistance(latest.perceptualHash, decisionFrame.perceptualHash)
        if delta > config.maxPreActionHashDelta {
            return .reobserve(
                reason: "Screen visual content changed (dHash delta \(delta) > \(config.maxPreActionHashDelta)) between frame #\(decisionFrame.sequence) and #\(latest.sequence)",
                actualSeq: latest.sequence
            )
        }
        return .valid
    }

    private func setState(_ newState: AssistantState) async {
        self.state = newState
        await emit(.stateChanged(newState))
    }

    private func emit(_ event: TurnEvent) async {
        for listener in listeners.values {
            await listener.onEvent(event)
        }
    }

    // MARK: - Incremental Streaming Action & Annotation Dispatch

    private struct StreamedActionExecution: Sendable {
        let action: DesktopAction
        let index: Int
        let outcome: ActionOutcome
        let sends: Bool
    }

    private actor StreamedStepState {
        private var streamedAnnotations: [ScreenAnnotation] = []
        private var dispatchedActionIndex: Int?
        private var dispatchedAction: DesktopAction?
        private var actionTask: Task<StreamedActionExecution, Never>?
        private var recordedFirstActionFlag: Bool = false

        func appendAnnotation(_ ann: ScreenAnnotation) -> [ScreenAnnotation] {
            streamedAnnotations.append(ann)
            return streamedAnnotations
        }

        func emittedAnnotationsSnapshot() -> [ScreenAnnotation] {
            streamedAnnotations
        }

        func hasDispatchedAction() -> Bool {
            dispatchedActionIndex != nil
        }

        /// The answer is whole, so no other step starts by itself. The one that did, if any.
        func close() -> DesktopAction? {
            closed = true
            return dispatchedAction
        }

        func markFirstActionRecorded() {
            recordedFirstActionFlag = true
        }

        func didRecordFirstAction() -> Bool {
            recordedFirstActionFlag
        }

        /// Claims the speculative slot. Fails once the slot is taken, the decision loop has taken
        /// over, or the step was cancelled.
        func reserve(index: Int, action: DesktopAction) -> Bool {
            guard !closed, dispatchedActionIndex == nil else { return false }
            dispatchedActionIndex = index
            dispatchedAction = action
            return true
        }

        func registerActionTask(index: Int, task: Task<StreamedActionExecution, Never>) -> Bool {
            defer { resumeWaiters() }
            guard !cancelled, dispatchedActionIndex == index, actionTask == nil else {
                task.cancel()
                return false
            }
            actionTask = task
            return true
        }

        func cancelRunningAction() {
            closed = true
            cancelled = true
            actionTask?.cancel()
            actionTask = nil
            resumeWaiters()
        }

        /// Closes the slot and returns the speculative execution, waiting for a reserved one that
        /// is still being set up so the decision loop never runs the same action a second time.
        func awaitCompletedAction() async -> StreamedActionExecution? {
            closed = true
            while dispatchedActionIndex != nil, actionTask == nil, !cancelled {
                await withCheckedContinuation { reservationWaiters.append($0) }
            }
            guard let task = actionTask else { return nil }
            let result = await task.value
            actionTask = nil
            return result
        }

        private var closed = false
        private var cancelled = false
        private var reservationWaiters: [CheckedContinuation<Void, Never>] = []

        private func resumeWaiters() {
            let waiters = reservationWaiters
            reservationWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
    }

    private func handleStreamedDecisionChunk(
        _ chunk: StreamingDecisionChunk,
        userInstruction: String,
        streamState: StreamedStepState,
        epoch: UInt64,
        turnStartMs: Double,
        frame: ScreenFrame,
        mapper: CoordinateMapper,
        currentFrameSnapshot: FrameStateSnapshot,
        currentAppKey: String,
        book: StepBook,
        saidNo: Bool
    ) async {
        guard !isCancelled(epoch: epoch) else { return }

        switch chunk {
        case .statusLabel(let label):
            if !(await streamState.hasDispatchedAction()), !label.isEmpty {
                await setState(.thinking(label: label))
            }

        case .annotation(let ann, _):
            let allSoFar = await streamState.appendAnnotation(ann)
            await emit(.annotationsUpdated(allSoFar, display: frame.display, imageSize: (frame.imageWidth, frame.imageHeight)))

        case .action(let action, let index):
            // Only speculatively dispatch the first reversible non-finish action while tokens stream.
            guard index == 0,
                  action.kind != .finish,
                  action.kind != .wait,
                  action.kind != .annotate,
                  action.kind != .clearAnnotations,
                  action.kind != .browser,
                  action.kind != .zoom,
                  !(await streamState.hasDispatchedAction()) else {
                return
            }

            let fingerprint = ActionFingerprint(action: action, frame: frame)
            // After a no, the next step waits until it is known that it isn't the same thing.
            guard !saidNo else { return }
            guard book.reasonToSkip(
                action, fingerprint, frame: frame, snapshot: currentFrameSnapshot, appKey: currentAppKey, maxHashDelta: config.maxPreActionHashDelta
            ) == nil else { return }

            // Safety first: NEVER speculatively execute consequential or forbidden actions while streaming.
            let judged = await self.judged(action, fingerprint: fingerprint.hashValue, frame: frame, mapper: mapper, said: userInstruction, deeds: book.deeds)
            let assessment = judged.assessment, target = judged.target
            guard !isCancelled(epoch: epoch), assessment.tier == .safe || assessment.tier == .reversible else {
                return
            }

            // Respect user physical input quiet period; defer if user just touched mouse/keyboard.
            let sincePhysicalMs = MonotonicClock.nowMs() - lastUserPhysicalInputMs
            if lastUserPhysicalInputMs > 0 && sincePhysicalMs < config.userInterventionQuietMs {
                return
            }

            var screenPoint: Point2D?
            if let anchor = action.primaryPoint {
                screenPoint = mapper.imagePixelToCGScreenPoint(
                    pixel: anchor,
                    imageWidth: frame.imageWidth,
                    imageHeight: frame.imageHeight,
                    display: frame.display
                )
            } else if [.openApp, .focusApp, .scroll, .typeText, .pressKey].contains(action.kind) {
                screenPoint = Point2D(
                    x: frame.display.cgBounds.x + frame.display.cgBounds.width * 0.5,
                    y: frame.display.cgBounds.y + frame.display.cgBounds.height * 0.45
                )
            }

            // Claim the single speculative slot before any suspension, so the decision loop either
            // waits for this execution or runs the action itself, never both.
            guard await streamState.reserve(index: index, action: action) else { return }

            // Record true TTFA the instant the streamed action launches cursor/execution!
            intentToFirstActionSamples.append(MonotonicClock.nowMs() - turnStartMs)
            await streamState.markFirstActionRecorded()

            let label = action.words
            await setState(.acting(label: label))
            await emit(.actionStarted(action, screenPoint: screenPoint))

            let isCoordinateAction = [.click, .doubleClick, .rightClick, .drag, .drawPath, .move, .scroll].contains(action.kind)
            let hasExplicitPoint = isCoordinateAction && action.primaryPoint != nil && screenPoint != nil
            let task = Task<StreamedActionExecution, Never> { [weak self] in
                let outcome = await self?.runStreamed(action, target: target, hasPoint: hasExplicitPoint, isCoordinateAction: isCoordinateAction, frame: frame, mapper: mapper, epoch: epoch)
                    ?? ActionOutcome(actionID: action.id, kind: action.kind, succeeded: false, detail: "Engine released", durationMs: 0, cancelled: true)
                return StreamedActionExecution(action: action, index: index, outcome: outcome, sends: assessment.sends)
            }
            _ = await streamState.registerActionTask(index: index, task: task)
        }
    }

    /// The first step of an answer that is still coming in, with the same checks as any other.
    private func runStreamed(
        _ action: DesktopAction, target: StepTarget?, hasPoint: Bool, isCoordinateAction: Bool, frame: ScreenFrame, mapper: CoordinateMapper, epoch: UInt64
    ) async -> ActionOutcome {
        func not(_ detail: String, cancelled: Bool = false, stale: Bool = false) -> ActionOutcome {
            ActionOutcome(actionID: action.id, kind: action.kind, succeeded: false, detail: detail, durationMs: 0, skippedDueToStaleFrame: stale, cancelled: cancelled)
        }
        var isOver: Bool { Task.isCancelled || isCancelled(epoch: epoch) }
        if isOver { return not("Cancelled", cancelled: true) }
        if hasPoint {
            do {
                if try await !desktop.preparePointer(for: action, frame: frame, mapper: mapper) { try await Task.sleep(for: .milliseconds(Self.preDispatchDwellMs)) }
            } catch is CancellationError {
                return not("Cancelled", cancelled: true)
            } catch { return not(error.localizedDescription) }
        }
        if isOver { return not("Cancelled", cancelled: true) }
        // The picture says whether the window is the same, the thing itself whether it is still there.
        if let target, target.read == .found, !AppRole.content.contains(target.role) {
            guard let now = await desktop.target(of: action, end: false, frame: frame, mapper: mapper), target.isSame(as: now) else {
                await recordStaleFrameRejection(expectedSeq: frame.sequence, actualSeq: frame.sequence, reason: "Something else is there now")
                return not("Not done: something else is there now. Look again.", stale: true)
            }
        }
        if isCoordinateAction || [.pressKey, .typeText].contains(action.kind) {
            let fence = await checkFrameStaleness(decisionFrame: frame, near: isCoordinateAction && action.kind != .drag ? action.primaryPoint : nil)
            if isOver { return not("Cancelled", cancelled: true) }
            if case .reobserve(let reason, let actualSeq) = fence {
                await recordStaleFrameRejection(expectedSeq: frame.sequence, actualSeq: actualSeq, reason: reason)
                return not("Skipped stale action: \(reason)", stale: true)
            }
        }
        let startMs = MonotonicClock.nowMs()
        do { return try await desktop.execute(action: action, frame: frame, mapper: mapper) } catch {
            return ActionOutcome(
                actionID: action.id, kind: action.kind, succeeded: false, detail: error.localizedDescription, durationMs: MonotonicClock.nowMs() - startMs,
                safeToReplan: (error as? any HarmlessFailure)?.didNothing == true)
        }
    }

    private func recordStaleFrameRejection(expectedSeq: UInt64, actualSeq: UInt64, reason: String) async {
        staleFrameRejections += 1
        await emit(.staleFrameDetected(expectedSeq: expectedSeq, actualSeq: actualSeq, reason: reason))
    }
}
