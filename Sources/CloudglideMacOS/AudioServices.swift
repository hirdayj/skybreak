import Foundation
import os
import CloudglideCore

/// Microphone PCM stays in memory. The speech model receives only bounded, voiced clips.
@MainActor
public final class AudioCaptureService {
    public struct Callbacks {
        public var onAudioLevel: (Float) -> Void
        public var onSpeechStart: () -> Void
        public var onPreview: ([Float]) -> Void
        public var onEndpointCandidate: ([Float]) -> Void
        public var onEndpointCandidateRevoked: () -> Void
        public var onUtteranceAudioReady: ([Float], Double) -> Void
        /// Nothing comes from the microphone any more. It is tried again by itself.
        public var onQuiet: () -> Void
        public var onBack: () -> Void
        /// It didn't come back. Nothing listens any more.
        public var onLost: () -> Void

        public init(
            onAudioLevel: @escaping (Float) -> Void = { _ in },
            onSpeechStart: @escaping () -> Void = {},
            onPreview: @escaping ([Float]) -> Void = { _ in },
            onEndpointCandidate: @escaping ([Float]) -> Void = { _ in },
            onEndpointCandidateRevoked: @escaping () -> Void = {},
            onUtteranceAudioReady: @escaping ([Float], Double) -> Void = { _, _ in },
            onQuiet: @escaping () -> Void = {},
            onBack: @escaping () -> Void = {},
            onLost: @escaping () -> Void = {}
        ) {
            self.onAudioLevel = onAudioLevel
            self.onSpeechStart = onSpeechStart
            self.onPreview = onPreview
            self.onEndpointCandidate = onEndpointCandidate
            self.onEndpointCandidateRevoked = onEndpointCandidateRevoked
            self.onUtteranceAudioReady = onUtteranceAudioReady
            self.onQuiet = onQuiet
            self.onBack = onBack
            self.onLost = onLost
        }
    }

    private final class AudioChunkQueue: Sendable {
        private struct State {
            var token: Int = 0
            var chunks: [[Float]] = []
            var queuedSamples: Int = 0
            var drainScheduled: Bool = false
        }

        private let maxQueuedSamples: Int
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(maxQueuedSamples: Int) {
            self.maxQueuedSamples = maxQueuedSamples
        }

        func reset(token: Int) {
            state.withLock { state in
                state.token = token
                state.chunks.removeAll(keepingCapacity: true)
                state.queuedSamples = 0
                state.drainScheduled = false
            }
        }

        func isValid(token: Int) -> Bool {
            state.withLock { $0.token == token }
        }

        func enqueue(_ chunk: [Float], token: Int) -> Bool {
            state.withLock { state in
                guard state.token == token, !chunk.isEmpty else { return false }
                state.chunks.append(chunk)
                state.queuedSamples += chunk.count
                if state.queuedSamples > maxQueuedSamples, state.chunks.count > 1 {
                    var dropCount = 0
                    while state.queuedSamples > maxQueuedSamples, state.chunks.count - dropCount > 1 {
                        state.queuedSamples -= state.chunks[dropCount].count
                        dropCount += 1
                    }
                    if dropCount > 0 {
                        state.chunks.removeFirst(dropCount)
                    }
                }
                if state.drainScheduled {
                    return false
                }
                state.drainScheduled = true
                return true
            }
        }

        func takeAll(token: Int) -> [[Float]] {
            state.withLock { state in
                guard state.token == token else { return [] }
                let result = state.chunks
                state.chunks.removeAll(keepingCapacity: true)
                state.queuedSamples = 0
                state.drainScheduled = false
                return result
            }
        }
    }

    // 16 kHz mono PCM timing delegated to SpeechVADEngine
    private static let frameSamples: Int = SpeechVADEngine.frameSamples
    private static let frameDurationMs: Double = SpeechVADEngine.frameDurationMs
    private static let maxQueuedSamples: Int = 240_000      // 15 s, so a busy moment never drops what was said
    private static let audioLevelIntervalMs: Double = 33.0  // ~30 Hz UI level updates

    /// An Allow question is open, so a lone "yes" is expected.
    public var expectsAnswer: Bool {
        get { vad.expectsAnswer }
        set { vad.expectsAnswer = newValue }
    }

    /// The one the owner chose, by its id in `Microphones`. Empty: the one chosen in macOS.
    public var microphone = "" {
        didSet { if microphone != oldValue, isListening { scheduleReconfigure(expectedToken: generation) } }
    }

