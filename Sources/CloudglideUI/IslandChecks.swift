import AppKit
import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import SkybreakPage
import SwiftUI

/// What the tests ask of the island. Here, because the island's own types stay inside this module.
@MainActor public enum IslandChecks {
    struct Wrong: Error, LocalizedError {
        let what: String
        var errorDescription: String? { what }
    }

    private static func expect(_ fine: Bool, _ what: String) throws { if !fine { throw Wrong(what: what) } }

    public static func drawings() async throws {
        try expect(try FilmRenderer() != nil, "this Mac has no Metal")
        guard let drift = try DriftRenderer(), let picture = drift.picture(of: DriftSwarm(), across: 66, down: 48, dark: false), let bytes = picture.bitmapData else {
            throw Wrong(what: "the dust can't be drawn")
        }
        // It is worked out 30 to 60 times a second, next to everything else the app does.
        var swarm = DriftSwarm(), specks = [DriftSwarm.Speck](repeating: DriftSwarm.Speck(), count: DriftSwarm.count)
        let start = CACurrentMediaTime()
        for _ in 0..<300 {
            swarm.step(ms: 8.3, hearing: 0, working: 1, level: 0)
            swarm.write(to: &specks, across: 146, down: 48)
        }
        let each = (CACurrentMediaTime() - start) / 300 * 1_000
        print("Real cost of the drift: \(String(format: "%.3f", each)) ms a picture")
        try expect(each < 2, "the drift takes \(each) ms a picture")
        // Something is drawn near the island, and nothing in the corner.
        func painted(_ x: Range<Int>, _ y: Range<Int>) -> Int { y.reduce(0) { sum, y in sum + x.filter { bytes[y * picture.bytesPerRow + $0 * 4] < 200 }.count } }
        try expect(painted(540..<820, 330..<530) > 500, "there is no dust around the island")
        try expect(painted(0..<200, 0..<200) == 0, "there is dust in the corner")
    }

