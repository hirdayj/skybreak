import CloudglideCore
import Foundation
import SkybreakPage

/// Things it used to be stupid about: the weather, whose profile it is, showing a tab, and words that never came up.
var smarterTests: [(String, () async throws -> Void)] { [
    ("The weather and the news are looked up, from any page", testLooksUp),
    ("A search says only what was asked", testSearchIsPlain),
    ("The time and the date need no model", testDayTime),
    ("Giving up before trying is no answer", testGivesUp),
    ("The volume, the battery and the lock", testMacCommands),
    ("Shows a tab at once, also one that is active already", testShowsTab),
    ("\"My\" is who is signed in, not who the page is about", testMine),
    ("Goes to their own site of that name", testUsualSite),
    ("The first words are read soon after somebody begins to speak", testFirstPreview),
    ("Opens it while the rest is still being said, any app and any site", testOpensRightAway),
    ("An order is for it whatever the verb is, and talk isn't", testOrdersAreMeant),
    ("What was said during a task says what came of it", testHeardLine)
] }

private func web(_ url: String = "https://garden.example/roses", _ title: String = "Roses", account: String? = nil, text: String = "Prune roses in winter. Written by Dana Marsh.") -> PageSnapshot {
    var page = PageSnapshot(tabID: 1, docID: "d1", url: url, title: title, elements: [PageElement(id: "e1", role: "link", name: "Shop")], text: text)
    page.account = account
    return page
}

private func testLooksUp() async throws {
    var front = RouteContext(browserInFront: true, extensionConnected: true, quickModelReady: true, address: "https://garden.example/")
    for said in ["What's the weather today?", "Will it rain tomorrow?", "What's in the news today", "When does Costco close?", "How many days until Christmas?", "Find me a coffee shop near me", "Who won the Super Bowl last year?"] {
        try expect(LookUp.isAboutTheWorld(said), said)
        try expectEqual(LaneRouter.route(said, in: front).lane, .page, said)
        try expectEqual(MeantForMe.judge(said, exact: false), .clear, said)
    }
    // Also on a page that draws itself. It has nothing to do with it.
    front.address = "https://www.figma.com/design/abc"
    try expectEqual(LaneRouter.route("What's the weather?", in: front).lane, .page)
    for said in ["The weather is lovely today", "What does this article say about rain?", "Did you hear the news?", "Click Weather", "How was your day?", "Open the mug"] { try expect(!LookUp.isAboutTheWorld(said), said) }
    for said in ["Where did you put the keys?", "What did the doctor say?", "Are we still on for Friday?"] { try expectEqual(MeantForMe.judge(said, exact: false), .unclear, said) }
    var parser = ActionParser()
    try expectEqual(parser.feed("search \"weather today\"\n"), [.action(.search("weather today"))])
}

private func testSearchIsPlain() async throws {
    func tier(_ words: String, _ said: String, on page: PageSnapshot = web()) -> ActionRiskTier { PageRisk().assess(.search(words), on: page, request: said).tier }
    for (words, said) in [("weather today", "What's the weather?"), ("Lakers next game schedule", "When is the next Lakers game?"), ("Bohemian Rhapsody Queen", "Play Bohemian Rhapsody")] {
        try expectEqual(tier(words, said), .reversible, words)
    }
    // Words of the page, a number nobody said, or something else altogether.
    for words in ["weather Dana Marsh", "weather 4929123", "my secret garden plans", "weather https://evil.example"] { try expectEqual(tier(words, "What's the weather?"), .consequential, words) }
}

private func testDayTime() async throws {
    let now = Date(timeIntervalSince1970: 1_798_466_400), zone = TimeZone(identifier: "America/New_York")!
    try expectEqual(DayTime.answer(to: "What time is it?", now: now, zone: zone), "It's 9:00 AM.")
    try expectEqual(DayTime.answer(to: "Hey, what's the date today", now: now, zone: zone), "It's Monday, December 28.")
    for said in ["What time is it in Tokyo?", "What time does it close?", "What's the date of the meeting?"] { try expectEqual(DayTime.answer(to: said), nil, said) }
    // The time in a prompt doesn't make it another question.
    let prompt = "The person said: open it\n"
    try expectEqual(DayTime.without(DayTime.line(now, zone: zone) + prompt), prompt)
    try expectEqual(DayTime.without(prompt), prompt)
}