    /// Makes a microphone for each try. The tests put in their own.
    private let makeSource: @Sendable () -> any MicrophoneSource
    /// A microphone that hasn't answered by then is left behind.
    private let openLimit: Double
    private var line: MicrophoneLine?
    /// The one before, which may still be closing.
    private var closing: MicrophoneLine?
    /// Until it is open, nothing else is tried and nothing is heard. What changes meanwhile counts right after.
    private var isOpening = false
    private var changedMeanwhile = false
    private var reconfigureTask: Task<Void, Never>?
    private let chunkQueue = AudioChunkQueue(maxQueuedSamples: AudioCaptureService.maxQueuedSamples)

    private var watch = MicrophoneWatch(now: 0)
    private var watchTask: Task<Void, Never>?
    private var saidQuiet = false

    private var isListening = false
    private var callbacks = Callbacks()
    private var generation = 0

    // Streaming audio buffer & SpeechVADEngine
    private var pendingSamples: [Float] = []
    private var vad = SpeechVADEngine()
    private var lastAudioLevelAtMs: Double = 0

    public convenience init() { self.init(openLimit: 5) { RealMicrophone() } }

    public init(openLimit: Double, source: @escaping @Sendable () -> any MicrophoneSource) {
        self.openLimit = openLimit
        makeSource = source
    }

    /// Gives back when the microphone is open. Whoever stops or starts it again meanwhile gets a `CancellationError` here.
    public func start(callbacks: Callbacks) async throws {
        stop()
        self.callbacks = callbacks
        resetAudioPipelineState()
        let token = generation
        chunkQueue.reset(token: token)
        isListening = true
        do {
            await closing?.close()
            guard generation == token else { throw CancellationError() }
            closing = nil
            try await openLine(token: token)
            startWatch()
        } catch {
            // Somebody else has it by now.
            if generation == token { stop() }
            throw error
        }
    }

    public func stop() {
        generation &+= 1
        reconfigureTask?.cancel()
        reconfigureTask = nil
        watchTask?.cancel()
        watchTask = nil
        chunkQueue.reset(token: generation)
        if let line {
            line.drop()
            closing = line
        }
        line = nil
        isOpening = false
        changedMeanwhile = false
        isListening = false
        callbacks = Callbacks()
        resetAudioPipelineState()
    }

    @discardableResult
    public func finishUtterance() -> Bool {
        finishUtteranceInternal(flushPending: true)
    }