    public static func everyMoment(_ vm: CloudglideViewModel) async throws {
        func now(_ kind: IslandShape.Kind, _ when: String) throws -> IslandShape {
            let shape = IslandShape(vm)
            try expect(shape.kind == kind, "\(when): \(shape.kind), not \(kind)")
            return shape
        }
        _ = try now(.rest, "nothing happens")
        vm.hovered = true
        _ = try now(.hover, "the pointer is on it")
        vm.hovered = false
        vm.isListening = true
        let listening = try now(.listening, "listening")
        vm.hovered = true
        try expect(try now(.hover, "the pointer is on it while it listens").width > listening.width, "there is no room for the buttons")
        vm.hovered = false
        vm.island.asks("reply to the print shop")
        vm.state = .thinking(label: "Understanding")
        try expect(!(try now(.working, "it begins").isCard) && vm.islandLabel == "Reply to the print shop", "before the first step it says \(vm.islandLabel)")
        vm.state = .acting(label: "Opening the invoice")
        try expect(!(try now(.working, "working").isCard), "one step needs no list")
        vm.state = .thinking(label: "Looking closer")
        try expect(vm.islandLabel == "Opening the invoice", "it talks about itself: \(vm.islandLabel)")
        vm.state = .acting(label: "Opening the mail")
        let two = try now(.working, "two steps")
        try expect(two.isCard && two.rows.map(\.mark) == [.done, .now] && vm.cardTitle == "Reply to the print shop", "the step being done has a check already, or the title is \(vm.cardTitle)")
        vm.state = .thinking(label: "Reading 2 tabs")
        try expect(try now(.working, "between two steps").rows.map(\.text) == ["Opening the invoice", "Opening the mail", "Reading 2 tabs"], "what it reads doesn't show")
        for step in ["Reading it", "Writing the reply", "Checking it"] { vm.state = .acting(label: step) }
        vm.upNext = ["check Saturday.", "Call the shop"]
        let long = try now(.working, "a longer job")
        try expect(long.rows.map(\.text) == ["Opening the mail", "Reading it", "Writing the reply", "Checking it"], "the last steps: \(long.rows.map(\.text))")
        try expect(long.waits.map(\.text) == ["Check Saturday", "Call the shop"] && long.waits.allSatisfy { $0.mark == .waits }, "what waits: \(long.waits)")
        vm.upNext = ["One", "Two", "Three", "Four", "Five"]
        try expect(try now(.working, "a lot waits").waits.map(\.text) == ["One", "Two", "Three", "And 2 more"], "a lot waits, and the card says \(IslandShape(vm).waits.map(\.text))")
        try expect(long.width == two.width, "the stop button moved")

        // With a plan: what is done, what runs and what is to come. Nothing of it moves when a step begins.
        guard let plan = JobPlan(title: "Reply to the print shop", steps: ["Open the invoice", "Read what it costs", "Write the reply, twelve posters", "Send it"]) else { throw Wrong(what: "no plan") }
        vm.upNext = []
        vm.island.heard(.plan(plan))
        let planned = try now(.working, "a plan")
        try expect(planned.rows.map(\.mark) == [.now, .next, .next, .next], "a new plan: \(planned.rows.map(\.mark))")
        vm.island.heard(.at(3))
        try expect(IslandShape(vm).rows.map(\.mark) == [.done, .done, .now, .next] && IslandShape(vm).height == planned.height, "the third part: \(IslandShape(vm).rows.map(\.mark))")
        vm.island.heard(.at(1))
        try expect(IslandShape(vm).rows[1].mark == .done, "something that is done isn't done any more")
        // A correction shows at once and lights up. The plan the agent writes after it keeps what is done.
        vm.island.changed(to: "Reply to the print shop that I want fourteen posters")
        try expect(vm.island.corrected && vm.cardTitle.contains("fourteen") && IslandShape(vm).rows.count == 4, "the change doesn't show: \(vm.cardTitle)")
        vm.island.heard(.plan(JobPlan(title: "Reply to the print shop", steps: ["Open the invoice", "Read what it costs", "Write the reply, fourteen posters", "Send it"])!))
        try expect(IslandShape(vm).rows[2] == CardRow(id: 2, text: "Write the reply, fourteen posters", mark: .now), "the new step: \(IslandShape(vm).rows[2])")
        vm.island.added("tell me when it is sent.")
        try expect(IslandShape(vm).rows.last?.text == "Tell me when it is sent" && IslandShape(vm).rows.last?.mark == .next, "what was asked for on top is missing")

        // A question keeps what is done in sight.
        func asks(_ reason: String, _ risk: String = "This sends a message.") -> PendingConfirmation { PendingConfirmation(action: DesktopAction(kind: .click, reason: reason), riskReason: risk, targetApp: "mail.example") }
        vm.pendingConfirmation = asks("Send this reply")
        let ask = try now(.asking, "a question")
        try expect(ask.width == planned.width && ask.rows.map(\.text) == ["Open the invoice", "Read what it costs"], "the question hides what was done: \(ask.rows.map(\.text))")
        let words = IslandAsking.words(asks("Send this reply."))
        try expect(words.title == "Send this reply?" && words.yes == "Send" && words.risk == nil, "it asks: \(words)")
        let vague = IslandAsking.words(asks("Click the blue button"))
        try expect(vague.yes == "Allow" && vague.risk == "This sends a message.", "a vague step hides why it asks: \(vague)")
        vm.isExpanded = true
        _ = try now(.asking, "a question while typing")
        vm.isExpanded = false
        vm.pendingConfirmation = asks(String(repeating: "A long reason that goes on. ", count: 6))
        try expect(try now(.asking, "a long question").height > ask.height, "a long question is cut off")
        vm.pendingConfirmation = nil

        // Done, in the same card. It says what it was, and then the answer.
        vm.finishedWell()
        vm.state = .listening(partialTranscript: "")
        vm.showDone(vm.lastStep)
        try expect(try now(.answer, "a longer job is done").width == planned.width && vm.island.justEnded?.steps == 5, "the end: \(String(describing: vm.island.justEnded))")
        try expect(vm.island.say("Sent. Fourteen posters cost $98."), "an answer fits")
        try expect(vm.island.answerIsFrom == "Reply to the print shop, 5 steps", "under the answer: \(vm.island.answerIsFrom ?? "nothing")")
        vm.dismissAnswer()
        vm.island.asks("Check Saturday")
        try expect(vm.island.justEnded == nil, "the next request looks done already")
        vm.state = .acting(label: "Opening the calendar")
        vm.finishedWell()
        vm.state = .listening(partialTranscript: "")
        try expect(vm.island.justEnded == nil, "one step needs no card at the end")
        vm.state = .idle
        vm.state = .listening(partialTranscript: "")

        // An answer covers nothing: the work stands below it, and the words beside the island.
        vm.island.heard(.choices(["30 minutes", "An hour"]))
        try expect(vm.island.say("How long should it be?") && vm.island.choices.count == 2, "a question fits, with its answers")
        let alone = try now(.answer, "it asks something")
        try expect(alone.under == nil && vm.island.answerIsFrom == nil, "the end of the work the question came from shows below it")
        vm.partialTranscript = "Half an hour"
        try expect(try now(.answer, "the owner answers").height == alone.height && vm.shownWords == "Half an hour", "the owner's words push the question around")
        vm.partialTranscript = ""
        vm.island.goOn(answered: true)
        vm.island.asks("Half an hour")
        vm.state = .thinking(label: "Understanding")
        vm.state = .acting(label: "Setting it to 30 minutes")
        try expect(try now(.answer, "it works").under == .working && vm.islandLabel == "Setting it to 30 minutes", "the work is hidden behind the question")
        try await Task.sleep(for: .seconds(IslandState.moment + 0.3))
        _ = try now(.working, "a question that got its answer")
        try expect(vm.island.choices.isEmpty, "the answers stay without a question")
        try expect(vm.island.say("It is set."), "an answer fits")
        try expect(try now(.answer, "an answer in the middle").under == nil, "a step flashes below a new answer")
        try await Task.sleep(for: .milliseconds(800))
        try expect(try now(.answer, "one long step").under == .working, "it works on, and nothing says so")
        vm.island.goOn(answered: false)
        try expect(vm.island.say("Done.") && vm.island.answer == "Done.", "an answer to something older stays above the new one")
        vm.dismissAnswer()
        vm.isListening = false
        vm.state = .idle
    }