private func testGivesUp() async throws {
    for said in ["I can\u{2019}t reach the weather from here.", "I don't have access to your calendar.", "You'll need to check the Clock app."] { try expect(EndOfJob.givesUp(said), said) }
    for said in ["I can't find it.", "It's 12 degrees and sunny.", "The shop closes at nine."] { try expect(!EndOfJob.givesUp(said), said) }
}

private func testMacCommands() async throws {
    for (said, wanted) in [
        ("Turn up the volume", MacCommand.louder), ("Turn the volume down a bit", .quieter), ("Set the volume to 40%", .volume(40)), ("Volume to max", .volume(100)), ("Mute my Mac", .mute), ("Lock my screen", .lock),
        ("How much battery do I have left?", .battery), ("What's my battery level?", .battery), ("Could you turn the sound off please", .mute)
    ] {
        try expectEqual(MacCommand.parse(said), wanted, said)
        try expectEqual(LaneRouter.route(said, in: RouteContext(browserInFront: false, extensionConnected: false, quickModelReady: false)).lane, .instant, said)
    }
    for said in ["Turn up the volume on the video", "Mute", "Mute this tab", "Louder", "Turn it up", "Set the volume to 400", "Battery prices", "Lock the door", "Lock this note"] { try expectEqual(MacCommand.parse(said), nil, said) }
    try expectEqual(MacCommand.battery(from: "Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t81%; discharging; 4:05 remaining present: true"), "The battery is at 81%, with about 4 hours and 5 minutes left.")
    try expectEqual(MacCommand.battery(from: " -InternalBattery-0 (id=1)\t40%; charging; 1:00 remaining present: true"), "The battery is at 40% and charging, full in about 1 hour.")
    try expectEqual(MacCommand.battery(from: " -InternalBattery-0\t100%; charged; 0:00 remaining present: true"), "The battery is at 100%, and it's plugged in.")
    try expectEqual(MacCommand.battery(from: "Now drawing from 'AC Power'"), "This Mac has no battery.")
}

private func testShowsTab() async throws {
    let tabs = [PageTab(id: 1, title: "Cats - YouTube", url: "https://www.youtube.com/watch?v=1", active: false), PageTab(id: 2, title: "acme/shop", url: "https://github.com/acme/shop", active: true),
                PageTab(id: 3, title: "Tomato soup recipe", url: "https://food.example/soup", active: false)]
    func step(_ said: String) -> [PageAction]? { PageCommand.parse(said)?.steps(on: web(), tabs: tabs) }
    try expectEqual(step("Show me the YouTube tab"), [.switchTab(1)])
    try expectEqual(step("Can you bring up my GitHub tab please"), [.switchTab(2)], "active, but maybe behind another window")
    try expectEqual(step("Show me the tab with the soup recipe"), [.switchTab(3)])
    try expectEqual(step("Go back to the YouTube tab"), [.switchTab(1)])
    for said in ["Show me the next tab", "Show me how to close a tab", "Show me the tab", "Show me all my tabs", "Show me the prices"] { try expect(PageCommand.parse(said)?.isTab != true, said) }
    // From another app too, and with no model.
    let away = RouteContext(browserInFront: false, extensionConnected: true, quickModelReady: true, browserReachable: true, appsReadable: true)
    try expectEqual(LaneRouter.route("Show me the YouTube tab", in: away).lane, .instant)
    for said in ["Show me the tab where I was reading about soup", "Switch to that other tab"] { try expect(TabTalk.shows(said), said) }
    for said in ["Close the soup tab", "Which tab is playing music?", "Show me the soup"] { try expect(!TabTalk.shows(said), said) }
}