    /// Twice a second: does anything still arrive? It costs nothing, and tells a broken microphone from a quiet room.
    private func startWatch() {
        watch = MicrophoneWatch(now: MonotonicClock.nowMs())
        saidQuiet = false
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, isListening else { return }
                switch watch.check(now: MonotonicClock.nowMs()) {
                case .nothing: break
                case .tryAgain:
                    if !saidQuiet { saidQuiet = true; callbacks.onQuiet() }
                    scheduleReconfigure(expectedToken: generation)
                case .giveUp:
                    let lost = callbacks.onLost
                    stop()
                    lost()
                    return
                }
            }
        }
    }

    /// Everything that talks to macOS about sound happens on the line's own thread. After each wait it is looked at whether this is still wanted.
    private func openLine(token: Int) async throws {
        let new = MicrophoneLine(makeSource())
        line = new
        isOpening = true
        changedMeanwhile = false
        let queue = chunkQueue
        do {
            try await new.open(device: microphone, within: openLimit, sound: { [weak self] chunk in
                guard queue.enqueue(chunk, token: token) else { return }
                Task { @MainActor [weak self] in self?.drainAudioQueue(expectedToken: token) }
            }, changed: { [weak self] in
                Task { @MainActor [weak self] in self?.scheduleReconfigure(expectedToken: token) }
            })
        } catch {
            new.drop()
            if line === new { (line, isOpening) = (nil, false) }
            throw error
        }
        guard generation == token, line === new else {
            new.drop()
            throw CancellationError()
        }
        isOpening = false
        if changedMeanwhile { scheduleReconfigure(expectedToken: token) }
        // What came in already, after whoever waits for this knows that it is open.
        Task { self.drainAudioQueue(expectedToken: token) }
    }

    private func scheduleReconfigure(expectedToken: Int) {
        guard isListening, generation == expectedToken else { return }
        guard !isOpening else { return changedMeanwhile = true }
        reconfigureTask?.cancel()
        reconfigureTask = Task { @MainActor [weak self] in
            await self?.reconfigureEngine(expectedToken: expectedToken)
        }
    }

    private func reconfigureEngine(expectedToken: Int) async {
        // Debounce rapid macOS route-change bursts (e.g. Bluetooth HFP/A2DP switching)
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, isListening, generation == expectedToken else { return }

        drainAudioQueue(expectedToken: expectedToken)
        guard !Task.isCancelled, isListening, generation == expectedToken else { return }

        if vad.inSpeech, vad.triggered {
            _ = finishUtteranceInternal(flushPending: true)
            guard !Task.isCancelled, isListening, generation == expectedToken else { return }
        }

        let old = line
        line = nil
        generation &+= 1
        let newToken = generation
        chunkQueue.reset(token: newToken)
        resetAudioPipelineState()
        await old?.close()

        let retryDelaysMs: [UInt64] = [0, 200, 400, 700]
        for delayMs in retryDelaysMs {
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, isListening, generation == newToken else { return }
            do {
                try await openLine(token: newToken)
                reconfigureTask = nil
                return
            } catch is MicrophoneLine.TooLong {
                // It took all the time there is. The watch decides whether it is tried again.
                reconfigureTask = nil
                return
            } catch {}
        }
        // The watch says so, and tries again until it gives up.
        reconfigureTask = nil
    }

    private func drainAudioQueue(expectedToken: Int) {
        guard isListening, !isOpening, generation == expectedToken else { return }
        let chunks = chunkQueue.takeAll(token: expectedToken)
        guard !chunks.isEmpty else { return }
        if watch.heard(now: MonotonicClock.nowMs()), saidQuiet {
            saidQuiet = false
            callbacks.onBack()
        }

        for chunk in chunks {
            pendingSamples.append(contentsOf: chunk)
        }

        let totalFrames = pendingSamples.count / Self.frameSamples
        guard totalFrames > 0 else { return }

        let consumableCount = totalFrames * Self.frameSamples
        let batch = Array(pendingSamples.prefix(consumableCount))
        pendingSamples.removeFirst(consumableCount)

        let nowMs = MonotonicClock.nowMs()
        var batchPeakLevel: Float = 0
        var offset = 0

        for frameIndex in 0..<totalFrames {
            guard isListening, generation == expectedToken else { return }
            let end = offset + Self.frameSamples
            let frameTimeMs = nowMs - Double(totalFrames - 1 - frameIndex) * Self.frameDurationMs
            let level = processFrame(batch[offset..<end], timestampMs: frameTimeMs, expectedToken: expectedToken)
            if level > batchPeakLevel { batchPeakLevel = level }
            offset = end
        }

        guard isListening, generation == expectedToken else { return }

        if lastAudioLevelAtMs == 0 || nowMs - lastAudioLevelAtMs >= Self.audioLevelIntervalMs {
            lastAudioLevelAtMs = nowMs
            callbacks.onAudioLevel(batchPeakLevel)
        }
    }

    private func processFrame(_ frame: ArraySlice<Float>, timestampMs: Double, expectedToken: Int) -> Float {
        let (level, events) = vad.processFrame(frame, timestampMs: timestampMs)
        for event in events {
            guard isListening, generation == expectedToken else { return level }
            switch event {
            case .speechStarted:
                callbacks.onSpeechStart()
            case .previewReady(let samples):
                callbacks.onPreview(samples)
            case .endpointCandidate(let samples):
                callbacks.onEndpointCandidate(samples)
            case .endpointCandidateRevoked:
                callbacks.onEndpointCandidateRevoked()
            case .utteranceCompleted(let samples, let voiceEndMs):
                callbacks.onUtteranceAudioReady(samples, voiceEndMs)
            }
        }
        return level
    }

    @discardableResult
    private func finishUtteranceInternal(flushPending: Bool) -> Bool {
        guard isListening, vad.inSpeech else { return false }
        let extra: [Float]
        if flushPending, !pendingSamples.isEmpty {
            extra = pendingSamples
            pendingSamples.removeAll(keepingCapacity: true)
        } else {
            extra = []
        }
        guard let event = vad.finishUtterance(extraSamples: extra),
              case .utteranceCompleted(let captured, let voiceEndMs) = event else {
            return false
        }
        callbacks.onUtteranceAudioReady(captured, voiceEndMs)
        return true
    }

    private func resetAudioPipelineState() {
        pendingSamples.removeAll(keepingCapacity: true)
        vad.resetAll()
        lastAudioLevelAtMs = 0
    }
}