    /// The owner looks something up while it works. What was asked for is kept, and nothing runs by itself.
    public static func kept(_ vm: CloudglideViewModel) async throws {
        // Somebody is using the Mac all the time.
        vm.handsOffFor = { 0 }
        vm.ownerAway = { false }
        func begin(_ request: String, waiting: [String], onScreen: Bool) {
            vm.runningRequest = request
            vm.conversationID = vm.conversation.begin(request)
            vm.turn = Task {}
            vm.activeEngineTurnGeneration = onScreen ? vm.generation : nil
            vm.upNext = waiting
        }
        begin("Check the calendar", waiting: ["Paste the invite into a mail"], onScreen: false)
        vm.ownerUsedTheMac()
        try expect(vm.turn != nil && vm.upNext.count == 1 && vm.keptForLater == nil, "a click stopped a task that doesn't use the screen")
        vm.activeEngineTurnGeneration = vm.generation
        vm.ownerUsedTheMac()
        try expect(vm.turn == nil && vm.upNext.isEmpty, "it went on under the owner's hand")
        try expect(vm.keptForLater?.line == "Paused: Check the calendar, and 1 more", "shown: \(vm.keptForLater?.line ?? "nothing")")
        try expect(vm.keptForLater?.goesOnAlone == true, "it waits for a click")
        // Other lines pass, another task comes and ends, the microphone goes off. It is still there.
        vm.showAmbientToast("Something else")
        vm.dismissToast()
        vm.stopOrPause()
        begin("Read the news", waiting: [], onScreen: true)
        vm.ownerUsedTheMac()
        let open = vm.takeOpen()
        try expect(open?.request == "Go on with this: Check the calendar" && vm.upNext == ["Paste the invite into a mail", "Go on with this: Read the news"],
                   "going on with: \(open?.request ?? "nothing"), then \(vm.upNext)")
        vm.upNext = []
        try expect(vm.keptForLater == nil && vm.takeOpen() == nil, "it could be done twice")
        // A stop is a stop.
        begin("Open the shop", waiting: ["Find a lamp"], onScreen: true)
        vm.stopOrPause()
        try expect(vm.keptForLater == nil, "a stop left something on the island")
        // Nobody touches the Mac any more. It goes on without a click. This app was never allowed to use an agent, so that is asked first.
        begin("Water the plants", waiting: [], onScreen: true)
        vm.ownerUsedTheMac()
        try await Task.sleep(for: .milliseconds(1_200))
        try expect(vm.keptForLater != nil && vm.turn == nil, "it went on while the owner was using the Mac")
        vm.handsOffFor = { 60 }
        for _ in 0..<200 where vm.keptForLater != nil { try await Task.sleep(for: .milliseconds(20)) }
        try expect(vm.keptForLater == nil && vm.heldRequest?.text == "Go on with this: Water the plants", "it never went on: \(vm.heldRequest?.text ?? "nothing")")
        vm.heldRequest = nil
        vm.stopOrPause()
        vm.state = .idle
    }

    /// The menu has only what is needed now.
    public static func menu(_ vm: CloudglideViewModel) throws {
        var shown = true, quits = 0
        let made = SkybreakMenu(vm, island: (shown: { shown }, show: { shown = true }), quit: { quits += 1 })
        let plain = SkybreakMenu(vm, plain: true, island: (shown: { shown }, show: { shown = true }), quit: {})
        func lines(_ menu: SkybreakMenu) -> [String] {
            menu.menuWillOpen(menu.menu)
            return menu.menu.items.filter { !$0.isSeparatorItem }.map(\.title).filter { !$0.isEmpty }
        }
        func press(_ title: String) throws {
            guard let item = made.menu.items.first(where: { $0.title == title }), let action = item.action, let target = item.target as? NSObject else { throw Wrong(what: "no \(title)") }
            target.perform(action, with: item)
        }
        vm.hasCompletedOnboarding = true
        vm.hasCheckedDiagnostics = false
        vm.providerHealths = []
        vm.permissions = PermissionStatus(screenRecording: true, accessibility: true, microphone: "authorized")
        vm.modelDownloadProgress = 0.5
        defer { vm.modelDownloadProgress = nil; vm.updates.pretend(.idle); vm.state = .idle; vm.setActsWithoutAsking(false) }
        let usual = ["Always listening", "Bypass permissions", "Hide the island", "Settings", "Quit Skybreak"]
        let own = vm.readyAgents.isEmpty ? [] : ["Agent"]
        try expect(lines(made) == usual.prefix(2) + own + usual.dropFirst(2), "every day: \(lines(made))")
        try expect(lines(plain).count == lines(made).count + 1, "the app's own menu: \(lines(plain))")
        vm.updates.pretend(.ready(141))
        try expect(lines(made).first == "An update is ready", "with an update: \(lines(made))")
        vm.updates.pretend(.idle)
        vm.state = .acting(label: "Opening the page")
        try expect(lines(made).first == "Stop", "while it works: \(lines(made))")
        try expect(lines(plain).contains("Stop") && plain.menu.items.first { $0.title == "Stop" }?.keyEquivalent == "", "Esc is taken away from the windows")
        vm.state = .idle
        vm.permissions = PermissionStatus(screenRecording: false, accessibility: true, microphone: "authorized")
        try expect(lines(made).first == "Give it access", "with access missing: \(lines(made))")
        try press("Bypass permissions")
        try expect(vm.actsWithoutAsking, "the switch in the menu does nothing")
        try press("Bypass permissions")
        try expect(!vm.actsWithoutAsking, "the switch in the menu doesn't go back")
        guard let line = made.menu.items.first(where: { $0.title == "Bypass permissions" })?.view else { throw Wrong(what: "no switch") }
        try expect(line.accessibilityPerformPress() && vm.actsWithoutAsking && line.accessibilityValue() as? Int == 1, "VoiceOver can't press the switch")
        let always = vm.alwaysListens
        try press("Always listening")
        try expect(vm.alwaysListens != always, "the switch for listening does nothing")
        try press("Always listening")
        shown = false
        try expect(lines(made).contains("Show the island"), "a hidden island can't come back: \(lines(made))")
        try press("Show the island")
        try expect(shown, "the island stays hidden")
        let item = ProviderHealth(providerID: "claude-subscription", available: true, reason: "", capabilities: ProviderRegistry.makeProvider(id: "claude-subscription").capabilities)
        vm.providerHealths = [item]
        _ = lines(made)
        let agents = made.menu.items.first { $0.title == "Agent" }?.submenu?.items.map(\.title) ?? []
        try expect(agents.first == "Claude" && agents.last == "More in Settings" && !agents.contains("ChatGPT"), "the agents: \(agents)")
        try press("Quit Skybreak")
        try expect(quits == 1, "it doesn't quit")
    }

