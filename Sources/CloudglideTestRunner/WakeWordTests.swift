import CloudglideCore
import CloudglideUI
import Foundation
import SkybreakPage

var wakeWordTests: [(String, () async throws -> Void)] {
    [
        ("Wake word: it knows when it is called, and when it isn't", testWakeWords),
        ("Wake word: nothing is heard until it is called, then as always", testRestsAndWakes),
        ("Wake word: \u{201C}Sky, stop\u{201D} stops a task while it rests", testStopsWhileResting),
        ("Wake word: Esc and a click let it rest, and off is off", testRestOrOff),
        ("Wake word: \u{201C}Sky\u{201D}, and then never mind", testNeverMind),
        ("A click on the S is the microphone, and two quick ones are the line to type on", testClicksOnTheS),
        ("Wake word: not always listening, it switches itself off when it is quiet", testNoWakeWord)
    ]
}

private func testWakeWords() async throws {
    let word = WakeWord()
    func rest(_ text: String, whole: Bool = true, asleep: Bool = true, _ word: WakeWord = WakeWord()) -> String? { word.rest(of: text, whole: whole, asleep: asleep) }
    for (text, wanted) in [("Sky, open Gmail", "open Gmail"), ("Sky open Gmail.", "open Gmail."), ("Hey Sky scroll down", "scroll down"), ("Skybreak, what do you think?", "what do you think?"),
                           ("Sky break dim it", "dim it"), ("Skybrake open Gmail", "open Gmail"), ("Sky.", ""), ("Hey, Skybreak!", ""), ("Okay, Sky. Go back.", "Go back."), ("Sky stop", "stop"), ("Sky queue up a song", "queue up a song"), ("Skye, close this tab", "close this tab"),
                           ("Sky what's the capital of France", "what's the capital of France"), ("Did you see that? Sky, open my mail.", "open my mail."), ("SKY, YES", "YES")] {
        try expectEqual(rest(text), wanted, text)
    }
    for text in ["Sky news at ten", "Sky sports all day", "Sky high the prices are", "Sky is blue today", "The sky, look at it", "Skyline of New York", "Open Gmail", "Stop", "I told Sky, open it", "", "Skyscrapers are tall. The sky is the limit."] {
        try expectEqual(rest(text), nil, text)
    }
    // Still talking: "Sky" may become "Sky news". Its own name can't.
    try expectEqual(rest("Sky", whole: false), nil)
    try expectEqual(rest("Skybreak", whole: false), "")
    // Awake, only a name that is said to it goes away.
    try expectEqual(rest("Sky, open Gmail", asleep: false), "open Gmail")
    try expectEqual(rest("Skybreak is out now", asleep: false), nil)
    // The owner's own word takes the place of "Sky".
    let own = WakeWord(own: " hey  Jarvis ")
    try expectEqual(own.name, "Jarvis")
    try expectEqual(rest("Hey Jarvis, open Gmail", own), "open Gmail")
    try expectEqual(rest("Jarvis what's the weather", own), "what's the weather")
    try expectEqual(rest("Skybreak, open Gmail", own), "open Gmail")
    try expectEqual(rest("Sky, open Gmail", own), nil)
    try expectEqual(rest("Blue robot, go back", WakeWord(own: "Blue robot")), "go back")
    for short in ["", "  ", "ab", "hey"] { try expectEqual(WakeWord(own: short), word, short) }
}

@MainActor private func resting(_ replies: [String]) async throws -> ShopDesk {
    let desk = try await ShopDesk(replies)
    desk.app.alwaysListens = true
    desk.app.restAfter = 60
    desk.app.toggleVoiceListening()
    try await desk.until("the microphone") { desk.app.isListening }
    desk.app.rest()
    try expect(desk.app.asleep && !desk.app.isListening && !desk.app.live && !desk.app.sharing, "it doesn't rest")
    return desk
}
@MainActor private func end(_ desk: ShopDesk) {
    desk.app.alwaysListens = false
    desk.app.restAfter = WakeWord.usualRest
    desk.fake.end()
    desk.app.stopOrPause()
}

