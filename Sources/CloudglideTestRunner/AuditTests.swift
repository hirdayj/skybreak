import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import CloudglideUI
import Foundation
import SkybreakBrowser
import SkybreakPage

/// Each of these was wrong once, between two states. The table in docs/audit-0.2.0.md says when.
var auditTests: [(String, () async throws -> Void)] {
    [
        ("The talk key during a task leaves the task alone", testTalkKeyDuringATask),
        ("Switching the microphone off doesn't stop the task", testMicOffDuringATask),
        ("Typing while the microphone starts leaves it on", testTypingWhileTheMicStarts),
        ("The talk key leaves an open question open", testTalkKeyDuringAQuestion),
        ("What was heard stays on screen until it is understood", { try await AuditChecks.wordsStay(try await auditApp()) }),
        ("A line that can be clicked doesn't cover the listening", { try await AuditChecks.linesCoverNothing(try await auditApp()) }),
        ("The island finds its place again when the screens change", { try await AuditChecks.screensChange(try await auditApp()) }),
        ("A drag that is taken back leaves nothing behind", { try await AuditChecks.dragTakenBack(try await auditApp()) }),
        ("A search that may have gone out isn't sent again", testUnsureSearch),
        ("\u{201C}Cancel\u{201D} on Chrome's own bar stops the task", testCancelInChrome),
        ("A question is asked in plain words", testPlainQuestions),
        ("After a typed request the screen isn't shared any more", testSharingEnds),
        ("What the browser says about a script and a full field is understood", testLeftAndCut),
        ("A private window isn't mistaken for the one behind it", testAnotherWindow),
        ("A long answer arrives in the order it was said", testPiecesInOrder),
        ("What a stopped agent still says stays out of the next answer", testStoppedAgent),
        ("ChatGPT is quick again after its line broke once", testQuickAgain),
        ("An answer that breaks off in the middle is asked for again", testHalfAnAnswer),
        ("A stop right at the end of an answer leaves the next one alone", testStopAtTheEnd),
        ("With the Mac locked nothing starts and nobody is heard, and both come back", testLockedMac),
        ("Two requests before a yes to a company are both kept", { try await AuditChecks.companyKeepsBoth(try await auditApp()) })
    ]
}

@MainActor func auditApp() throws -> CloudglideViewModel {
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.showingWelcome = false
    app.isExpanded = false
    return app
}

/// The app with a made-up page. Its model takes 0.7 seconds, so there is time to do something in the middle.
@MainActor final class ShopDesk {
    let fake: MadeUpExtension
    let model: Listener
    let app: CloudglideViewModel

    /// `errors`: what the browser answers with instead, by the name of the call.
    init(_ replies: [String], errors: [String: String] = [:]) async throws {
        fake = try MadeUpExtension { method, _ in
            if let code = errors[method] { return ["ok": false, "error": ["code": code, "message": ""]] }
            switch method {
            case "snapshot": return ok(["tab": shopTab, "docId": "d1", "url": "https://shop.example/", "title": "Shop", "viewport": ["width": 1200, "height": 800, "scrollY": 0, "scrollHeight": 800],
                                        "seq": 1, "text": "A shop with mugs and one folder.", "elements": [
                                            ["id": "e1", "role": "button", "name": "Delete the folder"], ["id": "e2", "role": "link", "name": "Blue mug"], ["id": "e3", "role": "link", "name": "Red mug"]]])
            case "state": return ok(["tab": shopTab, "window": ["focused": true]])
            case "click": return ok(["mutated": true])
            default: return ok([:])
            }
        }
        model = Listener(replies)
        app = try auditApp()
        app.practise(page: try await fake.page(), model: model)
    }

    /// New every time, or it is learned and needs no model.
    let request = "Pick a nice mug for kitchen \(Int.random(in: 1_000...999_999))"
    var clicks: [String] { fake.asked("click").compactMap { $0["id"] as? String } }

    func type(_ text: String) {
        app.composerText = text
        app.submitComposerText()
    }

    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TestFailure(message: "waited too long: \(what). The model was asked \(model.prompts.count) times, clicked \(clicks), state \(app.state), waiting \(app.upNext), listening \(app.isListening)")
    }
}