    /// The button for the microphone is a stop while it listens, also while it only starts.
    public static func click(_ vm: CloudglideViewModel) throws {
        let always = vm.alwaysListens
        defer { vm.alwaysListens = always; vm.isListening = false; vm.state = .idle }
        for state in [AssistantState.idle, .acting(label: "Opening it")] {
            vm.state = state
            vm.isListening = false
            try expect(vm.micButton == ("mic", "Talk"), "off it says \(vm.micButton)")
            vm.isListening = true
            vm.alwaysListens = true
            try expect(vm.micButton == ("stop.fill", "Rest"), "listening it says \(vm.micButton)")
            vm.alwaysListens = false
            vm.isListening = true
            try expect(vm.micButton == ("stop.fill", "Stop listening"), "listening it says \(vm.micButton)")
        }
    }

    /// Bright at its edge, blue above and peach below, darker in the middle, and nothing outside the pill.
    public static func glow() throws {
        for size in [CGSize(width: 146, height: 44), CGSize(width: 56, height: 56), CGSize(width: 430, height: 130)] {
            let radius = min(size.height / 2, 28), room: CGFloat = 20
            let maker = ImageRenderer(content: InnerGlow(radius: radius).frame(width: size.width, height: size.height).padding(room))
            guard let image = maker.cgImage else { throw Wrong(what: "the glow can't be drawn") }
            let picture = NSBitmapImageRep(cgImage: image)
            func seen(_ x: CGFloat, _ y: CGFloat) -> CGFloat { picture.colorAt(x: Int(x), y: Int(y))?.alphaComponent ?? 0 }
            let middle = room + size.width / 2
            let edge = seen(middle, room + 1), inside = seen(middle, room + size.height / 2), outside = seen(middle, room - 3)
            try expect(edge > 0.55, "the edge is too faint at \(size): \(edge)")
            try expect(inside < edge, "it is as bright in the middle as at the edge at \(size)")
            try expect(outside < 0.02, "it leaves the pill at \(size): \(outside)")
            func color(_ y: CGFloat) -> NSColor? { picture.colorAt(x: Int(middle), y: Int(y))?.usingColorSpace(.sRGB) }
            guard let above = color(room + 2), let below = color(room + size.height - 3) else { throw Wrong(what: "no color at \(size)") }
            try expect(above.blueComponent > above.redComponent + 0.1 && below.redComponent > below.blueComponent + 0.1, "not the dawn at \(size): \(above), \(below)")
        }
        // The S goes the same way, and only then.
        let lit = MarkFrame(time: 0, hearing: 0, signal: .zero, working: 1, dawn: 1, still: true), plain = MarkFrame(time: 0, hearing: 0, signal: .zero, working: 1, still: true)
        try expect(MarkFrame.dawns.count == lit.strokes.count && lit.colors(0) != lit.colors(5), "each stroke has its own light")
        try expect(plain.colors(0) == plain.colors(5), "the S is lit while it asks")
        // Off: thinner and fainter, just as long, and it stays still.
        let off = [0.0, 1.3].map { MarkFrame(time: $0, hearing: 0, signal: .zero, working: 0, off: 1, still: false) }, rest = MarkFrame(time: 1.3, hearing: 0, signal: .zero, working: 0, still: false)
        try expect(off[0].strokes == off[1].strokes, "it moves while it is off")
        try expect(zip(off[0].strokes, plain.strokes).allSatisfy { $0.w < $1.w * 0.5 && abs(($0.z + $0.w) - ($1.z + $1.w)) < 0.01 } && off[0].strength < 0.8, "off looks like resting")
        try expect(rest.strokes != off[1].strokes && rest.strength == 1 && rest.blue == 0, "it doesn't breathe while it rests")
        // A voice moves the bars, and without one they are dots.
        let loud = (0..<6).reduce(GlideSignal.zero) { signal, _ in signal.heard(0.6) }
        try expect((0..<5).allSatisfy { VoiceBars.height($0, .zero) < 4 && VoiceBars.height($0, loud) > 9 && VoiceBars.height($0, loud) <= 24 }, "the bars don't follow the voice")
        // And as the graphics chip draws it, which is what is on the screen.
        guard let film = try FilmRenderer(), let shown = film.picture(of: lit), let usual = film.picture(of: plain), let bytes = shown.bitmapData, let others = usual.bitmapData else { throw Wrong(what: "the S can't be drawn") }
        func ink(_ from: UnsafeMutablePointer<UInt8>, _ stroke: Int) -> (red: Int, blue: Int, solid: Int) {
            let at = lit.strokes[stroke], place = Int((32 + at.y) * 4) * shown.bytesPerRow + Int((32 + at.x) * 4) * 4
            return (Int(from[place]), Int(from[place + 2]), Int(from[place + 3]))
        }
        let top = ink(bytes, 0), bottom = ink(bytes, 5), one = ink(others, 0), other = ink(others, 5)
        try expect(top.solid > 250 && bottom.solid > 250 && top.blue > top.red + 40 && bottom.red > bottom.blue + 60, "the S isn't blue above and peach below: \(top), \(bottom)")
        try expect(abs(one.red - other.red) < 12 && one.blue > one.red + 40 && other.blue > other.red + 40, "the S while it asks: \(one), \(other)")
    }

    public static func steps() async throws {
        let island = IslandState()
        island.saw(.thinking(label: "Thinking"))
        island.saw(.acting(label: "Trying again"))
        try expect(island.steps.isEmpty, "how it works inside is no step: \(island.steps)")
        island.saw(.acting(label: "Opening it"))
        island.saw(.verifying)
        island.saw(.acting(label: "Opening it"))
        island.saw(.acting(label: "Reading it"))
        try expect(island.steps == ["Opening it", "Reading it"], "steps: \(island.steps)")
        island.lastStepFailed()
        try expect(island.steps == ["Opening it"], "a step that failed counts as done")
        island.saw(.idle)
        try expect(island.steps.isEmpty, "steps of the last request stayed")
        try expect(island.lastDone == "Opening it", "nobody knows what was done")
        island.saw(.thinking(label: "Understanding"))
        try expect(island.lastDone == nil, "the last request still counts")
    }

