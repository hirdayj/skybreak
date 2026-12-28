import Foundation

/// Notices when nothing comes from the microphone any more. A working one always sends something, also in a silent room.
/// The idea is from Freefall (MIT, see THIRD_PARTY.md).
public struct MicrophoneWatch: Sendable, Equatable {
    public enum Need: Sendable, Equatable { case nothing, tryAgain, giveUp }

    static let quietMs = 2_000.0
    /// Some Bluetooth ones take a few seconds to wake up.
    static let startMs = 3_000.0
    static let giveUpMs = 12_000.0

    private var heardAt: Double
    private var triedAt: Double?

    public init(now: Double) { heardAt = now + Self.startMs - Self.quietMs }

    /// True when it had gone quiet and is back.
    public mutating func heard(now: Double) -> Bool {
        defer { triedAt = nil }
        heardAt = now
        return triedAt != nil
    }

    /// Asked twice a second.
    public mutating func check(now: Double) -> Need {
        guard now - heardAt >= Self.quietMs else { return .nothing }
        if now - heardAt >= Self.giveUpMs { return .giveUp }
        if let triedAt, now - triedAt < 2 * Self.quietMs { return .nothing }
        triedAt = now
        return .tryAgain
    }
}
