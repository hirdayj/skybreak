import CloudglideCore
import Foundation

// Made-up screens for the tests. In a file of their own, so the check on Linux has them too.

func makeDisplay(id: UInt32 = 1, x: Double = 0, y: Double = 0, w: Double = 1440, h: Double = 900, scale: Double = 2.0, primary: Bool = true) -> DisplayDescriptor {
    DisplayDescriptor(displayID: id, cgBounds: Rect2D(x: x, y: y, width: w, height: h), scaleFactor: scale, isPrimary: primary)
}

func makeFrame(
    seq: UInt64 = 1,
    hash: UInt64 = 0x00FF_00FF_00FF_00FF,
    ageMs: Double = 0,
    app: String = "TextEdit",
    bundleID: String = "com.apple.TextEdit",
    windowTitle: String = "Untitled",
    axSummary: String = "",
    imageWidth: Int = 1440,
    imageHeight: Int = 900,
    display: DisplayDescriptor? = nil,
    jpegData: Data = Data([0xFF, 0xD8, 0xFF, 0xD9])
) -> ScreenFrame {
    ScreenFrame(
        sequence: seq,
        monotonicMs: MonotonicClock.nowMs() - ageMs,
        display: display ?? makeDisplay(),
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        jpegData: jpegData,
        perceptualHash: hash,
        frontmostApp: app,
        frontmostBundleID: bundleID,
        windowTitle: windowTitle,
        axSummary: axSummary
    )
}

// MARK: - Test Doubles

actor FakeScreenCapture: ScreenCaptureProvider {
    private var frames: [ScreenFrame]
    private var idx: Int = 0
    private var topology: [DisplayDescriptor]

    init(frames: [ScreenFrame], topology: [DisplayDescriptor]? = nil) {
        self.frames = frames
        self.topology = topology ?? [frames[0].display]
    }

    func pushFrame(_ frame: ScreenFrame) {
        frames.append(frame)
        idx = frames.count - 1
    }

    func latestFrame() async throws -> ScreenFrame {
        frames[min(idx, frames.count - 1)]
    }

    func captureFreshFrame() async throws -> ScreenFrame {
        if idx + 1 < frames.count {
            idx += 1
        }
        return frames[idx]
    }

    func currentDisplayTopology() async -> [DisplayDescriptor] {
        topology
    }
}