@MainActor private func testRestsAndWakes() async throws {
    let desk = try await resting(["click e2\ndone\n", "click e3\ndone\n"])
    defer { end(desk) }
    for text in ["Pick a nice mug for the kitchen", "Stop", "Sky news at ten", "Yes", "Open the red mug"] {
        desk.app.hearSoFar(text)
        desk.app.hearPause(text)
        desk.app.hear(text)
    }
    try await Task.sleep(for: .milliseconds(200))
    try expect(desk.app.asleep && desk.model.prompts.isEmpty && desk.app.resting && desk.app.lastRequest == nil && desk.app.partialTranscript.isEmpty, "something was done with what others say")
    desk.app.hear("Sky, " + desk.request)
    try expect(desk.app.isListening && desk.app.live && !desk.app.asleep, "it didn't wake")
    try await desk.until("the request") { desk.app.resting && desk.clicks == ["e2"] }
    try expectEqual(desk.app.lastRequest, desk.request, "the name is part of the request")
    // Awake it needs no name.
    desk.app.hear("Open the red mug")
    try await desk.until("the next one") { desk.app.resting && desk.clicks == ["e2", "e3"] }
    desk.app.dismissAnswer()
    let now = MonotonicClock.nowMs()
    try expect(!desk.app.isQuiet(now: now + 50_000), "it rests too early")
    try expect(desk.app.isQuiet(now: now + 61_000), "it never rests")
}

@MainActor private func testStopsWhileResting() async throws {
    let desk = try await resting(["click e2\ndone\n"])
    defer { end(desk) }
    desk.type(desk.request)
    try await desk.until("the task") { desk.model.prompts.count == 1 }
    desk.app.hear("Stop")
    try expect(!desk.app.resting && desk.app.asleep, "somebody else stopped it")
    desk.app.hear("Sky, stop")
    try await desk.until("the stop") { desk.app.resting }
    try expect(desk.app.isListening, "it didn't wake")
    try await Task.sleep(for: .milliseconds(900))
    try expectEqual(desk.clicks, [], "it went on")
}

@MainActor private func testRestOrOff() async throws {
    let desk = try await resting([])
    defer { end(desk) }
    let app = desk.app
    app.toggleVoiceListening()
    try expect(app.isListening && !app.asleep, "a click doesn't wake it")
    // Esc.
    app.stopOrPause()
    try expect(app.asleep && !app.isListening, "Esc switched it off")
    app.toggleVoiceListening()
    app.toggleVoiceListening()
    try expect(app.asleep, "a second click switched it off")
    app.stopOrPause()
    try expect(app.asleep, "Esc while it rests switched it off")
    app.microphoneAway()
    try expect(!app.asleep && !app.isListening && !app.live, "it still listens")
    app.toggleVoiceListening()
    try await desk.until("the microphone") { app.isListening }
    // Locked: nobody is heard, not even for the word.
    app.ownerLeft()
    try expect(!app.asleep && !app.isListening, "it listens at the lock")
    app.toggleVoiceListening()
    try await desk.until("the microphone") { app.isListening }
    app.rest()
    app.alwaysListens = false
    try expect(!app.asleep && !app.isListening, "switched off it still hears")
    app.toggleVoiceListening()
    try await desk.until("the microphone") { app.isListening }
    app.alwaysListens = true
    try expect(app.isListening, "switching it on stopped it")
    app.alwaysListens = false
    try expect(!app.asleep && !app.isListening && !app.live, "the switch leaves the microphone on")
}