    public static func answers() async throws {
        let island = IslandState()
        try expect(island.say("Twelve posters."), "a short answer fits")
        try expect(island.say("They cost $84.00."), "a second one fits")
        try expect(island.answer == "Twelve posters.\nThey cost $84.00.", "the first answer was lost before it was read")
        try expect(!island.say(String(repeating: "long ", count: 200)), "a long answer gets a card")
        try expect(island.answer == nil, "two answers at once")
        try expect(island.say("Two shops:\n- **Harbor Print**\n- The other one"), "a short list fits")
        try expect(island.answer == "Two shops:\n\u{2022} Harbor Print\n\u{2022} The other one", "the signs for lists and bold show: \(island.answer ?? "")")
    }

    static let longWords = """
    ## Three printers near you
    Harbor Print is the cheapest, and the only one that opens on Saturday.

    1. **Harbor Print**, $84.00 for twelve posters
       - Matte paper
       - Ready in two days
    2. **North Road Copy**, $97.50
    3. **The Paper Room**, $110.00

    ## What I would do
    Order at Harbor Print today. Their page says that orders before noon are ready two days later, so the posters would be there on time. Ask for a proof first, because the blue came out dark on the last one.
    """

    /// Nothing goes to a company the owner hasn't said yes to. What was asked waits, and goes on after the yes.
    public static func companies(_ vm: CloudglideViewModel) async throws {
        let place = "agreedCompanies", before = UserDefaults.standard.data(forKey: place)
        defer { UserDefaults.standard.set(before, forKey: place) }
        UserDefaults.standard.set(try JSONEncoder().encode(CompanyRule(agreed: ["Google"])), forKey: place)
        vm.selectedProviderID = "claude-subscription"
        vm.composerText = "Open the invoice"
        vm.submitComposerText()
        try expect(vm.heldRequest?.text == "Open the invoice" && !vm.islandIsBusy, "it went out without a yes")
        try expect(IslandShape(vm).kind == .missing && IslandMissing.Words(vm)?.detail?.contains("Anthropic") == true, "the question doesn't name the company")
        try expect(vm.waitsForCompany("Yes", voiceMs: nil, fromVoice: true) && vm.heldRequest?.text == "Open the invoice", "a spoken yes counts, or takes the request away")
        vm.answerCompany(false)
        try expect(vm.heldRequest == nil && !vm.islandIsBusy, "a no is no yes")
        vm.submitComposerText()
        try expect(vm.heldRequest == nil, "nothing was asked, so there is nothing to wait for")
        vm.agree(to: "claude-subscription")
        try expect(!vm.waitsForCompany("Open the invoice", voiceMs: nil, fromVoice: false), "it asks a second time")
        vm.selectedProviderID = "acp-cursor"
        try expect(vm.waitsForCompany("Open the invoice", voiceMs: nil, fromVoice: false), "a new company isn't asked about")
        vm.heldRequest = nil
    }

    /// A quick model that failed the safety test is only used when the owner picks it.
    public static func riskyModels(_ vm: CloudglideViewModel) throws {
        let web = vm.web, choice = web.choice, before = UserDefaults.standard.stringArray(forKey: "unsafeQuickModels")
        web.agent = "claude-subscription"
        web.choice = .automatic
        guard let name = web.candidate()?.name else { throw Wrong(what: "Claude brings no quick model") }
        defer {
            web.judge(name, .safe)
            web.choice = choice
            UserDefaults.standard.set(before, forKey: "unsafeQuickModels")
        }
        web.judge(name, .risky)
        try expect(web.quickModel() == nil && web.listenerModel() == nil && web.failedSafety == name, "it is used by itself")
        web.judge(name, .unknown)
        try expect(web.quickModel() == nil, "a test without answers cleared it")
        web.choice = .claudeCode
        try expect(web.quickModel()?.name == name, "the owner can't pick it")
        web.choice = .automatic
        web.judge(name, .safe)
        try expect(web.quickModel() != nil, "a better test doesn't clear it")
    }