actor FakeDesktopExecutor: DesktopToolExecutor {
    private(set) var executedActions: [DesktopAction] = []
    private(set) var releaseCount: Int = 0
    private var actionDelayNs: UInt64

    init(actionDelayNs: UInt64 = 0) {
        self.actionDelayNs = actionDelayNs
    }

    func execute(action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> ActionOutcome {
        if actionDelayNs > 0 {
            try await Task.sleep(nanoseconds: actionDelayNs)
        }
        executedActions.append(action)
        return ActionOutcome(actionID: action.id, kind: action.kind, succeeded: true, detail: "Executed \(action.kind.rawValue)", durationMs: 2.0)
    }

    func releaseAllHeldInputs() async {
        releaseCount += 1
    }
}

/// Records when the engine asks for the pointer glide relative to input dispatch.
actor GlidingDesktopExecutor: DesktopToolExecutor {
    private(set) var log: [String] = []
    private(set) var executedAtMs: [Double] = []
    private(set) var glideFinishedAtMs: [Double] = []
    private(set) var glideStarted = false
    private let glideNs: UInt64

    init(glideNs: UInt64) {
        self.glideNs = glideNs
    }

    func preparePointer(for action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> Bool {
        log.append("prepare:\(action.kind.rawValue)")
        guard action.leadsWithPointerMove else {
            glideFinishedAtMs.append(MonotonicClock.nowMs())
            return false
        }
        glideStarted = true
        do {
            try await Task.sleep(nanoseconds: glideNs)
        } catch {
            log.append("glide-cancelled")
            throw error
        }
        glideFinishedAtMs.append(MonotonicClock.nowMs())
        return true
    }

    func execute(action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> ActionOutcome {
        log.append("execute:\(action.kind.rawValue)")
        executedAtMs.append(MonotonicClock.nowMs())
        return ActionOutcome(actionID: action.id, kind: action.kind, succeeded: true, detail: "Executed \(action.kind.rawValue)", durationMs: 1)
    }

    func releaseAllHeldInputs() async {}
}

actor FakeSpeechSink: SpeechOutputSink {
    private(set) var spoken: [String] = []
    private(set) var stopCount: Int = 0

    func speak(_ text: String) async {
        spoken.append(text)
    }

    func stopImmediately() async {
        stopCount += 1
    }
}

actor ScriptedModelProvider: ModelProvider {
    private var decisions: [ModelDecision]
    private var delayNs: UInt64
    private var onDecideHook: (@Sendable (TurnContext) async -> Void)?
    private(set) var callCount: Int = 0

    nonisolated var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            providerID: "scripted-test",
            displayName: "Scripted Test Double",
            authMode: .testDouble,
            streamingAudioInput: false,
            streamingAudioOutput: false,
            streamingVideoInput: false,
            supportsImages: true,
            supportsTools: true,
            supportsStructuredOutput: true,
            supportsCancellation: true,
            recommendedPipeline: .cascadedBatch,
            defaultModel: "scripted-1",
            availableModels: ["scripted-1"],
            notes: "Deterministic test double"
        )
    }

    init(decisions: [ModelDecision], delayNs: UInt64 = 0, onDecideHook: (@Sendable (TurnContext) async -> Void)? = nil) {
        self.decisions = decisions
        self.delayNs = delayNs
        self.onDecideHook = onDecideHook
    }

    func healthCheck() async -> ProviderHealth {
        ProviderHealth(providerID: "scripted-test", available: true, reason: "ok", capabilities: capabilities)
    }

    func decide(context: TurnContext) async throws -> ModelDecision {
        callCount += 1
        if let hook = onDecideHook {
            await hook(context)
        }
        if delayNs > 0 {
            try await Task.sleep(nanoseconds: delayNs)
        }
        let idx = min(callCount - 1, decisions.count - 1)
        return decisions[idx]
    }
}

enum ScriptedTestError: Error, LocalizedError {
    case captureUnavailable(String)
    case actionFailed(String)

    var errorDescription: String? {
        switch self {
        case .captureUnavailable(let msg): return msg
        case .actionFailed(let msg): return msg
        }
    }
}

actor ScriptedScreenCapture: ScreenCaptureProvider {
    private let topology: [DisplayDescriptor]
    private var latestQueue: [Result<ScreenFrame, Error>]
    private var freshQueue: [Result<ScreenFrame, Error>]
    private var latestIdx: Int = 0
    private var freshIdx: Int = 0
    private(set) var latestFrameCalls: Int = 0
    private(set) var freshFrameCalls: Int = 0

    init(
        latestFrames: [Result<ScreenFrame, Error>],
        freshFrames: [Result<ScreenFrame, Error>],
        topology: [DisplayDescriptor]? = nil
    ) {
        self.latestQueue = latestFrames
        self.freshQueue = freshFrames
        if let topology {
            self.topology = topology
        } else if case .success(let f) = freshFrames.first {
            self.topology = [f.display]
        } else if case .success(let f) = latestFrames.first {
            self.topology = [f.display]
        } else {
            self.topology = [makeDisplay()]
        }
    }

    func latestFrame() async throws -> ScreenFrame {
        latestFrameCalls += 1
        let item = latestQueue[min(latestIdx, latestQueue.count - 1)]
        if latestIdx + 1 < latestQueue.count {
            latestIdx += 1
        }
        return try item.get()
    }

    func captureFreshFrame() async throws -> ScreenFrame {
        freshFrameCalls += 1
        let item = freshQueue[min(freshIdx, freshQueue.count - 1)]
        if freshIdx + 1 < freshQueue.count {
            freshIdx += 1
        }
        return try item.get()
    }

    func currentDisplayTopology() async -> [DisplayDescriptor] {
        topology
    }
}

actor ControllableDesktopExecutor: DesktopToolExecutor {
    enum Behavior: Sendable {
        case succeed
        case returnFailure(String)
        case returnReplannableFailure(String)
        case throwError(String)
    }

    private var behaviors: [Behavior]
    private var callIdx: Int = 0
    private(set) var executedActions: [DesktopAction] = []
    private(set) var releaseCount: Int = 0

    init(behaviors: [Behavior]) {
        self.behaviors = behaviors
    }

    func execute(action: DesktopAction, frame: ScreenFrame, mapper: CoordinateMapper) async throws -> ActionOutcome {
        executedActions.append(action)
        let behavior = behaviors[min(callIdx, behaviors.count - 1)]
        callIdx += 1
        switch behavior {
        case .succeed:
            return ActionOutcome(actionID: action.id, kind: action.kind, succeeded: true, detail: "Executed \(action.kind.rawValue)", durationMs: 2.0)
        case .returnFailure(let detail):
            return ActionOutcome(actionID: action.id, kind: action.kind, succeeded: false, detail: detail, durationMs: 2.0)
        case .returnReplannableFailure(let detail):
            return ActionOutcome(actionID: action.id, kind: action.kind, succeeded: false, detail: detail, durationMs: 2.0, safeToReplan: true)
        case .throwError(let message):
            throw ScriptedTestError.actionFailed(message)
        }
    }

    func releaseAllHeldInputs() async {
        releaseCount += 1
    }
}