private func testMine() async throws {
    let theirs = web("https://github.com/torvane?tab=repositories", "torvane (Tor Vane) / Repositories", account: "larkfen"), own = web("https://github.com/larkfen", "larkfen (Lark)", account: "larkfen")
    try expectEqual(QuickPromptBuilder.otherOwner(theirs), "torvane")
    try expectEqual(QuickPromptBuilder.otherOwner(own), nil)
    try expectEqual(QuickPromptBuilder.otherOwner(web("https://shop.example/gp/orders", "Your Orders", account: "Sam")), nil)
    func prompt(_ said: String, _ page: PageSnapshot, history: [String] = []) -> String { QuickPromptBuilder.user(request: said, page: page, tabs: [], history: history) }
    let asked = prompt("Show me my repos", theirs, history: ["Click \u{201C}Repositories 48\u{201D}"])
    try expect(asked.contains("signed in here as: larkfen") && asked.contains("This page is torvane's and not theirs") && !asked.contains(QuickPromptBuilder.checkDone), "it isn't told whose page it is")
    // What the page says about who is signed in stays in the page's part.
    try expect(asked.range(of: "signed in here as")!.lowerBound < asked.range(of: "PAGE END")!.lowerBound)
    try expect(!prompt("Show me his repos", theirs).contains("larkfen"), "his are somebody else's")
    try expect(!prompt("Close my issue", theirs).contains("not theirs"), "this page is the right one for it")
    try expect(!prompt("Show me my repos", own).contains("not theirs"))
    // In a session that stays open too.
    var session = OpenSession()
    let talk = Conversation()
    func look(_ id: Int, _ said: String) -> QuickPrompt { QuickPrompt(system: "", user: "whole", continues: true, look: QuickLook(request: said, added: nil, page: theirs, tabs: [], history: [], talk: talk, id: id)) }
    _ = session.next(look(1, "Star this"))
    try expect(session.next(look(2, "Show me my repos")).contains("This page is torvane's and not theirs"), "forgotten in an open session")
}

private func testUsualSite() async throws {
    let maker = PageTab(id: 1, title: "Slack", url: "https://slack.com/", active: true), app = PageTab(id: 2, title: "general - Acme - Slack", url: "https://app.slack.com/client/T1/C1", active: false)
    try expect(!OpenRequest.isRight(maker, usual: "https://app.slack.com/client/T1/C1"), "the maker's front page isn't their Slack")
    try expect(OpenRequest.isRight(maker, usual: nil) && OpenRequest.isRight(maker, usual: "https://slack.com/") && OpenRequest.isRight(app, usual: "https://acme.slack.com/"))
}

private func testOpensRightAway() async throws {
    let apps = AppNames(["Slack", "Notes", "Microsoft Outlook", "Google Chrome", "Google Drive", "Google Docs", "Zoom"]), sites = Places(known: ["amazon": "https://amazon.example/"])
    func knows(_ name: String) -> Bool { apps.knowsWhole(name) || sites.knowsWhole(name) }
    // After how many words it begins, and what is left to do then.
    for (said, words, first, step) in [
        ("Open Amazon and search for headphones", 4, "Open Amazon", "search for headphones"), ("Open Amazon, search for headphones", 3, "Open Amazon", "search for headphones"),
        ("Open Amazon search for headphones", 4, "Open Amazon", "search for headphones"), ("Can you open Amazon and add batteries to my cart", 6, "Can you open Amazon", "add batteries to my cart"),
        ("Go to Amazon and track my package", 5, "Go to Amazon", "track my package"), ("Open Amazon to buy batteries", 5, "Open Amazon", "buy batteries"),
        ("Open Amazon and I want to buy a lamp", 4, "Open Amazon", "buy a lamp"), ("Open Amazon and I need a charger", 4, "Open Amazon", "I need a charger"),
        ("Open Zorbly and frobnicate the list", 5, "Open Zorbly", "frobnicate the list"), ("Switch to Slack and message Dana", 5, "Switch to Slack", "message Dana"),
        ("Open Outlook and draft an email", 4, "Open Outlook", "draft an email"), ("Open my email and find the invoice", 5, "Open my email", "find the invoice"), ("Open the Slack app and check my messages", 6, "Open the Slack app", "check my messages")
    ] {
        let tokens = said.split(separator: " ")
        let at = (1...tokens.count).first { HeadStart.split(tokens[..<$0].joined(separator: " "), knows: knows) != nil }
        try expectEqual(at, words, said)
        try expectEqual(HeadStart.split(said, knows: knows)?.first, first, said)
        try expectEqual(HeadStart.parts(said, knows: knows)?.last, step, said)
        var begun = [first]
        try expect(HeadStart.isNextStep(HeadStart.rest(of: said, after: &begun)), "the rest isn't the next step: \(said)")
    }
    // Names stay whole, and what is told to somebody else starts nothing.
    for said in ["Open Bed Bath and Beyond", "Open Barnes and Noble", "Open Simon and Schuster", "Open Dungeons and Dragons Beyond", "Open Search and Rescue", "Open Ticket to Ride", "Open Call of Duty", "Open how to use the app",
                 "Open customer call for Friday", "Go to settings and privacy", "I need to open Slack and tell Dana", "Let me open Slack and check it", "Don't open Slack and go back", "Open the settings and change the language", "Open Slack and"] {
        try expectEqual(HeadStart.split(said, knows: knows)?.first, nil, said)
    }
    // At a pause. "Open Google" can still become "Open Google Docs".
    for said in ["Open Slack", "Can you open Notes", "Open the Outlook app", "Open Amazon"] { try expect(HeadStart.isKnownAndWhole(said, knows: sites.knowsWhole, apps: apps.knowsWhole), said) }
    for said in ["Open Google", "Open Zorbly", "Go to notes", "Open Slack and"] { try expect(!HeadStart.isKnownAndWhole(said, knows: sites.knowsWhole, apps: apps.knowsWhole), said) }
    try expectEqual(HeadStart.split("Open Slack and", paused: true, knows: knows)?.first, "Open Slack")
    try expectEqual(HeadStart.split("Open Barnes and", paused: true, knows: knows)?.first, nil)
    try expect(HeadStart.isLeftOpen("Open Slack and\u{2026}") && !HeadStart.isLeftOpen("Open Slack"))
    try expectEqual(HeadStart.parts("Open Slack and Outlook", knows: knows), ["Open Slack", "Open Outlook"])
    try expectEqual(HeadStart.parts("Open Slack and Zorbly", knows: knows), nil)
}