@MainActor private func testNeverMind() async throws {
    for words in ["Never mind", "Actually, never mind.", "Oh, you know what, nevermind", "Forget it", "No, cancel that", "Can you open the, actually never mind", "Laat maar", "Olv\u{00ED}dalo"] { try expect(TurnTaking.dropsIt(words), words) }
    for words in ["No", "Wait", "Stop", "Hold on", "Cancel my subscription", "Reply saying actually never mind", "Forget it all happened", "Open the mug", ""] { try expect(!TurnTaking.dropsIt(words), words) }
    let desk = try await resting(["click e2\ndone\n"])
    defer { end(desk) }
    // In one breath, after a pause, and after half a request.
    for said in [["Sky, actually nevermind."], ["Sky", "Actually, never mind"], ["Sky, can you open", "oh, never mind"], ["Sky, can you open the, actually never mind"]] {
        for text in said { desk.app.hear(text) }
        try expect(desk.app.asleep && !desk.app.isListening && !desk.app.live, "it stays awake after \(said)")
        try expect(desk.app.partialTranscript.isEmpty && desk.app.resting, "something is left of \(said)")
    }
    // A task that runs is stopped by it, and then it listens for what they want instead.
    desk.app.hear("Sky, " + desk.request)
    try await desk.until("the task") { desk.model.prompts.count == 1 }
    desk.app.hear("Never mind")
    try await desk.until("the stop") { desk.app.resting }
    try expect(desk.app.isListening, "it rests while they still want something")
    desk.app.hear("Never mind")
    try expect(desk.app.asleep, "the second one doesn't let it rest")
    try expectEqual(desk.clicks, [], "it went on")
}

@MainActor private func testClicksOnTheS() async throws {
    let desk = try await resting(["click e2\ndone\n"])
    defer { end(desk) }
    let app = desk.app
    var now = 1_000.0
    /// `after`: so long after the last one.
    func click(after: Double = 5_000) { now += after; app.clickS(now: now, within: 500) }
    click()
    try expect(app.isListening && !app.isExpanded, "a click doesn't wake it")
    click()
    try expect(app.asleep && !app.isExpanded, "a second click doesn't let it rest")
    // Two quick ones: the line to type on, and the microphone as it was.
    click()
    app.rest()
    click()
    try expect(app.isListening, "it doesn't listen")
    click(after: 200)
    try expect(app.isExpanded && app.asleep, "two quick clicks don't open the line to type on, or leave the microphone on")
    app.collapseComposer()
    click()
    try expect(app.isListening && !app.isExpanded, "the click after that is another one")
    // During a task: only the microphone. What runs goes on.
    app.hear(desk.request)
    try await desk.until("the task") { desk.model.prompts.count == 1 }
    click()
    try expect(app.asleep && !app.isExpanded && !app.resting, "a click during a task opens the line to type on, or stops the task")
    click()
    try expect(app.isListening && !app.isExpanded, "a click during a task doesn't wake it")
    click(after: 200)
    try expect(app.isExpanded && app.asleep, "two quick clicks during a task")
    app.collapseComposer()
    try await desk.until("the task to end") { app.resting }
    try expectEqual(desk.clicks, ["e2"], "the clicks ended the task")
}

@MainActor private func testNoWakeWord() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n"])
    defer { end(desk) }
    desk.app.toggleVoiceListening()
    try await desk.until("the microphone") { desk.app.isListening }
    desk.app.rest()
    try expect(desk.app.isListening && !desk.app.asleep && !desk.app.isQuiet(now: MonotonicClock.nowMs()), "it rests by itself")
    desk.app.hear(desk.request)
    try await desk.until("the request") { desk.app.resting && desk.clicks == ["e2"] }
    desk.app.dismissAnswer()
    let now = MonotonicClock.nowMs()
    try expectEqual(desk.app.restAfter, 300)
    try expect(!desk.app.isQuiet(now: now + 290_000) && desk.app.isQuiet(now: now + 301_000), "not after five minutes")
    desk.app.restAfter = 0
    try expect(!desk.app.isQuiet(now: now + 9_000_000), "never isn't never")
    desk.app.stopOrPause()
    try expect(!desk.app.isListening && !desk.app.asleep && !desk.app.live, "Esc left the microphone on")
    // For real, with one second.
    desk.app.toggleVoiceListening()
    try await desk.until("the microphone") { desk.app.isListening }
    desk.app.restAfter = 1
    try await desk.until("off by itself") { !desk.app.isListening && !desk.app.asleep && !desk.app.live }
}
