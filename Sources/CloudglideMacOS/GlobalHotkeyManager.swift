import AppKit
import Carbon
import CloudglideCore

/// Carbon delivers shortcuts on the app event loop even without Input Monitoring.
@MainActor
public final class GlobalHotkeyManager {
    private var voice: EventHotKeyRef?
    private var fallback: EventHotKeyRef?
    private var composer: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var retry: Task<Void, Never>?
    private var triggerVoice: (() -> Void)?
    private var triggerComposer: (() -> Void)?
    /// The voice key was let go. Only then it is known whether it was a short press or held to talk.
    private var releaseVoice: (() -> Void)?
    private var lastPress: TimeInterval = 0
    public private(set) var voiceStatus: OSStatus = -1
    public private(set) var composerStatus: OSStatus = -1
    public var onChange: ((String?, Bool) -> Void)?
    /// The keys that work now.
    public var shortcut: String? { voice != nil ? talkKey.shown : fallback != nil ? Shortcut.otherTalk.shown : nil }
    private var talkKey = Shortcut.talk, typeKey = Shortcut.type
    /// While new keys are being chosen, the old ones do nothing.
    public var paused = false {
        didSet {
            guard paused != oldValue, handler != nil else { return }
            release()
            if !paused { registerMissing(); keepTrying() }
        }
    }

    public init() {}

    @discardableResult
    public func registerHotkeys(onVoiceTrigger: @escaping () -> Void, onVoiceRelease: @escaping () -> Void = {}, onComposerTrigger: @escaping () -> Void) -> Bool {
        unregister()
        triggerVoice = onVoiceTrigger
        triggerComposer = onComposerTrigger
        releaseVoice = onVoiceRelease
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == 0x43474C44 else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(context).takeUnretainedValue()
            let id = key.id
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            MainActor.assumeIsolated {
                if released {
                    if id != 2 { manager.releaseVoice?() }
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - manager.lastPress > 0.18 else { return }
                manager.lastPress = now
                if id == 2 { manager.triggerComposer?() } else { manager.triggerVoice?() }
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else {
            voiceStatus = status
            composerStatus = status
            onChange?(nil, false)
            return false
        }
        registerMissing()
        keepTrying()
        return voice != nil && composer != nil
    }

    /// Other keys from now on.
    public func use(talk: Shortcut, type: Shortcut) {
        guard talk != talkKey || type != typeKey else { return }
        (talkKey, typeKey) = (talk, type)
        guard handler != nil, !paused else { return }
        release()
        registerMissing()
        keepTrying()
    }

    /// Another app may give them back.
    private func keepTrying() {
        retry?.cancel()
        retry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let self, self.voice == nil || self.composer == nil else { return }
                self.registerMissing()
            }
        }
    }

    private func registerMissing() {
        func bind(_ id: UInt32, _ keys: Shortcut, _ result: inout EventHotKeyRef?) -> OSStatus {
            RegisterEventHotKey(UInt32(keys.key), keys.modifiers, EventHotKeyID(signature: 0x43474C44, id: id),
                                GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &result)
        }
        if voice == nil {
            voiceStatus = bind(1, talkKey, &voice)
            if voice != nil, let ref = fallback { UnregisterEventHotKey(ref); fallback = nil }
            // Only for the usual keys. Whoever chose others wants those.
            if voice == nil && fallback == nil && talkKey == .talk && typeKey != .otherTalk { _ = bind(3, .otherTalk, &fallback) }
        }
        if composer == nil { composerStatus = bind(2, typeKey, &composer) }
        onChange?(shortcut, composer != nil)
    }

    public func unregister() {
        release()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func release() {
        retry?.cancel()
        for ref in [voice, fallback, composer].compactMap({ $0 }) { UnregisterEventHotKey(ref) }
        voice = nil
        fallback = nil
        composer = nil
    }
}