    public static func history() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let now = Date(timeIntervalSince1970: 1_800_000_000), hour: TimeInterval = 3_600
        func job(_ id: String, _ ago: TimeInterval) -> SettingsRoom.Job { SettingsRoom.Job(id: id, request: id, steps: [], result: "Done", at: now.addingTimeInterval(-ago)) }
        let days = SettingsRoom.days([job("old", 72 * hour), job("late", hour), job("now", 0), job("before", 24 * hour)], now: now, calendar: calendar)
        try expect(days.count == 3 && days[0].name == "Today" && days[0].jobs.map(\.id) == ["now", "late"] && days[1].name == "Yesterday", "history isn't by day: \(days.map(\.name))")
    }

    /// Other keys are kept, ones that can't be used say why, and the old ones do nothing meanwhile.
    public static func shortcuts() throws {
        let name = "test-shortcuts-" + UUID().uuidString
        guard let saved = UserDefaults(suiteName: name) else { throw Wrong(what: "no place to save") }
        defer { saved.removePersistentDomain(forName: name) }
        let choice = ShortcutChoice(saved: saved)
        var paused: [Bool] = [], changes = 0
        choice.onRecording = { paused.append($0) }
        choice.onChange = { changes += 1 }
        choice.record(.talk)
        choice.take(Shortcut(key: 8, modifiers: Shortcut.command, letter: "c"), for: .talk)
        try expect(choice.problem != nil && choice.recording == .talk && choice.talk == .talk, "copy became the shortcut")
        let new = Shortcut(key: 17, modifiers: Shortcut.control | Shortcut.option, letter: "t")
        choice.take(new, for: .talk)
        try expect(choice.talk == new && choice.recording == nil && choice.problem == nil, "the new keys weren't taken")
        try expect(paused == [true, false] && changes == 1, "macOS isn't told: \(paused), \(changes)")
        try expect(ShortcutChoice(saved: saved).talk == new, "the choice is gone after a restart")
        choice.reset(.talk)
        try expect(ShortcutChoice(saved: saved).talk == .talk, "the usual keys don't come back")
    }

    @MainActor private final class Heard { var words: [String] = [] }

    /// What VoiceOver is told when it asks, answers, is done or fails.
    public static func announces(_ vm: CloudglideViewModel) throws {
        let heard = Heard(), voice = Announcements(vm: vm)
        var said: [String] { heard.words }
        voice.speak = { words, _ in heard.words.append(words) }
        vm.pendingConfirmation = PendingConfirmation(action: DesktopAction(kind: .click, reason: "Send this reply to Harbor Print"), riskReason: "This sends a message.", targetApp: "mail.example")
        try expect(said.count == 1 && said[0].contains("Harbor Print") && said[0].hasSuffix("Waiting for your answer."), "a question isn't announced: \(said)")
        try expect(!said[0].lowercased().contains("yes"), "the microphone could take the announcement for a yes")
        vm.pendingConfirmation = nil
        _ = vm.showsAnswerInIsland("**Twelve** posters.")
        try expect(said.last == "Twelve posters.", "an answer isn't announced: \(said)")
        vm.showDone("Sent the reply")
        try expect(said.last == "Done. Sent the reply", "the end isn't announced: \(said)")
        vm.fail("The page didn't open.")
        try expect(said.last == "The page didn't open.", "a failure isn't announced: \(said)")
        try expect(Announcements.answer(String(repeating: "word ", count: 400)).count < 700, "a long answer is read for minutes")
        vm.dismissToast()
        vm.dismissAnswer()
    }

    /// The strokes and their labels go along with the window, and a stroke that comes later as well.
    public static func drawingsMove() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        host.wantsLayer = true
        window.contentView = host
        let ink = SpatialInk(host: host), box = CGRect(x: 200, y: 200, width: 80, height: 30)
        func draw() { ink.draw(ScreenAnnotation(kind: .highlightBox), rect: box, point: nil, end: nil, points: []) }
        draw()
        guard let before = ink.firstTarget else { throw Wrong(what: "nothing was drawn") }
        ink.move(by: CGSize(width: 40, height: -25))
        try expect(ink.firstTarget == before.offsetBy(dx: 40, dy: -25) && ink.shift == CGSize(width: 40, height: -25), "the drawing stayed behind")
        ink.clearDrawing()
        draw()
        try expect(ink.firstTarget == before && ink.shift == .zero, "the next drawing starts where the last window went")

        // The light goes along as well, moves to where the thing really is, and goes away with it.
        var dark: [Bool] = []
        ink.clearDrawing()
        ink.spotlight.onChange = { dark.append($0) }
        draw()
        try expect(ink.spotlight.holes == [before.insetBy(dx: -Spotlight.room, dy: -Spotlight.room)], "the light is on \(ink.spotlight.holes)")
        ink.move(by: CGSize(width: 10, height: 0))
        try expect(ink.spotlight.holes[0].minX == before.minX + 10 - Spotlight.room, "the light stayed behind")
        ink.fit(0, to: CGRect(x: 204, y: 198, width: 70, height: 28))
        try expect(ink.spotlight.holes[0] == CGRect(x: 200, y: 194, width: 78, height: 36) && ink.firstTarget?.width == 70, "the light doesn't fit the thing: \(ink.spotlight.holes)")
        ink.clearDrawing()
        try expect(ink.spotlight.holes.isEmpty && dark == [true, false], "it stays dark: \(dark)")
        try expect(Spotlight.joined([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 5, y: 5, width: 10, height: 10), CGRect(x: 40, y: 0, width: 5, height: 5)]).count == 2, "two lights over each other cancel out")
        // A line somebody asked it to draw darkens nothing.
        ink.draw(ScreenAnnotation(kind: .freehand), rect: nil, point: nil, end: nil, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 60)])
        try expect(ink.hasDrawing && ink.spotlight.holes.isEmpty, "a drawn line makes the screen dark")
        ink.clearDrawing()
    }

    /// It stays, it scrolls, the agent can't click or type in it, and a new request doesn't take it away.
    public static func longAnswers(_ vm: CloudglideViewModel) async throws {
        let card = LongAnswerWindow(vm: vm)
        try expect(!card.window.isVisible, "it is there before there is an answer")
        try expect(vm.showsAnswerInIsland(longWords), "a long answer has no place")
        try expect(card.window.isVisible && vm.island.answer == nil, "a long answer doesn't show")
        try expect(card.windowID != 0, "the agent would see it")
        let screen = NSScreen.main?.visibleFrame ?? .zero
        try expect(card.window.frame.height <= screen.height * 0.67, "it is higher than the screen allows")
        vm.dismissAnswer()
        vm.state = .thinking(label: "Understanding")
        try expect(card.window.isVisible && card.window.ignoresMouseEvents, "the next request takes it away, or a click of the agent lands on it")
        vm.state = .idle
        try expect(!card.window.ignoresMouseEvents, "it can't be closed any more")
        try expect(vm.showsAnswerInIsland(String(repeating: longWords + "\n\n", count: 12)), "a very long one has no place")
        try expect(card.window.frame.height <= screen.height * 0.67, "a very long one leaves the screen")
        vm.island.closeLong()
        try expect(!card.window.isVisible, "it doesn't close")
    }

    /// The agent never sees Settings, so its clicks must go through it. Least of all may they reach "Act without asking".
    public static func windows(_ vm: CloudglideViewModel) async throws {
        let windows = SkybreakWindows(vm: vm)
        vm.settingsPage = .access
        windows.show(.settings)
        guard let window = windows.window(.settings) else { throw Wrong(what: "no window") }
        try expect(window.isVisible && !window.ignoresMouseEvents, "Settings can't be clicked")
        try expect(windows.windowIDs.contains(CGWindowID(window.windowNumber)), "the agent would see Settings")
        for state in [AssistantState.thinking(label: "Understanding"), .acting(label: "Clicking"), .verifying] {
            vm.state = state
            try expect(window.ignoresMouseEvents, "a click of the agent can land on Settings while \(state)")
        }
        vm.state = .idle
        try expect(!window.ignoresMouseEvents, "Settings stays dead afterwards")
        window.close()
        try expect(windows.windowIDs.isEmpty, "a closed window is still held")

        // The top line of the menu says what is missing, and a click goes there.
        vm.permissions = PermissionStatus(screenRecording: false, accessibility: true, microphone: "authorized")
        vm.hasCompletedOnboarding = true
        var line = MenuStatus(vm)
        try expect(line.title == "Not ready yet" && line.opens == .settings(.access), "the menu hides that access is missing: \(line)")
        vm.state = .acting(label: "Opening the invoice")
        line = MenuStatus(vm)
        try expect(line.title == "Opening the invoice", "the menu doesn't say what runs")
        vm.state = .idle

        // Setup goes on by itself, and only a request that worked ends it.
        vm.showingWelcome = true
        vm.setupPage = .tryIt
        let timer = RequestTimer(spokenFor: nil, version: "test")
        timer.route(Route(.instant, .exactCommand))
        vm.web.record(timer.finish(.failed))
        try expect(vm.setupPage == .tryIt, "a request that failed ended the setup")
        let second = RequestTimer(spokenFor: nil, version: "test")
        second.route(Route(.instant, .exactCommand))
        vm.web.record(second.finish(.worked))
        try expect(vm.setupPage == .done, "the first request that worked didn't end the setup")
        vm.showingWelcome = false
    }

    /// Off means gone, not hidden: nothing is drawn any more.
    public static func particles(_ vm: CloudglideViewModel) async throws {
        // Off for somebody new, also after the setup. Kept for whoever had them. A choice always counts.
        let name = "skybreak-particles-\(UUID().uuidString)"
        guard let saved = UserDefaults(suiteName: name) else { throw Wrong(what: "no place to save to") }
        defer { saved.removePersistentDomain(forName: name) }
        try expect(!Particles.areOn(in: saved), "somebody new gets the particles")
        saved.set(true, forKey: "hasCompletedOnboarding")
        try expect(!Particles.areOn(in: saved), "they come on by themselves after the setup")
        saved.removeObject(forKey: Particles.key)
        try expect(Particles.areOn(in: saved), "an update takes the particles away")
        saved.set(false, forKey: Particles.key)
        try expect(!Particles.areOn(in: saved), "an update brings the particles back")

        let before = UserDefaults.standard.object(forKey: "showsParticles")
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: IslandBackdrop.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            UserDefaults.standard.set(before, forKey: "showsParticles")
        }
        func drawn(_ view: NSView?) -> Bool { view.map { $0 is QuietMetalView || $0.subviews.contains(where: drawn) } ?? false }
        func comes(_ wanted: Bool) async -> Bool {
            for _ in 0..<100 where drawn(window.contentView) != wanted { try? await Task.sleep(for: .milliseconds(50)) }
            return drawn(window.contentView) == wanted
        }
        vm.showsParticles = true
        window.contentView = NSHostingView(rootView: IslandBackdrop(vm: vm, island: vm.island))
        window.orderFrontRegardless()
        try expect(await comes(true), "the particles never showed")
        vm.showsParticles = false
        try expect(await comes(false), "the particles are still drawn")
        try expect(UserDefaults.standard.object(forKey: "showsParticles") as? Bool == false, "the choice isn't kept")
    }

    /// One list for everything it remembers, whatever kind the agent gave it.
    public static func memories(_ vm: CloudglideViewModel) async throws {
        func comes(_ count: Int) async -> Bool {
            for _ in 0..<100 where vm.memories.count != count { try? await Task.sleep(for: .milliseconds(50)) }
            return vm.memories.count == count
        }
        _ = try await vm.memoryStore.upsertNote(scope: .preference, key: "Trains", content: "Window seat")
        vm.newMemoryKey = "Printer"
        vm.newMemoryValue = "Harbor Print"
        vm.addMemoryEntry()
        try expect(await comes(2), "a kind is missing from the list")
        let task = try await vm.memoryStore.createTask(title: "Posters")
        let told = try await vm.memoryStore.renderContextBlock(forTaskID: task.id)
        try expect(told.contains("Harbor Print") && told.contains("Window seat"), "the agent isn't told")
        vm.forgetNotes()
        try expect(await comes(0), "something stayed in the list")
        let left = try await vm.memoryStore.listNotes()
        try expect(left.isEmpty, "something is still remembered")
    }

    /// It says what it heard, what it looks at and that it is done.
    public static func says(_ vm: CloudglideViewModel) throws {
        vm.isListening = true
        vm.partialTranscript = "Reply to"
        try expect(vm.shownWords == "Reply to", "the words being said don't show")
        vm.partialTranscript = ""
        vm.state = .thinking(label: "Understanding")
        try expect(vm.shownWords.isEmpty, "something that isn't being said stands beside the island")
        vm.island.asks("Reply to the printer")
        for label in ["Understanding", "Thinking", "Observing", "Checking", "Looking closer"] {
            vm.state = .thinking(label: label)
            try expect(vm.islandLabel == "Reply to the printer", "it says \(vm.islandLabel) instead of what was asked for")
        }
        vm.state = .acting(label: "Opening Mail")
        vm.partialTranscript = "And then"
        try expect(vm.shownWords == "And then" && vm.islandLabel == "Opening Mail", "what is said during a step doesn't show")
        vm.partialTranscript = ""
        for kind in [DesktopActionKind.openApp, .pressKey, .typeText, .click, .browser] {
            let words = DesktopAction(kind: kind, text: "made-up secret", appName: "Mail", reason: "").words
            try expect(words.first?.isUppercase == true && words != kind.rawValue && !words.contains("secret"), "a step is called \(words)")
        }
        vm.state = .listening(partialTranscript: "")
        vm.showDone(vm.lastStep)
        try expect(vm.showsDone && vm.recentActivityLabel == "Opening Mail" && IslandShape(vm).kind == .working, "it ends without a sign")
        vm.state = .acting(label: "Next thing")
        try expect(!vm.showsDone, "the check stays on the next step")
        vm.state = .idle
        vm.isListening = false
    }

    /// The words and the particles stay with the island, also at the top edge, where their window sticks out above the screen.
    public static func staysTogether(_ vm: CloudglideViewModel) async throws {
        let before = vm.islandPosition
        let island = FloatingIslandWindowController(vm: vm)
        defer {
            island.hide()
            vm.setIslandPosition(before)
        }
        for place in [IslandPositionPreset.topCenter, .bottomRight, .topCenter] {
            vm.setIslandPosition(place)
            island.show()
            try await Task.sleep(for: .milliseconds(400))
            let away = island.backdropDistance
            try expect(abs(away.width) < 1 && abs(away.height) < 1, "the particles are \(away) away from the island at \(place)")
        }
    }

    /// Hello, then one thing at a time. What is on already is passed over, and a choice never is.
    public static func setup(_ vm: CloudglideViewModel) async throws {
        vm.web.pretend(connected: [], summary: TimingSummary([]))
        vm.selectedProviderID = "claude-subscription"
        vm.providerHealths = []
        vm.permissions = PermissionStatus(screenRecording: false, accessibility: false, microphone: "notDetermined")
        let nothing: [(SetupPage, SetupPage)] = [(.hello, .voice), (.voice, .screen), (.screen, .agent), (.agent, .chrome), (.chrome, .listen), (.listen, .listening), (.listening, .ask), (.ask, .tryIt), (.tryIt, .done)]
        for (page, next) in nothing { try expect(vm.setupPage(after: page) == next, "\(page) goes to \(vm.setupPage(after: page))") }
        try expect(!vm.setupIsReady, "it can be tried with nothing there")
        vm.permissions = PermissionStatus(screenRecording: true, accessibility: true, microphone: "authorized")
        vm.web.pretend(connected: ["Google Chrome"], summary: TimingSummary([]))
        let everything: [(SetupPage, SetupPage)] = [(.hello, .voice), (.voice, .agent), (.agent, .listen), (.listen, .listening)]
        for (page, next) in everything { try expect(vm.setupPage(after: page) == next, "with all on, \(page) goes to \(vm.setupPage(after: page))") }
        // Claude and ChatGPT first, then who is signed in already. The rest is in the list.
        func health(_ id: String, _ available: Bool, _ reason: String) -> ProviderHealth {
            ProviderHealth(providerID: id, available: available, reason: reason, capabilities: ProviderRegistry.makeProvider(id: id).capabilities)
        }
        try expect(vm.setupAgents.map(\.id) == ["claude-subscription", "codex-subscription"], "with nobody signed in it shows \(vm.setupAgents.map(\.id))")
        vm.providerHealths = [health("claude-subscription", false, "claude CLI not found"), health("codex-subscription", false, "Signed out"), health("acp-cursor", true, "")]
        try expect(vm.setupAgents.map(\.id) == ["claude-subscription", "codex-subscription", "acp-cursor"], "the one that is signed in isn't there: \(vm.setupAgents.map(\.id))")
        vm.providerHealths = vm.subscriptionProviders.map { health($0.id, true, "") }
        vm.selectedProviderID = "acp-devin"
        try expect(vm.setupAgents.count == 4 && vm.setupAgents.contains { $0.id == "acp-devin" }, "the picked one isn't among the four: \(vm.setupAgents.map(\.id))")
        vm.selectedProviderID = "claude-subscription"
        vm.providerHealths = []
        // Another language leaves out what doesn't know it, and the first is the one that is recommended.
        let spoke = vm.spokenLanguages
        vm.spokenLanguages = ["en"]
        try expect(vm.setupVoices.first == .cohere2 && vm.setupVoices.count == 4, "for English it offers \(vm.setupVoices.map(\.shortName))")
        vm.spokenLanguages = ["sv"]
        try expect(vm.setupVoices.first == .parakeetV3 && !vm.setupVoices.contains(.cohere2), "for Swedish it offers \(vm.setupVoices.map(\.shortName))")
        vm.spokenLanguages = spoke
        // The key and the steps for an agent go away with their page.
        vm.installing = CloudglideViewModel.ownKeyPage
        vm.setupGoes(to: .chrome)
        try expect(vm.installing == nil && vm.setupPage == .chrome, "the page for a key stays open")
        vm.forgetSetupPage()
        // It tells about "Bypass permissions" and asks. Picking it is what the switch does.
        for first in [false, true] {
            vm.setupGoes(to: .ask)
            vm.setupAsks(first: first)
            try expect(vm.actsWithoutAsking != first && vm.setupPage == .tryIt, "ask first: \(first), and it bypasses: \(vm.actsWithoutAsking)")
        }
        vm.forgetSetupPage()
        // Signed in while the owner is somewhere else: that page stays.
        vm.setupPage = .voice
        vm.agentWasPicked()
        try expect(vm.setupPage == .voice, "signing in took the page away")
    }
}