@MainActor private func testTalkKeyDuringATask() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n", "click e3\ndone\n"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    desk.type(desk.request)
    try await desk.until("the task") { desk.model.prompts.count == 1 }
    desk.type("Then open the red mug")
    try await desk.until("the queue") { !desk.app.upNext.isEmpty }
    // The microphone was off. The owner wants to say something about the task.
    desk.app.voiceKeyDown()
    try await desk.until("the microphone") { desk.app.isListening }
    try await desk.until("both tasks") { desk.app.resting && desk.clicks == ["e2", "e3"] }
    try expect(desk.app.isListening && desk.app.live, "the next task switched the microphone off")
}

@MainActor private func testMicOffDuringATask() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    desk.app.voiceKeyDown()
    try await desk.until("the microphone") { desk.app.isListening }
    desk.app.hear(desk.request)
    try await desk.until("the task") { desk.model.prompts.count == 1 }
    // "Mic off" on the island, or the key.
    desk.app.toggleVoiceListening()
    try expect(!desk.app.isListening && !desk.app.live, "the microphone is still on")
    try await desk.until("the task to end") { desk.app.resting }
    try expectEqual(desk.clicks, ["e2"], "the task ended with the microphone")
    try expect(!desk.app.sharing, "the screen stays shared after it is done")
}

@MainActor private func testTypingWhileTheMicStarts() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    desk.app.voiceKeyDown()
    desk.type(desk.request)
    try await Task.sleep(for: .milliseconds(400))
    try expect(desk.app.live == desk.app.isListening, "it says that it is on, and hears nothing")
    try expect(desk.app.isListening, "the microphone never came")
    try await desk.until("the task") { desk.app.resting && desk.clicks == ["e2"] }
}

