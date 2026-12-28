import CloudglideCore
import CoreAudio
import Foundation

/// A microphone the owner can choose. `id` stays the same when it is unplugged and comes back.
public struct Microphone: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}

public enum Microphones {
    /// Where the choice is kept. Empty: the one chosen in macOS.
    public static let key = "microphone"

    public static func all() -> [Microphone] {
        AudioObject.objects(AudioObject.system, kAudioHardwarePropertyDevices).filter(hears).compactMap { device in
            guard let id = AudioObject.text(device, kAudioDevicePropertyDeviceUID), let name = AudioObject.text(device, kAudioObjectPropertyName),
                  // macOS makes these for itself.
                  !id.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            return Microphone(id: id, name: name)
        }
    }

    /// Nil when it isn't connected.
    static func device(_ id: String) -> AudioObjectID? {
        AudioObject.objects(AudioObject.system, kAudioHardwarePropertyDevices).first { AudioObject.text($0, kAudioDevicePropertyDeviceUID) == id && hears($0) }
    }

    private static func hears(_ device: AudioObjectID) -> Bool {
        !AudioObject.objects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
    }
}

/// Whether another app is listening too: a call, most of the time. macOS says which process records, not what.
public enum MicrophoneUse {
    /// Apple's own background services listen for "Siri" and the like. These of theirs are calls and recordings.
    private static let ofApple = ["com.apple.FaceTime", "com.apple.avconferenced", "com.apple.QuickTimePlayerX", "com.apple.VoiceMemos", "com.apple.Safari", "com.apple.WebKit"]

    public static func byAnotherApp() -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        return AudioObject.objects(AudioObject.system, kAudioHardwarePropertyProcessObjectList).contains { process in
            guard AudioObject.number(process, kAudioProcessPropertyIsRunningInput) == 1,
                  let pid = AudioObject.number(process, kAudioProcessPropertyPID), pid_t(bitPattern: pid) != own else { return false }
            let name = AudioObject.text(process, kAudioProcessPropertyBundleID) ?? ""
            return !name.hasPrefix("com.apple.") || ofApple.contains { name.hasPrefix($0) }
        }
    }
}

/// Core Audio's way of asking, in three small pieces. What a Mac doesn't know comes back empty.
enum AudioObject {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objects(_ object: AudioObjectID, _ what: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var place = address(what, scope)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(object, &place), AudioObjectGetPropertyDataSize(object, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
        var all = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &all) == noErr else { return [] }
        return Array(all.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func number(_ object: AudioObjectID, _ what: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var place = address(what, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(object, &place), AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func rate(_ device: AudioObjectID) -> Double? {
        var place = address(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &place, 0, nil, &size, &value) == noErr, value > 0 else { return nil }
        return value
    }

    static func text(_ object: AudioObjectID, _ what: AudioObjectPropertySelector) -> String? {
        var place = address(what, kAudioObjectPropertyScopeGlobal)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectHasProperty(object, &place), AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr else { return nil }
        return value.map { $0.takeRetainedValue() as String }
    }
}
