import CloudglideCore
import Foundation
import SkybreakPage

/// "Always listening" and the wake word. After a quiet while it rests: the microphone stays on, the voice model on this Mac reads each sentence, and all of
/// it is thrown away unless it begins with the word. Nothing is shown, kept, looked at or sent then, and the screen isn't shared.
///
/// While it rests `isListening` and `live` are false, so everything else treats it as switched off. What switches the microphone off
/// otherwise (Esc, a click, "go to sleep") lets it rest instead. `microphoneAway` is for when it really has to be off.
extension CloudglideViewModel {
    /// Whether there is anything to wake it with.
    public var wakes: Bool { alwaysListens }
    public var wakeWord: WakeWord { WakeWord(own: ownWakeWord) }

    /// The one way words get in. While it rests there are none, until the wake word. `whole`: a pause came after them.
    /// What comes back is without the word, so a request with it takes exactly as long as one without.
    func called(_ text: String, whole: Bool, sentence: Int) -> String {
        guard wakes, !text.isEmpty else { return text }
        let rests = asleep && sentence != hearing.lastAwake
        guard let rest = wakeWord.rest(of: text, whole: whole, asleep: rests) else { return rests ? "" : text }
        hearing.calledAt = MonotonicClock.nowMs()
        if rests { wake() }
        return rest
    }

    /// They said its name, so it was meant.
    var wasCalled: Bool { hearing.calledAt.map { MonotonicClock.nowMs() - $0 < 8_000 } ?? false }

    /// By the word, a click or the voice key.
    func wake() {
        guard asleep else { return }
        asleep = false
        hearing.restedAt = nil
        live = true
        isListening = true
        hearing.keyUp = false
        if remembersVision && permissions.screenRecording && permissions.accessibility && signingIn == nil { sharing = true }
        SoundFeedback.shared.playVoiceStart()
        if !working, pendingConfirmation == nil { state = .listening(partialTranscript: "") }
        startLiveVision()
        restWhenQuiet()
        // In the middle of a sentence: what is done at its first sound.
        guard hearingSpeech || decodeTask != nil else { return }
        beginSpeculation()
        lookAround()
        if hearingSpeech, working { holdWhileTalking() }
    }

    /// The microphone stays on. What runs goes on.
    package func rest() {
        guard wakes, isListening else { return }
        isListening = false
        live = false
        fallAsleep()
        if !working {
            sharing = false
            stopLiveVision()
        }
        if case .listening = state { state = .idle }
    }

    func fallAsleep() {
        endWriting(now: true)
        asleep = true
        hearing.lastAwake = nil
        hearing.calledAt = nil
        hearing.quietJob?.cancel()
        hasAudio = false
        audioLevel = 0
    }

    /// It went to rest by itself, and the owner didn't notice: they talk, and nothing comes. Said once, and only soon after, because later it is somebody else.
    /// `samples`: how long they spoke. Nothing of what was said is used for it.
    func saysThatItRests(after samples: Int) {
        guard samples > 16_000, let since = hearing.restedAt else { return }
        hearing.restedAt = nil
        guard MonotonicClock.nowMs() - since < 600_000 else { return }
        showAmbientToast("I was resting. Say \u{201C}\(wakeWord.name)\u{201D} first.")
    }

    /// Counts from the last request that was one. A TV doesn't keep it awake: what wasn't meant for it is forgotten.
    func restWhenQuiet() {
        hearing.quietJob?.cancel()
        guard restAfter > 0 else { return }
        hearing.wokeAt = MonotonicClock.nowMs()
        hearing.quietJob = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, isListening, restAfter > 0 else { return }
                guard isQuiet(now: MonotonicClock.nowMs()) else { continue }
                guard wakes else { return micOff() }
                rest()
                hearing.restedAt = MonotonicClock.nowMs()
                return
            }
        }
    }

    package func isQuiet(now: Double) -> Bool {
        guard restAfter > 0, resting, decodeTask == nil, pendingConfirmation == nil, !needsConsent, !isExpanded, island.answer == nil, hearing.keyDown == nil else { return false }
        let quiet = now - max(hearing.wokeAt, conversation.lastAt ?? 0) - Double(restAfter) * 1_000
        // Not in the middle of a sentence. Voices that never stop aren't one.
        return quiet >= (hearingSpeech ? 20_000 : 0)
    }

    /// Really off, also for the word: the Mac is locked, the microphone broke, or the owner wants it off.
    public func microphoneAway() {
        hearing.noMic = true
        micOff()
    }

    /// At the start, after the lock, and when the setup says "say Sky". Without a word: it never asks for anything here.
    func restFromStart() {
        guard wakes, hasCompletedOnboarding || (showingWelcome && setupPage == .tryIt && setupIsReady), !asleep, !live, !isListening, !microphoneStarting, permissions.microphone == "authorized",
              web.practice != nil || activeVoiceModel.isInstalled else { return }
        guard !ownerAway() else { listensWhenBack = true; return }
        beginMic(asleep: true)
    }

    /// The switch in the setup, in Settings and in the menu. Off is really off.
    func alwaysChanged() {
        if wakes { restFromStart() } else if asleep || isListening || microphoneStarting { microphoneAway() }
    }
}
