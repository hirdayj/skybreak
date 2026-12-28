import AudioToolbox
@preconcurrency import AVFoundation
import CloudglideCore
import CoreAudio
import ScreenCaptureKit

/// Stands between the microphone and the voice detector, and takes out what the Mac plays itself. See `OwnSoundRemover`.
///
/// What the Mac plays comes from ScreenCaptureKit, with the permission the app has already. It is only asked for while the
/// microphone is on and another app plays something. No picture is taken, and the sound stays in memory for a few seconds.
/// Without the permission, or when it doesn't work, the microphone is simply heard as it is.
public final class OwnSoundCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Everything below is only touched here, so the order of the sound is kept.
    private let queue = DispatchQueue(label: "app.skybreak.own-sound", qos: .userInteractive)
    private var remover = OwnSoundRemover()
    private var give: (@Sendable ([Float]) -> Void)?
    private var stream: SCStream?
    private var converter: TapConverter?
    private var watch: Task<Void, Never>?
    private var caught = Caught()
    /// Counts the starts, so that a late answer of an old one does nothing.
    private var number = 0

    private static let wanted = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
    private static var now: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    /// What came of the Mac's own sound since the microphone is on: how much, how loud, and how long after it was played. For the tests.
    public struct Caught: Sendable {
        public var seconds = 0.0, loudest: Float = 0, latest = 0.0
    }
    public var soFar: Caught { queue.sync { caught } }

    /// The microphone is on. Again after it changed.
    public func begin(_ give: @escaping @Sendable ([Float]) -> Void) {
        queue.async { [self] in
            _ = remover.stop()
            self.give = give
            caught = Caught()
            if let stream { startRemoving(stream) }
            guard watch == nil else { return }
            watch = Task.detached(priority: .utility) { [weak self] in await self?.lookWhatPlays() }
        }
    }

    public func end() {
        queue.async { [self] in
            watch?.cancel()
            watch = nil
            give = nil
            _ = remover.stop()
            close()
        }
    }

    public func hears(_ samples: [Float], at time: Double?) {
        let now = Self.now
        queue.async { [self] in
            guard let give else { return }
            let clean = remover.hears(samples, at: time ?? now - Double(samples.count) / 16_000, now: now)
            if !clean.isEmpty { give(clean) }
        }
    }

    /// Four times a second, while the microphone is on. One question to macOS as long as the speakers rest.
    private func lookWhatPlays() async {
        var quietSince: Double?, waitUntil = 0.0, delay = 0.0
        while !Task.isCancelled {
            let now = Self.now
            if Speakers.anotherAppPlays() {
                quietSince = nil
                // Headphones plugged in, or another speaker chosen, in the middle of a song.
                let isNow = Speakers.delay()
                if abs(isNow - delay) > 0.002 {
                    delay = isNow
                    queue.async { [self] in if remover.isOn { remover.start(speakerDelay: isNow) } }
                }
                if now >= waitUntil, CGPreflightScreenCaptureAccess(), !(queue.sync { stream != nil }) {
                    // When it can't, not again at once.
                    if await !open() { waitUntil = now + 10 }
                }
            } else if quietSince == nil {
                quietSince = now
            } else if let since = quietSince, now - since > 3 {
                queue.async { [self] in
                    guard stream != nil else { return }
                    let rest = remover.stop()
                    if !rest.isEmpty { give?(rest) }
                    close()
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func open() async -> Bool {
        let mine: Int? = queue.sync {
            guard give != nil else { return nil }
            number += 1
            return number
        }
        guard let mine, let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), let display = content.displays.first else { return false }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        config.excludesCurrentProcessAudio = false
        // It always comes with a picture. This is the smallest one, and nobody asks for it.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let new = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        do {
            try new.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await new.startCapture()
        } catch { return false }
        let box = StreamBox(stream: new)
        return queue.sync {
            guard mine == number, give != nil, stream == nil else {
                box.stop()
                return true
            }
            stream = box.stream
            startRemoving(box.stream)
            return true
        }
    }

    private func startRemoving(_ stream: SCStream) {
        converter = nil
        remover.start(speakerDelay: Speakers.delay())
    }

    private func close() {
        number += 1
        if let stream { StreamBox(stream: stream).stop() }
        stream = nil
        converter = nil
    }

    // MARK: What the Mac plays. macOS calls this on `queue`.

    public func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, stream === self.stream, remover.isOn, let give, let samples = samples(of: buffer) else { return }
        let began = CMSampleBufferGetPresentationTimeStamp(buffer).seconds, now = Self.now
        caught.seconds += Double(samples.count) / 16_000
        caught.loudest = max(caught.loudest, samples.reduce(0) { max($0, abs($1)) })
        caught.latest = max(caught.latest, now - began)
        remover.plays(samples, at: began)
        let clean = remover.advance(now: now)
        if !clean.isEmpty { give(clean) }
    }

    private func samples(of buffer: CMSampleBuffer) -> [Float]? {
        guard CMSampleBufferIsValid(buffer), let description = CMSampleBufferGetFormatDescription(buffer), let wanted = Self.wanted else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        return try? buffer.withAudioBufferList { list, _ -> [Float]? in
            guard let sound = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return nil }
            if converter == nil { converter = TapConverter(from: format, to: wanted) }
            return converter?.samples(of: sound)
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let box = StreamBox(stream: stream)
        queue.async { [self] in
            guard box.stream === self.stream else { return }
            let rest = remover.stop()
            if !rest.isEmpty { give?(rest) }
            self.stream = nil
            converter = nil
        }
    }

    private struct StreamBox: @unchecked Sendable {
        let stream: SCStream
        func stop() { Task { try? await stream.stopCapture() } }
    }
}

/// What macOS knows about the speakers, or whatever plays the sound now.
public enum Speakers {
    private static var device: AudioObjectID? {
        AudioObject.number(AudioObject.system, kAudioHardwarePropertyDefaultOutputDevice).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    /// Not Skybreak's own short sounds.
    public static func anotherAppPlays() -> Bool {
        guard let device, AudioObject.number(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return AudioObject.objects(AudioObject.system, kAudioHardwarePropertyProcessObjectList).contains { process in
            guard AudioObject.number(process, kAudioProcessPropertyIsRunningOutput) == 1,
                  let pid = AudioObject.number(process, kAudioProcessPropertyPID), pid_t(bitPattern: pid) != own else { return false }
            return AudioObject.text(process, kAudioProcessPropertyBundleID) != "com.apple.replayd"
        }
    }

    /// Seconds from an app to the air. Next to nothing for the Mac's own speakers, a lot over Bluetooth.
    public static func delay() -> Double {
        guard let device, let rate = AudioObject.rate(device) else { return 0 }
        let output = kAudioObjectPropertyScopeOutput
        var frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize].reduce(0.0) { $0 + Double(AudioObject.number(device, $1, scope: output) ?? 0) }
        if let stream = AudioObject.objects(device, kAudioDevicePropertyStreams, scope: output).first { frames += Double(AudioObject.number(stream, kAudioStreamPropertyLatency) ?? 0) }
        return frames / rate
    }
}