@MainActor private func testTalkKeyDuringAQuestion() async throws {
    let desk = try await ShopDesk(["click e1\ndone\n"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    desk.type("Tidy up here")
    try await desk.until("the question") { desk.app.pendingConfirmation != nil }
    // To say yes or no.
    desk.app.voiceKeyDown()
    try await desk.until("the microphone") { desk.app.isListening }
    try expect(desk.app.pendingConfirmation != nil, "the question is gone, and the task with it")
    guard case .awaitingConfirmation = desk.app.state else { throw TestFailure(message: "the island says \(desk.app.state)") }
    desk.app.respondToConfirmation(approved: true)
    try await desk.until("the step") { desk.app.resting && desk.clicks == ["e1"] }
}

@MainActor private func testUnsureSearch() async throws {
    let desk = try await ShopDesk(["search the opening hours of the zoo\ndone\n"], errors: ["search": "timeout"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    desk.type("Google the opening hours of the zoo")
    try await desk.until("the search") { !desk.fake.asked("search").isEmpty }
    try await desk.until("the end") { desk.app.resting }
    try expectEqual(desk.fake.asked("search").count, 1, "it went out twice")
    try expectEqual(desk.model.prompts.count, 0, "a model was asked to do it again")
}

@MainActor private func testCancelInChrome() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n", "click e2\ndone\n", "click e2\ndone\n"], errors: ["click": "canceled"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    desk.type(desk.request)
    try await desk.until("the click") { !desk.clicks.isEmpty }
    try await desk.until("the end") { desk.app.resting }
    try expectEqual(desk.clicks, ["e2"], "it went on")
    if case .error(let words) = desk.app.state { throw TestFailure(message: "a stop is shown as a fault: \(words)") }
    try expectEqual(desk.app.lastEnding, .stopped)
}

@MainActor private func testAnotherWindow() async throws {
    for (window, tab) in [("Blue mug - Shop - Google Chrome", "Blue mug - Shop"), ("Inbox (3) \u{2013} Mail \u{2013} Audio playing - Google Chrome \u{2013} Sam", "Inbox (3) \u{2013} Mail"), ("", "Shop"), ("Shop - Brave", ""),
                          ("shop.example/mugs - Google Chrome", "https://shop.example/mugs")] {
        try expect(!WebPages.isAnotherWindow(window, than: tab), "\(window) shows \(tab)")
    }
    for (window, tab) in [("My secret list - Google Chrome (Incognito)", "Blue mug - Shop"), ("New Incognito Tab - Google Chrome (Incognito)", "Shop")] {
        try expect(WebPages.isAnotherWindow(window, than: tab), "\(window) is taken for \(tab)")
    }
}

private func testLeftAndCut() async throws {
    let fake = try MadeUpExtension { method, _ in
        switch method {
        case "evaluate": return ok(["left": true])
        case "type": return ok(["length": 10, "matches": false, "cut": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let browser = try await fake.page()
    let page = PageSnapshot(tabID: 7, docID: "d1", url: "https://shop.example/", title: "Shop", elements: [PageElement(id: "e1", role: "textbox", name: "Code")])
    try expect(try await browser.evaluate("send()", on: page, readOnly: false).left)
    do {
        _ = try await browser.perform(.type(id: "e1", text: "a long text for a short field"), on: page)
        throw TestFailure(message: "a text that was cut off counts as typed")
    } catch PageBrowserError.refused(let why) { try expect(why.contains("10 letters"), why) }
}

@MainActor private func testSharingEnds() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n"]), place = "liveSubscriptionVision", before = UserDefaults.standard.object(forKey: place)
    defer { UserDefaults.standard.set(before, forKey: place); desk.fake.end(); desk.app.stopOrPause() }
    desk.app.rememberVision(true)
    desk.type(desk.request)
    try await desk.until("the task") { desk.app.resting && desk.clicks == ["e2"] }
    try expect(!desk.app.sharing, "the eye stays on the island, and no update installs itself")
    desk.app.fail("The page didn't open.")
    try expect(desk.app.toastIsTrouble, "what went wrong looks like any other note")
}

private func testPlainQuestions() async throws {
    let policy = SafetyPolicy(), mail = "com.apple.mail"
    let steps = [DesktopAction(kind: .pressKey, key: "delete", modifiers: ["cmd"], reason: "x"), DesktopAction(kind: .pressKey, key: "q", modifiers: ["cmd"], reason: "x"),
                 DesktopAction(kind: .pressKey, key: "return", reason: "x"), DesktopAction(kind: .typeText, text: "Hi\n", reason: "x"),
                 DesktopAction(kind: .click, reason: "Delete the note"), DesktopAction(kind: .click, reason: "Pay the bill"),
                 DesktopAction(kind: .click, reason: "Send it"), DesktopAction(kind: .click, reason: "Open the first one")]
    for step in steps {
        let why = policy.assess(action: step, targetApp: "Mail", bundleID: mail).reason, words = why.lowercased()
        for odd in ["intent", "command+", "newline", "commit", "consequential", "(", "'"] { try expect(!words.contains(odd), why) }
        try expect(why.count <= 60, why)
    }
}

/// Says 3,000 numbers, each in a piece of its own, as fast as it can. As ChatGPT's program with "app", and as Claude's without.
/// A request with "short" in it only gets "right".
private let fastTalker = """
import sys, json
app = sys.argv[-1] == "app"
def out(message): sys.stdout.write(json.dumps(message) + "\\n"); sys.stdout.flush()
turns = 0
for line in sys.stdin:
    message = json.loads(line)
    method, number = message.get("method"), message.get("id")
    if app and method != "turn/start":
        if number is not None: out({"id": number, "result": {"thread": {"id": "t"}}})
        continue
    turns += 1
    turn = "u%d" % turns
    pieces = ["right"] if "short" in line else ["%d " % n for n in range(3000)]
    if app: out({"id": number, "result": {"turn": {"id": turn}}})
    for piece in pieces:
        if app: out({"method": "item/agentMessage/delta", "params": {"threadId": "t", "turnId": turn, "delta": piece}})
        else: out({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": piece}}})
    if app: out({"method": "turn/completed", "params": {"threadId": "t", "turn": {"id": turn, "status": "completed"}}})
    else: out({"type": "result", "result": "".join(pieces)})
"""

private final class Pieces: @unchecked Sendable {
    private let lock = NSLock()
    private var said = ""
    func add(_ piece: String) { lock.withLock { said += piece } }
    var all: String { lock.withLock { said } }
}

private func testPiecesInOrder() async throws {
    let python = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3", whole = (0..<3_000).map { "\($0) " }.joined()
    func check(_ heard: String, _ who: String) throws {
        guard heard != whole else { return }
        let numbers = heard.split(separator: " ").map(String.init), wrong = numbers.enumerated().first { String($0.offset) != $0.element }
        throw TestFailure(message: "\(who): \(numbers.count) of 3000 pieces, the first wrong one is \(wrong.map { "\($0.element) in place \($0.offset)" } ?? "none")")
    }
    let chat = CodexAppServerSession(codexPath: python, model: "gpt-6-luna", overrideArguments: ["-u", "-c", fastTalker, "app"], instructions: "be quick")
    let claude = ClaudePersistentSession(claudePath: python, model: "haiku", overrideArguments: ["-u", "-c", fastTalker])
    for _ in 0..<3 {
        let one = Pieces(), other = Pieces()
        _ = try await chat.decide(promptText: "count", imageURL: nil, timeoutSeconds: 15) { one.add($0) }
        try check(one.all, "ChatGPT")
        _ = try await claude.sendTurn(userText: "count", imageBase64: "", timeoutSeconds: 15) { other.add($0) }
        try check(other.all, "Claude")
    }
    await chat.shutdown()
    await claude.shutdown()
}

private func testStopAtTheEnd() async throws {
    let python = CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3"
    let chat = CodexAppServerSession(codexPath: python, model: "gpt-6-luna", overrideArguments: ["-u", "-c", fastTalker, "app"], instructions: "be quick")
    await chat.warmUp()
    for round in 0..<80 {
        let first = Task { try? await chat.decide(promptText: "short", imageURL: nil, timeoutSeconds: 5) }
        try await Task.sleep(nanoseconds: UInt64(round) * 25_000)
        first.cancel()
        _ = await first.value
        let next = Pieces()
        let result = try await chat.decide(promptText: "short", imageURL: nil, timeoutSeconds: 5) { next.add($0) }
        try expect(result.text == "right" && next.all == "right", "round \(round): \(result.text), heard \(next.all)")
    }
    await chat.shutdown()
}

private func testQuickAgain() async throws {
    // Stands in for `codex`. The fast way in quits at its second question, once. "exec" is the slow way in, a whole program for each question.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let program = folder.appendingPathComponent("codex"), log = folder.appendingPathComponent("log")
    try """
    #!\(CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3")
    import sys, json, os
    log, answer = "\(log.path)", json.dumps({"actions": [], "spokenReply": "OK", "done": True})
    def note(word):
        with open(log, "a") as file: file.write(word + "\\n")
    def out(message): print(json.dumps(message), flush=True)
    way = sys.argv[1] if len(sys.argv) > 1 else ""
    if way == "exec":
        if "--help" in sys.argv: print("--json --skip-git-repo-check"); sys.exit(0)
        sys.stdin.read()
        note("slow")
        out({"type": "item.completed", "item": {"id": "1", "type": "agent_message", "text": answer}})
        sys.exit(0)
    if way != "app-server": sys.exit(1)
    first = not os.path.exists(log)
    note("start")
    turns = 0
    for line in sys.stdin:
        message = json.loads(line)
        method, number = message.get("method"), message.get("id")
        if method == "turn/start":
            turns += 1
            if first and turns == 2: sys.exit(0)
            note("quick")
            out({"id": number, "result": {"turn": {"id": "u%d" % turns}}})
            out({"method": "item/agentMessage/delta", "params": {"threadId": "t", "turnId": "u%d" % turns, "delta": answer}})
            out({"method": "turn/completed", "params": {"threadId": "t", "turn": {"id": "u%d" % turns, "status": "completed"}}})
        elif number is not None: out({"id": number, "result": {"thread": {"id": "t"}}})
    """.write(to: program, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    let chat = CodexSubscriptionProvider(model: "gpt-6-luna", codexPath: program.path, timeoutSeconds: 8)
    let context = TurnContext(turnID: "1", taskID: 1, taskTitle: "", userInstruction: "Help", frame: makeFrame(jpegData: Data()), recentHistory: [], memoryContext: "",
                              previousOutcomes: [], stepIndex: 0, maxSteps: 3, displayChangedSinceLastStep: false)
    for round in 1...5 {
        let said = try await chat.decide(context: context).spokenReply
        try expectEqual(said, "OK", "question \(round)")
    }
    await chat.shutdown()
    let ways = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init).filter { $0 != "start" }
    try expectEqual(ways, ["quick", "slow", "quick", "quick", "quick"], "how each of the five was answered")
}

private func testHalfAnAnswer() async throws {
    do {
        _ = try DecisionPrompt.parseDecision(from: #"{"actions":[{"kind":"click","x":5"#)
        throw TestFailure(message: "half an answer counts as one")
    } catch let error where !(error is TestFailure) {
        try expectEqual(ModelTrouble.of(error), .unreadable, error.localizedDescription)
    }
}

private func testStoppedAgent() async throws {
    // Stands in for OpenCode and the others. "slow" is told to stop, and still says something for a while. It also asks something of its own.
    let script = """
    import sys, json, threading, time
    sessions = 0
    lock = threading.Lock()
    def out(message):
        with lock: print(json.dumps(message), flush=True)
    def say(session, text): out({"method": "session/update", "params": {"sessionId": session, "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}}}})
    def slow(session, number):
        for _ in range(40):
            say(session, "OLD ")
            time.sleep(0.02)
        out({"id": number, "result": {"stopReason": "cancelled"}})
    for line in sys.stdin:
        message = json.loads(line)
        method, params, number = message.get("method"), message.get("params", {}), message.get("id")
        if method == "session/new":
            sessions += 1
            out({"id": number, "result": {"sessionId": "s%d" % sessions}})
        elif method == "session/prompt":
            if "slow" in line: threading.Thread(target=slow, args=(params["sessionId"], number), daemon=True).start()
            else:
                if "odd" in line: out({"id": number, "method": "agent/asks", "params": {}})
                time.sleep(0.2)
                say(params["sessionId"], "right")
                out({"id": number, "result": {"stopReason": "end_turn"}})
        elif number is not None and method: out({"id": number, "result": {}})
    """
    let agent = ACPPersistentSession(commandPath: CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3", commandArgs: ["-u", "-c", script])
    func ask(_ words: String, seconds: Double = 5) async throws -> String { try await agent.prompt(systemInstructions: "", userPrompt: words, imageBase64: "", timeoutSeconds: seconds) }
    var wrong: [String] = []
    func check(_ words: String, _ when: String) async { let got = (try? await ask(words)) ?? "nothing"; if got != "right" { wrong.append("\(when): \(got.prefix(60))") } }
    await check("one", "at first")
    let stopped = Task { try? await ask("slow") }
    try await Task.sleep(nanoseconds: 150_000_000)
    stopped.cancel()
    _ = await stopped.value
    await check("two", "after a stop")
    _ = try? await ask("slow", seconds: 0.15)
    await check("three", "after it took too long")
    await check("odd", "when it asks something with the same number")
    await agent.shutdown()
    try expect(wrong.isEmpty, wrong.joined(separator: ". "))
}

/// The owner locks the Mac and leaves. Before, what waited ran against the lock, one after the other, and all of it was over.
@MainActor private func testLockedMac() async throws {
    let desk = try await ShopDesk(["click e2\ndone\n", "click e3\ndone\n"])
    defer { desk.fake.end(); desk.app.stopOrPause() }
    var locked = false
    desk.app.ownerAway = { locked }
    desk.app.handsOffFor = { 60 }
    desk.app.voiceKeyDown()
    try await desk.until("the microphone") { desk.app.isListening }
    desk.type(desk.request)
    try await desk.until("the task") { desk.model.prompts.count == 1 }
    desk.type("Then open the red mug")
    try await desk.until("the queue") { !desk.app.upNext.isEmpty }
    locked = true
    desk.app.ownerLeft()
    try expect(!desk.app.isListening && !desk.app.live, "whoever talks to the locked Mac is heard")
    // The page doesn't need the screen, so that one is done. The next one has to wait.
    try await desk.until("the first task") { desk.app.resting }
    try await Task.sleep(for: .milliseconds(1_200))
    try expectEqual(desk.clicks, ["e2"], "something started while the Mac was locked")
    try expect(desk.app.hasSomethingKept, "what waited is gone")
    locked = false
    desk.app.ownerCameBack()
    try await desk.until("the microphone again") { desk.app.isListening }
    try await desk.until("the rest") { desk.app.resting && desk.clicks == ["e2", "e3"] }
    // Off by hand stays off.
    desk.app.toggleVoiceListening()
    desk.app.ownerLeft()
    desk.app.ownerCameBack()
    try await Task.sleep(for: .milliseconds(300))
    try expect(!desk.app.isListening, "it listens again, though the owner had switched it off")
}
