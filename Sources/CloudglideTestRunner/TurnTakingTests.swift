import CloudglideCore
import Foundation

func testPatienceWaitsForUnfinishedSpeech() async throws {
    for line in ["Open my calendar and", "Search for", "Reply to Dana and tell them, ", "I want to go to the...", "Open", "Um"] {
        try expect(Patience.normal.extraWaitMs(after: line) >= 1_500, "should wait for the rest of: \(line)")
        try expect(Patience.quick.extraWaitMs(after: line) >= 900, "even quick should wait for: \(line)")
    }
    for line in ["Can you open", "Could you please open the", "I want you to click", "Go to my mail and open", "Okay, can you"] {
        try expect(Patience.normal.extraWaitMs(after: line) >= 1_500, "should wait for the rest of: \(line)")
    }
    // A name can still get "in Chrome" after it.
    try expectEqual(Patience.normal.extraWaitMs(after: "Open Discord."), 250)
    try expectEqual(Patience.quick.extraWaitMs(after: "Open Discord."), 0)
    for line in ["Scroll down", "Yes", "Stop", "Go back", "Turn it on"] {
        try expectEqual(Patience.normal.extraWaitMs(after: line), 0)
    }
    try expectEqual(Patience.normal.extraWaitMs(after: "Open the invoice from the print shop."), 350)
    try expectEqual(Patience.quick.extraWaitMs(after: "Open the invoice from the print shop."), 0)
    try expect(Patience.patient.extraWaitMs(after: "Open the invoice from the print shop.") > 350)
    try expectEqual(Patience.normal.extraWaitMs(after: "  "), 0)
    // Whole, although they end on a word that often has something after it.
    try expectEqual(Patience.normal.extraWaitMs(after: "Click send"), 0)
    for line in ["What is this article about?", "Where is this one from", "Who is this letter for?"] { try expectEqual(Patience.normal.extraWaitMs(after: line), 350, line) }
    try expect(Patience.normal.extraWaitMs(after: "Tell me about") >= 1_500)
}

func testOnlyTheBeginning() async throws {
    for line in ["Can you open", "Can you", "Okay, could you please", "I want you to", "Search for", "Open the", "And then", "Um", "Can you go to"] {
        try expect(TurnTaking.onlyBegins(line), line)
    }
    for line in ["Can you open Discord", "Go back", "Go on", "Yes", "No", "Stop", "Send", "Search", "Okay", "Go ahead", "Scroll down", "Next tab", "Undo", "Open it", "Go up", "Can you go up", "Move up", "Check in", ""] {
        try expect(!TurnTaking.onlyBegins(line), line)
    }
}

/// Made-up speech: a voice-like tone, with room noise under it.
private func sound(voice: Float, noise: Float, frames: Int, from start: Int = 0, seed: inout UInt64, pitch: Float = 155) -> [Float] {
    var out: [Float] = []
    for index in 0..<(frames * SpeechVADEngine.frameSamples) {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let random = Float((seed >> 33) & 0xFFFF) / 32768 - 1
        let t = Float(start * SpeechVADEngine.frameSamples + index) / 16_000
        let angle: Float = 2 * Float.pi * pitch * t
        let low: Float = sin(angle) * 0.5
        let middle: Float = sin(angle * 3) * 0.35
        let high: Float = sin(angle * 6) * 0.15
        out.append((low + middle + high) * voice + random * noise)
    }
    return out
}

private func heard(_ samples: [Float], expectsAnswer: Bool = false) -> (starts: Int, ends: [Int]) {
    var vad = SpeechVADEngine()
    vad.expectsAnswer = expectsAnswer
    var starts = 0
    var ends: [Int] = []
    for frame in 0..<samples.count / SpeechVADEngine.frameSamples {
        let from = frame * SpeechVADEngine.frameSamples
        for event in vad.processFrame(samples[from..<from + SpeechVADEngine.frameSamples], timestampMs: Double(frame) * 10).events {
            if case .speechStarted = event { starts += 1 }
            if case .utteranceCompleted = event { ends.append(frame * 10) }
        }
    }
    return (starts, ends)
}

