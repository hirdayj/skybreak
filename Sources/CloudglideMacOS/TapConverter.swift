import AVFoundation

/// Turns what the microphone gives into 16 kHz mono, also when the microphone changes underneath.
/// Only the audio thread of one engine uses it after it is made, one buffer at a time.
public final class TapConverter: @unchecked Sendable {
    private var from: AVAudioFormat
    private let to: AVAudioFormat
    private var converter: AVAudioConverter
    /// Set when only the first channel can be used.
    private var mono: AVAudioFormat?

    public init?(from: AVAudioFormat, to: AVAudioFormat) {
        guard let (converter, mono) = Self.make(from, to) else { return nil }
        (self.from, self.to, self.converter, self.mono) = (from, to, converter, mono)
    }

    private static func make(_ from: AVAudioFormat, _ to: AVAudioFormat) -> (AVAudioConverter, AVAudioFormat?)? {
        if let direct = AVAudioConverter(from: from, to: to) { return (direct, nil) }
        guard from.channelCount > 1, from.commonFormat == .pcmFormatFloat32, !from.isInterleaved,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: to) else { return nil }
        return (converter, mono)
    }

    public func samples(of buffer: AVAudioPCMBuffer) -> [Float]? {
        if buffer.format != from {
            guard let (converter, mono) = Self.make(buffer.format, to) else { return nil }
            (from, self.converter, self.mono) = (buffer.format, converter, mono)
        }
        var input = buffer
        if let mono {
            guard let source = buffer.floatChannelData?[0], let first = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
                  let target = first.floatChannelData?[0] else { return nil }
            first.frameLength = buffer.frameLength
            target.update(from: source, count: Int(buffer.frameLength))
            input = first
        }
        let frames = AVAudioFrameCount(max(1, Int(ceil(Double(input.frameLength) * to.sampleRate / input.format.sampleRate)) + 32))
        guard let converted = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: frames) else { return nil }
        var error: NSError?
        var supplied = false
        let ready = input
        let status = converter.convert(to: converted, error: &error) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return ready
        }
        guard status != .error, error == nil else {
            converter.reset()
            return nil
        }
        guard converted.frameLength > 0, let channel = converted.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
    }
}
