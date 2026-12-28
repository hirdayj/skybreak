import AudioToolbox
@preconcurrency import AVFoundation
import CloudglideCore
import Foundation

/// What opens and closes a microphone. Both can take long, and while another device comes or goes macOS sometimes doesn't answer
/// at all. So nobody but `MicrophoneLine` calls them.
public protocol MicrophoneSource: Sendable {
    /// `device`: its id in `Microphones`. Empty: the one chosen in macOS.
    func open(device: String, sound: @escaping @Sendable ([Float]) -> Void, changed: @escaping @Sendable () -> Void) throws
    func close()
    var isRunning: Bool { get }
}

/// One try at the microphone, on a thread of its own. The island never waits for it, and one that hangs is left behind: the next
/// try is another line. So a sound device that doesn't answer can't stop anything else.
final class MicrophoneLine: Sendable {
    struct TooLong: Error {}

    private let source: any MicrophoneSource
    private let queue = DispatchQueue(label: "app.skybreak.microphone", qos: .userInteractive)

    init(_ source: any MicrophoneSource) { self.source = source }

    /// Throws `TooLong` when nothing came of it in time. It may still open later, and is closed then.
    func open(device: String, within limit: Double, sound: @escaping @Sendable ([Float]) -> Void, changed: @escaping @Sendable () -> Void) async throws {
        try await first(within: limit) { [source, queue] in
            try source.open(device: device, sound: sound, changed: {
                // Looked at once it is open: choosing a microphone can be announced as a change too. After a real one it has stopped by itself.
                queue.async { if device.isEmpty || !source.isRunning { changed() } }
            })
        }
    }

    /// Gives back as soon as it is closed, or after a moment. Two at once are no harm.
    func close(within limit: Double = 1) async { try? await first(within: limit) { [source] in source.close() } }

    /// Without waiting.
    func drop() { queue.async { [source] in source.close() } }

    /// Whatever comes first: the answer, or the end of the time.
    private func first(within limit: Double, _ work: @escaping @Sendable () throws -> Void) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (goOn: CheckedContinuation<Void, any Error>) in
            queue.async {
                let result = Result { try work() }
                if once.isFirst() { goOn.resume(with: result) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit) {
                if once.isFirst() { goOn.resume(throwing: TooLong()) }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func isFirst() -> Bool {
            lock.withLock {
                defer { used = true }
                return !used
            }
        }
    }
}

/// The real one: Apple's audio engine, 16 kHz mono, without what the Mac plays itself. Only ever touched on its line's queue.
final class RealMicrophone: MicrophoneSource, @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private var hasTap = false
    private let ownSound = OwnSoundCapture()

    private static func trouble(_ code: Int, _ words: String) -> NSError {
        NSError(domain: "SkybreakAudio", code: code, userInfo: [NSLocalizedDescriptionKey: words])
    }

    func open(device: String, sound: @escaping @Sendable ([Float]) -> Void, changed: @escaping @Sendable () -> Void) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Before its format is read. When the chosen one isn't connected, the one from macOS is used.
        if !device.isEmpty, var chosen = Microphones.device(device), let unit = input.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &chosen, UInt32(MemoryLayout<AudioObjectID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Self.trouble(1, "No active audio input device") }
        guard let wanted = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SpeechVADEngine.sampleRate, channels: 1, interleaved: false),
              let converter = TapConverter(from: format, to: wanted) else { throw Self.trouble(2, "Failed to configure 16 kHz audio converter") }
        self.engine = engine
        ownSound.begin(sound)
        // No format is asked for. When the microphone changes in between, asking for the old one ends the app.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [ownSound] buffer, when in
            guard buffer.frameLength > 0, let chunk = converter.samples(of: buffer) else { return }
            ownSound.hears(chunk, at: when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : nil)
        }
        hasTap = true
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in changed() }
        engine.prepare()
        do { try engine.start() } catch {
            close()
            throw error
        }
    }

    var isRunning: Bool { engine?.isRunning == true }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let engine {
            if hasTap { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
            engine.reset()
        }
        hasTap = false
        engine = nil
        ownSound.end()
    }
}