func testHearsQuietAndShortSpeech() async throws {
    var seed: UInt64 = 0x5EED_CAFE_1234_5678
    func said(_ voice: Float, _ frames: Int, noise: Float = 0.0015) -> [Float] {
        sound(voice: 0, noise: noise, frames: 100, seed: &seed) + sound(voice: voice, noise: noise, frames: frames, from: 100, seed: &seed)
            + sound(voice: 0, noise: noise, frames: 80, seed: &seed)
    }
    // Far from the microphone. The first version needed about twice this.
    try expectEqual(heard(said(0.016, 30)).ends.count, 1, "quiet speech")
    // A short "yes" to an open question.
    try expectEqual(heard(said(0.03, 11), expectsAnswer: true).ends.count, 1, "a short answer")
    try expectEqual(heard(said(0.03, 3), expectsAnswer: true).starts, 0, "a tap is not an answer")

    // One loud syllable, then short soft ones. That is one sentence, not a silence.
    var sentence = sound(voice: 0, noise: 0.0015, frames: 100, seed: &seed) + sound(voice: 0.14, noise: 0.0015, frames: 30, from: 100, seed: &seed)
    for step in 0..<8 {
        sentence += sound(voice: 0.03, noise: 0.0015, frames: 9, from: 130 + step * 14, seed: &seed) + sound(voice: 0, noise: 0.0015, frames: 5, seed: &seed)
    }
    sentence += sound(voice: 0, noise: 0.0015, frames: 80, seed: &seed)
    let whole = heard(sentence)
    try expectEqual(whole.ends.count, 1, "cut in half")
    try expect(whole.ends[0] > 2_350, "ended while still talking, at \(whole.ends[0]) ms")

    // Rooms: hiss, a fan, and a hum that has a pitch. None may start speech, or keep it open.
    for noise: Float in [0.003, 0.012, 0.03] {
        try expectEqual(heard(sound(voice: 0, noise: noise, frames: 800, seed: &seed)).starts, 0, "hiss \(noise)")
        try expectEqual(heard(sound(voice: 0, noise: noise, frames: 800, seed: &seed), expectsAnswer: true).starts, 0, "hiss \(noise) during a question")
    }
    let hum = heard(sound(voice: 0.05, noise: 0.001, frames: 1_500, seed: &seed, pitch: 180))
    try expect(hum.starts <= 1 && hum.ends.allSatisfy { $0 < 4_000 }, "a hum keeps the microphone open: \(hum)")
}

func testSplitSpeechIsJoined() async throws {
    try expectEqual(TurnTaking.join("Open my calendar and.", "Check Saturday."), "Open my calendar and Check Saturday.")
    try expectEqual(TurnTaking.join("Open my calendar.", "And check Saturday"), "Open my calendar and check Saturday")
    try expectEqual(TurnTaking.join("Tell them.", "I am late"), "Tell them I am late")
    try expectEqual(TurnTaking.join("", "Go back"), "Go back")
    try expectEqual(TurnTaking.join("Go back.", ""), "Go back")
}

func testSpeechDuringATask() async throws {
    for line in ["Stop", "Wait.", "Hold on", "Cancel that, please", "Never mind", "Hey Skybreak, stop", "and stop", "And, no, stop.",
                 "Stop stop", "Just stop", "Hold on a second", "Wait a second", "Cancel this", "Don't", "Actually, don't.", "No, don't do that", "No, stop it", "Actually, never mind", "Stop right there"] {
        try expectEqual(TurnTaking.classify(line), .stop)
    }
    for line in ["No, the blue one", "Actually make it Friday", "I meant the second message", "Use the other address instead", "Don't send it yet", "Make it shorter", "In my Chrome tab", "With the blue cover", "Wait, that one", "No, that one"] {
        try expectEqual(TurnTaking.classify(line), .change)
    }
    for line in ["After that check my calendar", "Then open the invoice", "Also download the file", "Open my email", "And then, actually, check Saturday", "Now find the total", "Stop the timer in the other window"] {
        try expectEqual(TurnTaking.classify(line), .next)
    }
    try expect(TurnTaking.corrected("Send it to Dana", with: "No, to Sam").hasPrefix("Send it to Dana\n"))
}

func testFollowUpsStandOnTheirOwn() async throws {
    for (said, wanted) in [
        ("And then also go to my heart study draft.", "go to my heart study draft."), ("After that, scroll down", "scroll down"),
        ("Then open the invoice", "open the invoice"), ("When you\u{2019}re done, go back", "go back"), ("Next tab", "Next tab"),
        ("Android settings", "Android settings"), ("Then", "Then"), ("Open my email", "Open my email")
    ] { try expectEqual(TurnTaking.withoutLead(said), wanted) }
    for line in ["Go on", "Continue.", "Okay, keep going", "Do the rest, please"] { try expect(TurnTaking.goesOn(line), line) }
    for line in ["Go on Wikipedia", "Continue reading the second one", "Go back"] { try expect(!TurnTaking.goesOn(line), line) }
}

func testAskingCanBeTurnedOff() async throws {
    let engineDefault = SafetyPolicy()
    try expect(engineDefault.requireConfirmationForConsequential, "Skybreak must ask unless told otherwise")
    let free = SafetyPolicy(requireConfirmationForConsequential: false)
    let send = DesktopAction(kind: .click, x: 1, y: 1, reason: "Send the message")
    try expect(!free.requireConfirmationForConsequential)
    // Not asking never opens the password apps.
    try expectEqual(free.assess(action: send, targetApp: "Passwords", bundleID: "com.apple.Passwords").tier, .forbidden)
}