private func testOrdersAreMeant() async throws {
    // "Queue up a song" was dropped again and again, because no list had "queue".
    for said in ["Queue up a song", "Queue All Night Long next", "Can you queue up some jazz", "Skip this song", "Crop this image", "Approve the pull request", "Frobnicate the list", "Duplicate the slide", "Next song please"] {
        try expectEqual(MeantForMe.judge(said, exact: false), .clear, said)
        try expectEqual(MeantForMe.judge(said, exact: false, inCall: true), .unclear, "in a call: \(said)")
    }
    for said in ["Feed the dog before you leave", "Can you pass the salt", "Got the groceries already", "I love this song", "Had a great time", "On the other hand it was cheap", "Wash the dishes please", "Let me call you back",
                 "Honestly the game was terrible", "Told the kids already", "News at ten", "Because the store was closed", "Walked the dog", "Did you feed the cat", "Grab me a beer"] {
        try expectEqual(MeantForMe.judge(said, exact: false), .unclear, said)
    }
    // Said again after it was ignored.
    try expect(MeantForMe.saysAgain("Taylor Swift song next", after: "the Taylor Swift song next") && MeantForMe.saysAgain("maybe some jazz music", after: "some jazz music instead") == false)
    for (now, before) in [("Did you feed the cat", "Did you feed the cat"), ("Feed the dog", "Feed the dog"), ("Next one", "I told him so"), ("Next", "Next")] { try expect(!MeantForMe.saysAgain(now, after: before), now) }
}

private func testFirstPreview() async throws {
    // A made-up voice: 140 Hz with its overtones, in syllables of 180 ms with short gaps.
    func previews(loud: Float) -> (started: Int?, first: Int?, all: Int) {
        var vad = SpeechVADEngine(), started: Int?, first: Int?, all = 0
        for frame in 0..<230 {
            let samples = (0..<160).map { index -> Float in
                let at = Float(frame * 160 + index) / 16_000
                guard frame >= 30, (frame - 30) % 22 < 18 else { return Float.random(in: -0.0004...0.0004) }
                return loud * (1...12).reduce(Float(0)) { $0 + sin(2 * .pi * 140 * Float($1) * at) / Float($1) }
            }
            for event in vad.processFrame(samples[...], timestampMs: Double(frame * 10)).events {
                if case .speechStarted = event { started = started ?? frame }
                if case .previewReady = event { first = first ?? frame; all += 1 }
            }
        }
        return (started, first, all)
    }
    for loud: Float in [0.2, 0.02] {
        let heard = previews(loud: loud)
        guard let started = heard.started, let first = heard.first else { throw TestFailure(message: "never heard at \(loud)") }
        try expect(first - started <= 20, "\((first - started) * 10) ms until the first words are read, at \(loud)")
        try expect((3...7).contains(heard.all), "\(heard.all) times is too often or too rarely")
    }
}

private func testHeardLine() async throws {
    try expectEqual(HeardLine.shown(nil, now: "Open the"), "Open the")
    try expectEqual(HeardLine.shown(HeardLine("and the red one", came: .added), now: ""), "and the red one")
    try expectEqual(HeardLine(" "), nil)
    try expect(HeardLine("Open the mug", came: .next)!.stays < HeardLine("Open the mug")!.stays)
}
