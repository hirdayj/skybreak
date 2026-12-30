import CloudglideCore
import CloudglideProviders
import CloudglideUI
import Darwin
import Foundation
import SkybreakBrowser
import SkybreakPage

/// The app's end of the browser extension, and the quick models. Every page, tab and answer here is made up.
var skybreakBrowserTests: [(String, () async throws -> Void)] {
    var all: [(String, () async throws -> Void)] = [
        ("Browser messages survive being cut up", testBrowserFraming),
        ("The extension is put in place once, and only for browsers that are here", testBrowserInstaller),
        ("A page is read and used through the helper program", testBrowserRoundTrip),
        ("Browser answers become the right words", testBrowserErrors),
        ("Talking in pieces: nothing said is forgotten", testTalkingInPieces),
        ("The model starts at the first pause, and other people's words do nothing", testHearingInTheApp),
        ("A question waits for its answer, and so does what comes after it", testAsksAndFinishes),
        ("A long line of requests is done in order, and can be changed while it waits", testLongLine),
        ("Still talking: nothing is done in the middle of a sentence", testStillTalking),
        ("Add to my cart: it happens, whenever it is said", testAddToMyCart),
        ("Something else instead, and what is said right after it", testInsteadInTheApp),
        ("A site that sends you on holds nothing up", testSiteThatSendsYouOn),
        ("Close my inactive tabs, from speech to one call", testCloseTabsInTheApp),
        ("Open a site and look something up: it opens while they talk", testOpensWhileTalking),
        ("A site's search is learned once, for any site", testLearnsASearchInTheApp),
        ("Scripts run on the Mac, and can be stopped", testScriptsOnTheMac),
        ("The bridge refuses a stranger, and notices a lost browser", testBrowserConnections),
        ("The helper program only starts for Skybreak's extension", testBrowserHostProgram),
        ("Quick models read their streams", testQuickModelStreams),
        ("Claude Code stays open, and a stop leaves nothing behind", testClaudeCodeQuickModel),
        ("ChatGPT stays open, and a stop leaves nothing behind", testCodexQuickModel),
        ("ChatGPT still starts when its program has changed", testCodexChanges),
        ("Every agent has its quick and its big model", testModelDefaults),
    ]
    // Set by browser-extension/test/e2e/mac.mjs, which has a real Chromium open.
    if let base = ProcessInfo.processInfo.environment["SKYBREAK_E2E_BASE"] {
        all = [("The whole way through a real browser", { try await testRealBrowser(base) })]
    }
    return all
}

private func testBrowserFraming() async throws {
    let one = Data(#"{"id":1}"#.utf8), two = Data(String(repeating: "é", count: 3_000).utf8)
    let stream = NativeMessageFraming.frame(one) + NativeMessageFraming.frame(two)
    for size in [1, 3, 4, 7, 4_096] {
        var decoder = FrameDecoder()
        var got: [Data] = []
        var at = 0
        while at < stream.count {
            got += try decoder.append(Data(stream[at..<min(at + size, stream.count)]))
            at += size
        }
        try expect(got == [one, two] && decoder.pendingBytes == 0, "cut into \(size)")
    }
    var small = FrameDecoder(maxFrameBytes: 100)
    do {
        _ = try small.append(NativeMessageFraming.frame(two))
        throw TestFailure(message: "took a message that is too large")
    } catch NativeMessageFraming.FramingError.tooLarge { }
}

private func temporaryFolder() throws -> URL {
    // Short, because a socket's path has to fit in 103 bytes.
    let folder = URL(fileURLWithPath: "/tmp/skybreak-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func testBrowserInstaller() async throws {
    let files = FileManager.default
    let work = try temporaryFolder()
    defer { try? files.removeItem(at: work) }
    let app = work.appendingPathComponent("Skybreak.app"), support = work.appendingPathComponent("Support")
    let source = app.appendingPathComponent("Contents/Resources/browser-extension")
    let host = app.appendingPathComponent("Contents/Helpers/skybreak-browser-host")
    do {
        try BrowserInstaller.install(from: app, support: support)
        throw TestFailure(message: "installed from an app without the parts")
    } catch BrowserInstaller.Problem.incomplete { }
    try files.createDirectory(at: source, withIntermediateDirectories: true)
    try files.createDirectory(at: host.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"{"version":"0.1.0"}"#.utf8).write(to: source.appendingPathComponent("manifest.json"))
    try Data("#!/bin/sh\n".utf8).write(to: host)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: host.path)
    let chrome = support.appendingPathComponent("Google/Chrome")
    try files.createDirectory(at: chrome.appendingPathComponent("NativeMessagingHosts"), withIntermediateDirectories: true)
    let other = chrome.appendingPathComponent("NativeMessagingHosts/com.example.other.json")
    try Data("{}".utf8).write(to: other)

    try expectEqual(try BrowserInstaller.install(from: app, support: support), "0.1.0")
    let file = chrome.appendingPathComponent("NativeMessagingHosts/app.skybreak.browser.json")
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    try expectEqual(manifest?["path"] as? String, host.path)
    try expectEqual(manifest?["allowed_origins"] as? [String], [BrowserBridgeProtocol.origin])
    try expect(files.fileExists(atPath: other.path), "touched another program's file")
    try expect(!files.fileExists(atPath: support.appendingPathComponent("Microsoft Edge").path), "made a folder for a browser that isn't here")
    let placed = BrowserInstaller.extensionFolder(in: support).appendingPathComponent("manifest.json")
    try expect(files.fileExists(atPath: placed.path), "no extension folder")

    // An update replaces the files, in the same folder.
    try Data(#"{"version":"0.2.0"}"#.utf8).write(to: source.appendingPathComponent("manifest.json"))
    try expectEqual(try BrowserInstaller.install(from: app, support: support), "0.2.0")
    try expect(try String(contentsOf: placed, encoding: .utf8).contains("0.2.0"), "old files stayed")

    let hidden = work.appendingPathComponent("AppTranslocation/X/Skybreak.app")
    do {
        try BrowserInstaller.install(from: hidden, support: support)
        throw TestFailure(message: "installed from the hidden copy")
    } catch BrowserInstaller.Problem.notInApplications { }
}

/// A made-up extension at the browser's end of the helper program, with a real socket and the real relay in between.
final class MadeUpExtension: @unchecked Sendable {
    typealias Answer = @Sendable (_ method: String, _ params: [String: Any]) -> [String: Any]?
    let bridge = BrowserBridge()
    private let folder: URL
    private let relay: NativeHostRelay
    private let toHost = Pipe(), fromHost = Pipe()
    private let lock = NSLock()
    private var log: [(String, [String: Any])] = []

    init(origin: String = BrowserBridgeProtocol.origin, answer: @escaping Answer) throws {
        folder = try temporaryFolder()
        let socket = folder.appendingPathComponent("b/s.sock").path
        try bridge.start(socketPath: socket)
        relay = NativeHostRelay(configuration: .init(
            input: toHost.fileHandleForReading.fileDescriptor, output: fromHost.fileHandleForWriting.fileDescriptor,
            socketPath: socket, origin: origin, retryInterval: 0.05), log: { _ in })
        let relay = relay
        Thread { _ = relay.run() }.start()
        let input = fromHost.fileHandleForReading.fileDescriptor, output = toHost.fileHandleForWriting.fileDescriptor
        Thread { [weak self] in
            while let frame = try? FramedIO.readFrame(fd: input, maxBytes: NativeMessageFraming.maxToBrowser) {
                guard let message = try? JSONSerialization.jsonObject(with: frame) as? [String: Any], let id = message["id"] as? Int,
                      let method = message["method"] as? String else { continue }
                let params = message["params"] as? [String: Any] ?? [:]
                self?.lock.withLock { self?.log.append((method, params)) }
                var reply: [String: Any]? = ["ok": true, "result": ["protocol": 1, "extension": ["id": "x", "version": "0.1.0"], "browser": ["name": "Made up"]]]
                if method != "hello" { reply = answer(method, params) }
                guard var reply else { continue }
                reply["v"] = 1
                reply["id"] = id
                guard let data = try? JSONSerialization.data(withJSONObject: reply) else { continue }
                try? FramedIO.writeFrame(fd: output, data, maxBytes: NativeMessageFraming.maxFromBrowser)
            }
        }.start()
    }

    func asked(_ method: String) -> [[String: Any]] { lock.withLock { log.filter { $0.0 == method }.map(\.1) } }

    func page() async throws -> ExtensionPageBrowser {
        for _ in 0..<200 {
            if let ready = bridge.ready().first, let page = await bridge.page(browserPID: ready.browserPID) { return page }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TestFailure(message: "the extension never connected")
    }

    /// As when the browser quits.
    func quit() { try? toHost.fileHandleForWriting.close() }

    func end() {
        quit()
        bridge.stop()
        try? FileManager.default.removeItem(at: folder)
    }
}

func ok(_ result: [String: Any]) -> [String: Any] { ["ok": true, "result": result] }
private func no(_ code: String) -> [String: Any] { ["ok": false, "error": ["code": code, "message": "SECRET words from the page"]] }
var shopTab: [String: Any] { ["id": 7, "url": "https://shop.example/", "title": "Shop", "active": true] }
private let shopText = "Two mugs, one red and one blue. Both hold a third of a litre and can go in the dishwasher. Free returns within 30 days."
private func shopPage(_ more: [String: Any]) -> [String: Any] {
    ok(["tab": shopTab, "docId": "d1", "url": "https://shop.example/", "title": "Shop"].merging(more) { $1 })
}

private func testBrowserRoundTrip() async throws {
    let fake = try MadeUpExtension { method, params in
        switch method {
        case "snapshot":
            if params["since"] != nil {
                return shopPage(["seq": 2, "delta": true, "removed": ["e2"], "elements": [["id": "e3", "role": "button", "name": "Undo"]]])
            }
            return shopPage(["seq": 1, "text": shopText, "elements": [
                ["id": "e1", "role": "searchbox", "name": "Search", "form": "search"], ["id": "e2", "role": "button", "name": "Add to cart"]
            ]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "tabs": return ok(["tabs": [shopTab, ["id": 8, "url": "https://bank.example/", "title": "Bank", "sensitive": true]]])
        case "click": return ok(["mutated": true])
        case "press": return ok(["submitted": true])
        case "type": return ok(["length": 4])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let browser = try await fake.page()
    try expectEqual(await browser.address(), "https://shop.example/")
    let first = try await browser.read(textChars: 500)
    try expectEqual(first.elements.map(\.id), ["e1", "e2"])
    try expectEqual(first.text, shopText)
    let clicked = try await browser.perform(.click(id: "e2"), on: first)
    try expectEqual(clicked, PageEffect(changed: true))
    let sent = fake.asked("click").first
    try expect(sent?["id"] as? String == "e2" && sent?["docId"] as? String == "d1" && sent?["tabId"] as? Int == 7, "clicked \(sent ?? [:])")
    let second = try await browser.read(textChars: 500)
    try expectEqual(second.elements.map(\.id), ["e1", "e3"])
    try expectEqual(try await browser.tabList().open.map(\.id), [7])

    // The whole lane, with a made-up model.
    let lane = PageLane(browser: browser, model: Says("type e1 \"mugs\"\npress Enter\ndone\n"), ask: { _ in false })
    try expectEqual(await lane.run("Search for mugs"), .worked(answer: nil, steps: ["Type in \u{201C}Search\u{201D}", "Press Enter"]))
    try expectEqual(fake.asked("press").count, 1)
}

private struct Says: QuickModel {
    let name = "Made up"
    let text: String
    init(_ text: String) { self.text = text }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.yield(text); $0.finish() }
    }
}

/// Answers in order, slowly enough to be talked over, and keeps what it was sent.
final class Listener: QuickModel, @unchecked Sendable {
    let name = "Made up"
    private let lock = NSLock()
    private var replies: [String]
    private var asked: [String] = []
    init(_ replies: [String]) { self.replies = replies }
    var prompts: [String] { lock.withLock { asked } }
    func add(_ reply: String) { lock.withLock { replies.append(reply) } }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        let text = lock.withLock { () -> String in
            asked.append(prompt.user)
            return replies.isEmpty ? "done\n" : replies.removeFirst()
        }
        return AsyncThrowingStream { out in
            let task = Task {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { out.yield(text) }
                out.finish()
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

/// The app itself, with made-up speech, page and model.
@MainActor private func testTalkingInPieces() async throws {
    let fake = try MadeUpExtension { method, params in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [
            ["id": "e1", "role": "searchbox", "name": "Search", "form": "search"], ["id": "e2", "role": "link", "name": "Blue mug"],
            ["id": "e3", "role": "link", "name": "Broken"]
        ]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return params["id"] as? String == "e3" ? no("something_new") : ok(["mutated": true])
        case "press": return ok(["submitted": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener(["type e1 \"mugs\"\npress Enter\ndone\n", "click e2\ndone\n", "click e3\ndone\n", "click e2\ndone\n", "click e2\ndone\n", "click e2\ndone\n", "click e2\ndone\n", "click e2\ndone\n", "click e2\ndone\n"])
    let page = try await fake.page()
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    // The listener, made up too: it answers by the last words it was asked about.
    let ears = Ears { said in
        switch said {
        case "And then also open the blue one.": return "add open the blue one"
        case "and open the blue one.": return "add open the blue one"
        case "Then open the blue one again": return "next open the blue one again"
        case "Then open the second result": return "next open the second result"
        case "The red one, not the blue one": return "change Open the red mug"
        default: return "nothing"
        }
    }
    app.practise(page: page, model: model, listener: ears)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        let start = MonotonicClock.nowMs()
        while MonotonicClock.nowMs() - start < 6_000 {
            if ready() {
                if MonotonicClock.nowMs() - start > 1_500 { print("  \(what) took \(Int(MonotonicClock.nowMs() - start)) ms") }
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TestFailure(message: "waited too long: \(what). Asked \(model.prompts.count) times, state \(app.state)")
    }

    // The second half comes while the first is being done.
    app.hear("Find some mugs")
    try await until("first request") { model.prompts.count == 1 }
    app.hear("And then also open the blue one.")
    // Praise in the middle does nothing, and needs no model.
    app.hear("Oh yeah, that's good.")
    try await until("second request") { model.prompts.count == 2 && app.resting }
    try expectEqual(ears.count, 1)
    try expect(app.upNext.isEmpty && app.lastRequest?.contains("good") == false, "praise became a request")
    try expectEqual(fake.asked("click").last?["id"] as? String, "e2")
    // The same when it is said after the task.
    app.hear("Oh yeah, that's good.")
    try await Task.sleep(for: .milliseconds(500))
    try expect(model.prompts.count == 2 && app.resting, "praise after a task became a request")
    // It joins the first, or comes right after it. Either way both halves are known.
    try expect(model.prompts[1].contains("Find some mugs. Also: open the blue one") || model.prompts[1].contains("\"Find some mugs\" (done)"),
               "forgot the first half: \(model.prompts[1].prefix(600))")

    // One that ends unclear doesn't take the waiting one with it, and the next one knows.
    app.hear("Open the broken link")
    try await until("third request") { model.prompts.count == 3 }
    app.hear("Then open the blue one again")
    try await until("fourth request") { model.prompts.count == 4 && app.resting }
    try expect(model.prompts[3].contains("\"Open the broken link\" (not finished)"), String(model.prompts[3].prefix(900)))

    // Stopped with one waiting. Nothing runs until "go on", and then both are known.
    app.hear("Find some red mugs")
    try await until("fifth request") { model.prompts.count == 5 }
    app.hear("Then open the second result")
    try await Task.sleep(for: .milliseconds(100))
    app.stopOrPause()
    try await Task.sleep(for: .milliseconds(700))
    try expect(model.prompts.count == 5 && app.resting, "something ran after a stop")
    app.practise(page: page, model: model, listener: ears)
    app.hear("Go on")
    try await until("going on") { model.prompts.count == 7 && app.resting }
    try expect(model.prompts[5].contains("from the person: Go on with this: Find some red mugs\n") && model.prompts[6].contains("from the person: open the second result\n"), String(model.prompts[5].suffix(300)))

    // The first part starts while the rest is still being said, and is not done twice when the final words come.
    app.hearSoFar("Okay, find some green")
    try await Task.sleep(for: .milliseconds(50))
    try expectEqual(model.prompts.count, 7)
    app.hearSoFar("Okay, find some green mugs and open the")
    try await until("a head start") { model.prompts.count == 8 }
    app.hear("Okay, find some green mugs, and open the blue one.")
    try await until("the rest") { model.prompts.count == 9 && app.resting }
    try expect(model.prompts[7].contains("from the person: find some green mugs\n"), String(model.prompts[7].suffix(300)))
    try expect(model.prompts[8].contains("open the blue one"), String(model.prompts[8].suffix(300)))

    // "Can you open" asks for nothing yet. The rest makes it whole.
    let before = fake.asked("openTab").count
    app.hear("Can you open")
    try await Task.sleep(for: .milliseconds(700))
    try expect(model.prompts.count == 9 && fake.asked("openTab").count == before, "acted on half a sentence")
    // A name that is nowhere in the code. The model knows the address, once.
    model.add("https://zorbly.example/")
    app.hear("Zorbly in my Chrome tab")
    try await until("opening") { fake.asked("openTab").count == before + 1 && app.resting }
    try expectEqual(fake.asked("openTab").last?["url"] as? String, "https://zorbly.example/")
    try expectEqual(model.prompts.count, 10)
    // A correction after it is done is about what was just opened, and the name is known now.
    app.hear("No, I meant in my browser")
    try await until("correcting") { fake.asked("openTab").count == before + 2 && app.resting }
    try expectEqual(model.prompts.count, 10, "a name that was found once needs no model")

    // A clarification reaches the task while its model is still thinking. The old plan is never done.
    let clicks = fake.asked("click").count
    model.add("click e2\ndone\n")
    model.add("click e1\ndone\n")
    app.hear("Pick a nice mug for the kitchen")
    try await until("a task to change") { model.prompts.count == 11 }
    let said = MonotonicClock.nowMs()
    app.hear("The red one, not the blue one")
    try await until("the change") { model.prompts.count == 12 }
    print(String(format: "  A clarification reached the task after %.0f ms, with a made-up listener", MonotonicClock.nowMs() - said))
    try await until("the changed task") { app.resting }
    try expectEqual(fake.asked("click").dropFirst(clicks).compactMap { $0["id"] as? String }, ["e1"])
    try expect(model.prompts[11].contains("Open the red mug"), String(model.prompts[11].suffix(300)))
    // "Stop" doesn't wait for a listener that has gone quiet.
    model.add("click e2\ndone\n")
    app.practise(page: page, model: model, listener: Deaf())
    app.hear("Pick a nice mug for the garden")
    try await until("a task to stop") { model.prompts.count == 13 }
    app.hear("The big one maybe")
    try await Task.sleep(for: .milliseconds(450))
    app.hear("Stop")
    try await until("the stop") { app.resting }
    try await Task.sleep(for: .milliseconds(500))
    try expectEqual(fake.asked("click").count, clicks + 1, "something ran after a stop")
}

@MainActor private func testAsksAndFinishes() async throws {
    let fake = try MadeUpExtension { method, _ in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [["id": "e2", "role": "link", "name": "Blue mug"], ["id": "e5", "role": "link", "name": "Red mug"]]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return ok(["mutated": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener(["say \"How long should it be?\"\ndone\n", "click e2\ndone\n", "click e5\ndone\n"])
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: model)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<600 { if ready() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw TestFailure(message: "waited too long: \(what). Asked \(model.prompts.count) times, waiting \(app.upNext), state \(app.state)")
    }
    app.hear("Set up a call with Dana")
    try await until("the task") { model.prompts.count == 1 }
    app.hear("Then open the red mug")
    try await until("the queue") { app.upNext == ["open the red mug"] }
    try await Task.sleep(for: .milliseconds(1_600))
    try expect(model.prompts.count == 1 && app.upNext == ["open the red mug"], "it went on without an answer")
    app.hear("Thirty minutes")
    try await until("both") { model.prompts.count == 3 && app.resting }
    try expect(model.prompts[1].contains("You ended number 1 with a question") && model.prompts[1].contains("The newest request, from the person: Thirty minutes"), String(model.prompts[1].prefix(900)))
    try expectEqual(fake.asked("click").compactMap { $0["id"] as? String }, ["e2", "e5"])
}

@MainActor private func testStillTalking() async throws {
    let fake = try MadeUpExtension { method, _ in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": "One folder.", "elements": [
            ["id": "e1", "role": "button", "name": "Delete the folder"], ["id": "e2", "role": "button", "name": "Move to the archive"], ["id": "e3", "role": "button", "name": "Rename"],
            ["id": "e4", "role": "textbox", "name": "Name"]
        ]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return ok(["mutated": true])
        case "type": return ok(["length": 4])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener(["type e4 \"Budget\"\nclick e3\ndone\n", "type e4 \"Budget Review\"\nclick e3\ndone\n", "click e1\ndone\n", "click e2\ndone\n", "click e3\ndone\n"])
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    let ears = Ears { $0.hasPrefix("Actually") ? "change Don't delete the folder, move it to the archive" : "nothing" }
    app.practise(page: try await fake.page(), model: model, listener: ears)
    defer { app.setActsWithoutAsking(false) }
    app.setActsWithoutAsking(true)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<800 { if ready() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw TestFailure(message: "waited too long: \(what). Asked \(model.prompts.count) times, state \(app.state)")
    }
    // It begins at the pause. The owner goes on, and is still talking when the model has its answer.
    app.hear("Rename the folder to Budget")
    try await until("a start without waiting") { model.prompts.count == 1 }
    app.hearPause("Review")
    try await Task.sleep(for: .milliseconds(1_100))
    try expectEqual(fake.asked("type").compactMap { $0["text"] as? String }, ["Budget"], "typing doesn't wait")
    try expectEqual(fake.asked("click").count, 0, "it renamed with half a name")
    app.hear("Review")
    try await until("the whole name") { model.prompts.count == 2 && app.resting }
    try expect(model.prompts[1].contains("Rename the folder to Budget Review"), String(model.prompts[1].suffix(400)))
    try expectEqual(ears.count, 0, "that needed no model")
    try expectEqual(fake.asked("type").compactMap { $0["text"] as? String }, ["Budget", "Budget Review"])
    try expectEqual(fake.asked("click").count, 1)
    // The same with something that can't be taken back.
    app.hear("Delete the folder")
    try await until("the second task") { model.prompts.count == 3 }
    app.hearPause("Actually")
    try await Task.sleep(for: .milliseconds(1_100))
    app.hear("Actually don't move it to the archive")
    try await until("the correction") { model.prompts.count == 4 && app.resting }
    try expectEqual(fake.asked("click").compactMap { $0["id"] as? String }, ["e3", "e2"], "it deleted while it was told not to")
    // Nobody says anything more, and nothing is slower.
    let start = MonotonicClock.nowMs()
    app.hear("Rename the folder to Summer")
    try await until("a step") { fake.asked("click").count == 3 }
    let took = MonotonicClock.nowMs() - start
    try expect(took < 1_400, "a request without a word more took \(Int(took)) ms, 700 of them the made-up model")
    try await until("the end") { app.resting }
}

@MainActor private func testLongLine() async throws {
    let fake = try MadeUpExtension { method, _ in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [["id": "e2", "role": "link", "name": "Blue mug"]]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return ok(["mutated": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener(Array(repeating: "click e2\ndone\n", count: 20))
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    let ears = Ears { said in
        switch said {
        case "Make the third one green": return "later 3 look at mug number 3 in green"
        case "I don't need the fifth": return "skip 5"
        case let next where next.hasPrefix("Then "): return "next " + next.dropFirst(5)
        default: return "nothing"
        }
    }
    app.practise(page: try await fake.page(), model: model, listener: ears)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<2_500 { if ready() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw TestFailure(message: "waited too long: \(what). Asked \(model.prompts.count) times, waiting \(app.upNext), state \(app.state)")
    }
    app.setActsWithoutAsking(true)
    app.hear("Look at the blue mug")
    try await until("the first") { model.prompts.count == 1 }
    // All of them are said while the first one is still being thought about, so none has started.
    for number in 1...9 { app.typed("Then look at mug number \(number)") }
    try await until("the line") { app.upNext.count == 9 }
    app.typed("Make the third one green")
    app.typed("I don't need the fifth")
    try await until("the changes") { app.upNext.count == 8 && app.upNext.contains("look at mug number 3 in green") }
    try expect(!app.upNext.contains("look at mug number 5"), "\(app.upNext)")
    try await until("all of them") { model.prompts.count == 9 && app.resting }
    let asked = model.prompts.dropFirst().compactMap { $0.components(separatedBy: "The newest request, from the person: ").last?.components(separatedBy: "\n").first }
    try expectEqual(asked, [1, 2, 3, 4, 6, 7, 8, 9].map { "look at mug number \($0)" + ($0 == 3 ? " in green" : "") })
    try expectEqual(fake.asked("click").count, 9)
    app.setActsWithoutAsking(false)
}

@MainActor private func testHearingInTheApp() async throws {
    let fake = try MadeUpExtension { method, _ in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [["id": "e2", "role": "link", "name": "Blue mug"], ["id": "e5", "role": "link", "name": "Red mug"]]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return ok(["mutated": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener(["click e2\ndone\n", "click e2\ndone\n", "click e5\ndone\n", "not_for_me\n"])
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: model)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<600 { if ready() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw TestFailure(message: "waited too long: \(what). Asked \(model.prompts.count) times, state \(app.state)")
    }
    // Asked at the pause, done only once the words are final, and not asked twice.
    app.hearPause("Show me the nicest blue mug")
    try await until("the early question") { model.prompts.count == 1 }
    try await Task.sleep(for: .milliseconds(900))
    try expectEqual(fake.asked("click").count, 0, "acted before the words were final")
    app.hear("Show me the nicest blue mug")
    try await until("the first request") { app.resting && fake.asked("click").count == 1 }
    try expectEqual(model.prompts.count, 1)
    // They went on talking: what was asked early is never done.
    app.hearPause("Show me the nicest blue mug")
    try await until("the second early question") { model.prompts.count == 2 }
    app.hear("Show me the nicest blue mug, no, the red one")
    try await until("the second request") { app.resting && fake.asked("click").count == 2 }
    try expectEqual(fake.asked("click").last?["id"] as? String, "e5")
    try expectEqual(model.prompts.count, 3)
    // Said to somebody else.
    app.hear("So I told him we would be there at seven")
    try await until("the talk") { model.prompts.count == 4 && app.resting }
    try expectEqual(fake.asked("click").count, 2)
    try expect(app.lastRequest?.contains("seven") == false, "it is remembered as a request")
}

/// Answers by what it is asked, after a while.
private final class Thinks: QuickModel, @unchecked Sendable {
    let name = "Made up"
    private let lock = NSLock()
    private var asked: [String] = []
    private let delayMs: Int
    private let answer: @Sendable (String) -> String
    init(delayMs: Int, _ answer: @escaping @Sendable (String) -> String) { self.delayMs = delayMs; self.answer = answer }
    var prompts: [String] { lock.withLock { asked } }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        lock.withLock { asked.append(prompt.user) }
        return AsyncThrowingStream { out in
            let task = Task {
                try? await Task.sleep(for: .milliseconds(self.delayMs))
                if !Task.isCancelled { out.yield(self.answer(prompt.user) + "\n") }
                out.finish()
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

/// What went wrong in real use: headphones in a shop, the cheapest one, and then "add to my cart". The made-up model is as
/// lazy as the real one was: once it has done something, or was told that a request is done, it says "done".
@MainActor private func testAddToMyCart() async throws {
    let slow = Front()
    let fake = try MadeUpExtension { method, params in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [
            ["id": "e1", "role": "searchbox", "name": "Search", "form": "search"], ["id": "e2", "role": "link", "name": "Cheap headphones"],
            ["id": "e4", "role": "link", "name": "Blue headphones"], ["id": "e5", "role": "button", "name": "Add to cart"]
        ]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return ok(["mutated": true])
        case "press":
            if slow.now == "slow" { Thread.sleep(forTimeInterval: 0.9) }
            return ok(["submitted": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    @Sendable func works(_ prompt: String) -> String {
        let request = prompt.components(separatedBy: "The newest request, from the person: ").last?.components(separatedBy: "\n").first ?? ""
        let cart = request.lowercased().contains("cart"), blue = request.contains("blue")
        if prompt.contains("\"\(request)\" (done)") || prompt.contains("- Click \u{201C}Add to cart") { return "done" }
        if prompt.contains("- Click") { return cart && prompt.contains("not done yet") ? "click e5\ndone" : "done" }
        if blue { return cart ? "click e4\nclick e5\ndone" : "click e4" }
        return !request.contains("headphones") || request.contains("Search") ? "click e5\ndone" : "click e2"
    }
    // The listener writes the whole request, from the one it was given.
    @Sendable func sorts(_ prompt: String) -> String {
        let task = prompt.components(separatedBy: "in the person's words: ").last?.components(separatedBy: "\n").first ?? ""
        let said = prompt.components(separatedBy: "Just said: \"").last?.components(separatedBy: "\"").first ?? ""
        return said.contains("blue") ? "change " + task.replacingOccurrences(of: "cheapest", with: "blue") : said.contains("cart") ? "change \(task) and add to my cart" : "nothing"
    }
    let page = try await fake.page()
    func clicks(from start: Int) -> [String] { fake.asked("click").dropFirst(start).compactMap { $0["id"] as? String } }

    /// The words are held for about 350 ms, in case more follows, and then sorted for `sortMs`. `at`: true when they are said.
    func tell(_ moment: String, _ request: String, then words: [String], wants: [String], thinkMs: Int = 900, sortMs: Int = 120, at ready: (Thinks, Int) -> Bool) async throws {
        let model = Thinks(delayMs: thinkMs, works), ears = Thinks(delayMs: sortMs, sorts)
        let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
        app.practise(page: page, model: model, listener: ears, thinker: model)
        let before = fake.asked("click").count, presses = fake.asked("press").count
        app.hear(request)
        for _ in 0..<1_500 where !(ready(model, presses) || moment == "right after" && app.resting) { try await Task.sleep(for: .milliseconds(2)) }
        for one in words { app.hear(one) }
        try await Task.sleep(for: .milliseconds(30))
        for _ in 0..<1_500 where !app.resting { try await Task.sleep(for: .milliseconds(5)) }
        let got = clicks(from: before)
        try expect(got == wants, "\(moment): clicked \(got), not \(wants). Asked \(model.prompts.count) times, state \(app.state). Last: \(model.prompts.last?.suffix(500) ?? "")")
        app.stopOrPause()
    }
    var wrong: [String] = []
    func check(_ work: () async throws -> Void) async { do { try await work() } catch { wrong.append("\((error as? TestFailure)?.message ?? "\(error)")") } }
    let cart = ["Add to my cart."]
    // Its model is looking at the page again, after the first click.
    await check { try await tell("while it works", "Pick the cheapest headphones", then: cart, wants: ["e2", "e5"]) { model, _ in model.prompts.count == 2 } }
    // The words are still being sorted when the task ends.
    await check { try await tell("just as it finishes", "Pick the cheapest headphones", then: cart, wants: ["e2", "e5"], thinkMs: 420) { model, _ in model.prompts.count == 2 } }
    await check { try await tell("right after", "Pick the cheapest headphones", then: cart, wants: ["e2", "e5"], thinkMs: 100) { _, _ in false } }
    await check { try await tell("during a big job", "Compare these headphones and pick the cheapest", then: cart, wants: ["e2", "e5"]) { model, _ in model.prompts.count == 2 } }
    await check { try await tell("two remarks at once", "Pick the cheapest headphones", then: ["The blue one", "Add to my cart."], wants: ["e4", "e5"], sortMs: 450) { model, _ in model.prompts.count == 1 } }
    // An exact command has no model and reads no inbox.
    slow.now = "slow"
    await check { try await tell("during a search", "Search for headphones", then: cart, wants: ["e5"], thinkMs: 100) { _, presses in fake.asked("press").count == presses + 1 } }
    try expect(wrong.isEmpty, "\n  " + wrong.joined(separator: "\n  "))
}

/// "No, do this instead" ends the task. What is said right after it still counts, and a "hold on" with nothing running is no request.
@MainActor private func testInsteadInTheApp() async throws {
    let fake = try MadeUpExtension { method, _ in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [
            ["id": "e2", "role": "link", "name": "Red mug"], ["id": "e4", "role": "link", "name": "Blue mug"], ["id": "e5", "role": "link", "name": "Green mug"]
        ]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "click": return ok(["mutated": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Thinks(delayMs: 500) { prompt in
        let request = prompt.components(separatedBy: "The newest request, from the person: ").last?.components(separatedBy: "\n").first ?? ""
        return request.contains("blue") ? "click e4\ndone" : request.contains("green") ? "click e5\ndone" : "click e2\ndone"
    }
    let ears = Ears { said in said.contains("blue") ? "instead pick the blue mug" : said.contains("green") ? "next pick the green mug" : "nothing" }
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: model, listener: ears)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<1_200 { if ready() { return }; try await Task.sleep(for: .milliseconds(5)) }
        throw TestFailure(message: "waited too long: \(what), state \(app.state)")
    }
    app.hear("Hold on a second")
    try await Task.sleep(for: .milliseconds(500))
    try expect(model.prompts.isEmpty && app.resting, "\"hold on\" became a request")
    app.hear("Pick the red mug")
    try await until("the first task") { model.prompts.count == 1 }
    app.hear("No, pick the blue mug, forget the red one")
    try await until("the listener") { ears.count == 1 }
    app.hearSoFar("And after that")
    try await Task.sleep(for: .milliseconds(150))
    app.hear("And after that pick the green mug too")
    try await until("both") { fake.asked("click").count >= 2 && app.resting }
    try expectEqual(fake.asked("click").compactMap { $0["id"] as? String }, ["e4", "e5"])
    // Words that aren't for the task change nothing, and there is no line about them.
    app.hear("Pick the red mug")
    try await until("the third task") { model.prompts.count == 4 }
    app.hear("My sister made dinner for everybody yesterday")
    try await until("the red one") { app.resting }
    try expect(app.ambientToast == nil, "it talks about words that weren't for it: \(app.ambientToast ?? "")")
    try expectEqual(fake.asked("click").count, 3)
}

/// Many sites answer with another address than the one that was opened. The next request must not wait for the first one.
@MainActor private func testSiteThatSendsYouOn() async throws {
    let front = Front()
    let fake = try MadeUpExtension { method, _ in
        let tab: [String: Any] = ["id": 8, "url": front.now, "title": "Made up", "active": true]
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [["id": "e1", "role": "searchbox", "name": "Search", "form": "search"], ["id": "e2", "role": "link", "name": "Blue mug"]]])
        case "state": return ok(["tab": tab, "window": ["focused": true]])
        case "tabs": return ok(["tabs": [shopTab, ["id": 8, "url": "https://plimble.example/", "title": "Plimble"]]])
        case "switchTab": front.now = "https://www.another-name.example/welcome"; return ok([:])
        case "press": return ok(["submitted": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: Listener([]))
    app.hear("Open Plimble")
    for _ in 0..<1_000 where fake.asked("switchTab").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    let opened = MonotonicClock.nowMs()
    app.hear("Search for mugs")
    for _ in 0..<2_000 where fake.asked("press").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    let waited = MonotonicClock.nowMs() - opened
    try expect(fake.asked("press").count == 1 && waited < 1_500, "the next request waited \(Int(waited)) ms")
    print(String(format: "  A site that sends you on: the next request was done %.0f ms after it opened", waited))
}

/// Never answers.
private struct Deaf: QuickModel {
    let name = "deaf"
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { _ in } }
}

/// "Open Amazon and then look up Panasonic headphones", with a made-up site. No model and no listener for either half.
@MainActor private func testOpensWhileTalking() async throws {
    let fake = try MadeUpExtension { method, params in
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [["id": "e1", "role": "searchbox", "name": "Search", "form": "search"], ["id": "e2", "role": "link", "name": "Blue mug"]]])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "tabs": return ok(["tabs": [shopTab, ["id": 8, "url": "https://zorbly.example/", "title": "Zorbly"]]])
        case "press": return ok(["submitted": true])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener([]), ears = Ears { _ in "nothing" }
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: model, listener: ears)
    let start = MonotonicClock.nowMs()
    app.hearSoFar("Open Zorbly and then")
    for _ in 0..<1_000 where fake.asked("switchTab").isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    try expectEqual(fake.asked("switchTab").count, 1, "didn't open while they were talking")
    print(String(format: "  Open a site: %.0f ms after \"and then\", while still talking", MonotonicClock.nowMs() - start))
    try expect(fake.asked("type").isEmpty, "guessed what they would look up")
    app.hearSoFar("Open Zorbly and then look up Panasonic")
    app.hear("Open Zorbly and then look up Panasonic headphones.")
    for _ in 0..<1_000 where fake.asked("press").isEmpty || !app.resting { try await Task.sleep(for: .milliseconds(5)) }
    try expectEqual(fake.asked("switchTab").count, 1, "opened twice")
    try expectEqual(fake.asked("type").map { $0["text"] as? String ?? "" }, ["Panasonic headphones"])
    try expectEqual(fake.asked("press").count, 1)
    try expect(model.prompts.isEmpty && ears.count == 0, "asked a model")
}

/// Which page is in front, as far as the made-up browser says.
private final class Front: @unchecked Sendable {
    private let lock = NSLock()
    private var address = "https://shop.example/"
    var now: String { get { lock.withLock { address } } set { lock.withLock { address = newValue } } }
}

/// A site nobody wrote into the code. It is opened, searched once, and after that its results open in one step.
@MainActor private func testLearnsASearchInTheApp() async throws {
    let front = Front()
    let fake = try MadeUpExtension { method, params in
        let tab: [String: Any] = ["id": 8, "url": front.now, "title": "Made up", "active": true]
        switch method {
        case "snapshot": return shopPage(["seq": 1, "text": shopText, "elements": [["id": "e1", "role": "searchbox", "name": "Search", "form": "search"], ["id": "e2", "role": "link", "name": "Blue mug"]]])
        case "state": return ok(["tab": tab, "window": ["focused": true]])
        case "tabs": return ok(["tabs": [shopTab, ["id": 8, "url": "https://www.quibbly.example/", "title": "Quibbly"]]])
        case "switchTab": front.now = "https://www.quibbly.example/"; return ok([:])
        case "press": front.now = "https://www.quibbly.example/find?visit=77&q=red+mugs"; return ok(["submitted": true])
        case "openTab": front.now = params["url"] as? String ?? ""; return ok(["tabId": 9])
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener([])
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: model)
    func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<1_000 { if ready() { return }; try await Task.sleep(for: .milliseconds(5)) }
        throw TestFailure(message: "waited too long: \(what), state \(app.state)")
    }
    app.hear("Open Quibbly")
    try await until("the site") { fake.asked("switchTab").count == 1 && app.resting }
    app.hear("Search for red mugs")
    try await until("the first search") { fake.asked("press").count == 1 && app.resting }
    // It is learned beside everything else, once the page is there.
    try await until("the results page") { !fake.asked("waitSettled").isEmpty }
    try await Task.sleep(for: .milliseconds(150))
    front.now = "https://shop.example/"
    app.hear("Look up blue mugs on Quibbly")
    try await until("the results") { fake.asked("openTab").count == 1 && app.resting }
    try expectEqual(fake.asked("openTab").first?["url"] as? String, "https://www.quibbly.example/find?q=blue%20mugs")
    try expectEqual(fake.asked("switchTab").count, 1, "went by the front page again")
    // The web, with the browser's own search engine.
    app.hear("Google red teapots")
    try await until("the web search") { fake.asked("search").count == 1 && app.resting }
    try expectEqual(fake.asked("search").first?["text"] as? String, "red teapots")
    try expectEqual(fake.asked("openTab").count, 1, "an address from the code")
    // Two separate utterances through the app, without a wake word or a model.
    app.hear("Go to zrillian.example")
    try await until("the spoken address") { fake.asked("openTab").count == 2 && app.resting }
    app.hear("No, with an O.")
    try await until("the corrected address") { fake.asked("openTab").count == 3 && app.resting }
    try expectEqual(fake.asked("openTab").last?["url"] as? String, "https://zrillion.example")
    try expect(model.prompts.isEmpty, "asked a model")
}

/// The whole way in the app: speech, router, one question, one call to the browser.
@MainActor private func testCloseTabsInTheApp() async throws {
    nonisolated(unsafe) let tabs: [[String: Any]] = [shopTab.merging(["shown": true, "windowId": 1, "index": 0, "idleMs": 0]) { $1 }]
        + (1...20).map { ["id": 100 + $0, "url": "https://site\($0).example/", "title": "Page \($0)", "active": false, "shown": false, "windowId": 1, "index": $0, "idleMs": 9e6] as [String: Any] }
    let fake = try MadeUpExtension { method, params in
        switch method {
        case "tabs": return ok(["tabs": tabs, "privateTabs": 0])
        case "state": return ok(["tab": shopTab, "window": ["focused": true]])
        case "unsavedTabs": return ok(["tabIds": []])
        case "closeTabs": return ok(["closed": (params["tabIds"] as? [Int] ?? []).map { ["id": $0, "url": "https://site.example/\($0)", "title": "x"] as [String: Any] }, "stayed": []])
        case "openTabs": return ok(["tabIds": [1]])
        // The page in front never comes to rest.
        case "waitSettled", "snapshot": return nil
        default: return ok([:])
        }
    }
    defer { fake.end() }
    let model = Listener([])
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.practise(page: try await fake.page(), model: model)
    let start = MonotonicClock.nowMs()
    app.hear("Okay, close my inactive tabs")
    for _ in 0..<500 where app.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(5)) }
    let asked = MonotonicClock.nowMs()
    guard let question = app.pendingConfirmation else { throw TestFailure(message: "never asked, state \(app.state)") }
    try expect(question.riskReason.contains("20 tabs"), question.riskReason)
    app.respondToConfirmation(approved: true)
    for _ in 0..<500 where !app.resting { try await Task.sleep(for: .milliseconds(5)) }
    let done = MonotonicClock.nowMs()
    try expectEqual(fake.asked("closeTabs").count, 1)
    try expectEqual((fake.asked("closeTabs").first?["tabIds"] as? [Int])?.count, 20)
    try expect(fake.asked("snapshot").isEmpty && fake.asked("waitSettled").isEmpty && model.prompts.isEmpty, "waited for the page or a model")
    print(String(format: "  Close 20 tabs in the app: question after %.0f ms, done %.0f ms after the yes", asked - start, done - asked))
    app.hear("Bring back my tabs")
    for _ in 0..<500 where fake.asked("openTabs").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    try expectEqual((fake.asked("openTabs").first?["tabs"] as? [Any])?.count, 20)
    for _ in 0..<500 where !app.resting { try await Task.sleep(for: .milliseconds(5)) }
    // "Close tab" goes at the first short pause, through the browser and not with the keys, and only once.
    let one = MonotonicClock.nowMs()
    app.hearSoFar("Close tab", paused: true)
    for _ in 0..<500 where fake.asked("closeTabs").count < 2 { try await Task.sleep(for: .milliseconds(2)) }
    print(String(format: "  Close tab: %.0f ms after the first short pause", MonotonicClock.nowMs() - one))
    app.hear("Close tab.")
    for _ in 0..<500 where !app.resting { try await Task.sleep(for: .milliseconds(5)) }
    try expectEqual(fake.asked("closeTabs").count, 2)
    try expectEqual(fake.asked("closeTabs").last?["tabIds"] as? [Int], [shopTab["id"] as? Int ?? -1])
    try expect(app.pendingConfirmation == nil && model.prompts.isEmpty)
    // The question about many tabs comes while the sentence ends. A "yes" in that same sentence doesn't answer it.
    app.hearSoFar("Close my inactive tabs", paused: true)
    try await Task.sleep(for: .milliseconds(60))
    try expect(app.pendingConfirmation == nil, "\"except this one\" may follow")
    app.hearSoFar("Close my inactive tabs", paused: true, settled: true)
    for _ in 0..<500 where app.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(5)) }
    try expect(app.pendingConfirmation != nil, "never asked early")
    app.hear("Close my inactive tabs.")
    try await Task.sleep(for: .milliseconds(100))
    try expect(app.pendingConfirmation != nil && fake.asked("closeTabs").count == 2, "asked twice, or closed without a yes")
    app.stopOrPause()
}

/// Scripts in the Mac's own JavaScript. The language itself is also tested in Node, in script.test.mjs.
private func testScriptsOnTheMac() async throws {
    let runner = JavaScriptRunner(limitSeconds: 0.3)
    actor Calls { var all: [String] = []; func add(_ call: String) { all.append(call) } }
    let calls = Calls()
    let tabs = #"{"ok":true,"value":[{"id":1,"front":true,"minutes":0},{"id":2,"front":false,"minutes":90},{"id":3,"front":false,"minutes":5}]}"#
    @Sendable func call(_ name: String, _ input: String) async -> String {
        await calls.add("\(name) \(input)")
        return name == "tabs" ? tabs : #"{"ok":true,"value":null}"#
    }
    try expectEqual(await runner.run("closeTabs(tabs().filter(t => !t.front))", call: call), .value(nil))
    try expectEqual(await calls.all, ["tabs []", "closeTabs [[2,3]]"])
    try expectEqual(await runner.run("tabs().length", call: call), .value("3"))
    guard case .failed = await runner.run("closeTabs(", call: call) else { throw TestFailure(message: "half a script ran") }
    // One that never ends is stopped, and so is one that waits for ever.
    let start = MonotonicClock.nowMs()
    guard case .failed = await runner.run("while (true) {}", call: call) else { throw TestFailure(message: "ran for ever") }
    try expect(MonotonicClock.nowMs() - start < 2_000, "took \(MonotonicClock.nowMs() - start) ms")
    let slow = Task { await runner.run("for (;;) { mute([1]) }") { _, _ in try? await Task.sleep(for: .milliseconds(20)); return #"{"ok":true}"# } }
    try await Task.sleep(for: .milliseconds(100))
    let stop = MonotonicClock.nowMs()
    slow.cancel()
    try expectEqual(await slow.value, .stopped)
    try expect(MonotonicClock.nowMs() - stop < 300, "a stop took \(MonotonicClock.nowMs() - stop) ms")
}

/// Answers the listener's question by what was said last.
private final class Ears: QuickModel, @unchecked Sendable {
    let name = "made-up ears"
    private let lock = NSLock()
    private var asked = 0
    private let answer: @Sendable (String) -> String
    init(_ answer: @escaping @Sendable (String) -> String) { self.answer = answer }
    var count: Int { lock.withLock { asked } }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        lock.withLock { asked += 1 }
        let said = prompt.user.components(separatedBy: "Just said: \"").last?.components(separatedBy: "\"\nYour one line:").first ?? ""
        return AsyncThrowingStream { out in out.yield(answer(said) + "\n"); out.finish() }
    }
}

private func testBrowserErrors() async throws {
    let fake = try MadeUpExtension { method, params in
        if method == "snapshot" { return params["maxElements"] == nil ? nil : no("sensitive_site") }
        return no(params["id"] as? String ?? "internal")
    }
    defer { fake.end() }
    let browser = try await fake.page()
    func error(_ work: () async throws -> Void) async -> PageBrowserError? {
        do { try await work(); return nil } catch { return error as? PageBrowserError }
    }
    try expectEqual(await error { _ = try await browser.read(textChars: 0) }, .sensitiveSite)
    let page = PageSnapshot(tabID: 7, docID: "d1", url: "https://shop.example/", title: "", elements: [])
    let table: [(String, PageBrowserError)] = [
        ("stale_element", .stale), ("sensitive_site", .sensitiveSite), ("restricted_page", .unavailable), ("disabled", .refused("it is turned off")),
        ("password_field", .refused("I never use password or card fields")), ("timeout", .unsure), ("something_new", .unsure)
    ]
    for (code, wanted) in table {
        let got = await error { _ = try await browser.perform(.type(id: code, text: "x"), on: page) }
        try expectEqual(got, wanted)
        try expect(!"\(got as Any)".contains("SECRET"), "the page's words came through")
    }
    // A click that left the page did what it was for.
    try expectEqual(try await browser.perform(.click(id: "navigated"), on: page), PageEffect(changed: true, newPage: true))
}

private func testBrowserConnections() async throws {
    let stranger = try MadeUpExtension(origin: "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/") { _, _ in ok([:]) }
    defer { stranger.end() }
    try await Task.sleep(for: .milliseconds(300))
    try expect(stranger.bridge.ready().isEmpty && stranger.asked("hello").isEmpty, "let a stranger in")

    // The browser quits while a click is under way: nobody knows whether it happened.
    let fake = try MadeUpExtension { method, _ in method == "click" ? nil : ok([:]) }
    defer { fake.end() }
    let browser = try await fake.page()
    let page = PageSnapshot(tabID: 7, docID: "d1", url: "", title: "", elements: [])
    let click = Task { try await browser.perform(.click(id: "e1"), on: page) }
    while fake.asked("click").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    fake.quit()
    do {
        _ = try await click.value
        throw TestFailure(message: "a lost click counted as done")
    } catch PageBrowserError.unsure { }
    for _ in 0..<100 where !fake.bridge.ready().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try expect(fake.bridge.ready().isEmpty, "still says connected")
}

private func testBrowserHostProgram() async throws {
    let host = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("skybreak-browser-host")
    try expect(FileManager.default.isExecutableFile(atPath: host.path), "not built: \(host.path)")
    func run(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = host
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = [BridgeSocket.pathEnvironmentKey: "/tmp/skybreak-none/s.sock"]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    try expectEqual(try run([]), 2)
    try expectEqual(try run(["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"]), 2)
    try expectEqual(try run([BrowserBridgeProtocol.origin]), 0)
}

private func testQuickModelStreams() async throws {
    let claude = [
        "event: content_block_delta", #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"click"}}"#, "",
        #"data: {"type":"ping"}"#, #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":" e4\n"}}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#
    ]
    try expectEqual(try claude.compactMap { try QuickHTTP.text(fromLine: $0, with: ClaudeAPIQuickModel.text) }.joined(), "click e4\n")
    for reason in ["refusal", "max_tokens"] {
        do {
            _ = try QuickHTTP.text(fromLine: #"data: {"type":"message_delta","delta":{"stop_reason":""# + reason + #""}}"#, with: ClaudeAPIQuickModel.text)
            throw TestFailure(message: "\(reason) looked finished")
        } catch is QuickModelError { }
    }
    let cerebras = [#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#, #"data: {"choices":[{"delta":{"content":"done\n"}}]}"#, "data: [DONE]"]
    try expectEqual(try cerebras.compactMap { try QuickHTTP.text(fromLine: $0, with: CerebrasQuickModel.text) }.joined(), "done\n")

    // Without a key nothing is sent.
    let prompt = QuickPrompt(system: "s", user: "u", continues: false)
    var models: [any QuickModel] = [ClaudeAPIQuickModel(key: { nil }), CerebrasQuickModel(key: { nil })]
    for service in KeyQuickModel.Service.allCases { models.append(KeyQuickModel(service, key: { nil })) }
    for model in models {
        do {
            for try await _ in model.reply(to: prompt) { }
            throw TestFailure(message: "\(model.name) worked without a key")
        } catch { try expectEqual(error as? QuickModelError, .noKey) }
    }
}

private func testModelDefaults() async throws {
    let prompt = QuickPrompt(system: "s", user: "u", continues: false)
    func body(_ model: KeyQuickModel) throws -> [String: Any] {
        let request = try model.request(prompt, key: "made-up")
        try expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer made-up")
        return try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
    }
    let luna = try body(KeyQuickModel(.openAI)), helium = try body(KeyQuickModel(.gemini)), router = try body(KeyQuickModel(.openRouter))
    try expectEqual(luna["model"] as? String, "gpt-6-luna")
    try expectEqual(luna["reasoning_effort"] as? String, "low")
    try expect(luna["temperature"] == nil, "GPT-6 refuses a temperature")
    try expectEqual(helium["reasoning_effort"] as? String, "minimal")
    try expectEqual(try body(KeyQuickModel(.gemini, model: "gemini-4-neon"))["reasoning_effort"] as? String, "low")
    try expectEqual((router["reasoning"] as? [String: String])?["effort"], "none")
    try expectEqual(try KeyQuickModel(.gemini).request(prompt, key: "k").url?.host, "generativelanguage.googleapis.com")

    // The page's text stays with the company of the agent.
    for (agent, choice) in [("claude-subscription", WebPages.Choice.claudeCode), ("codex-subscription", .chatGPT), ("openai-api", .openAI), ("anthropic-api", .claudeAPI),
                            ("gemini-api", .gemini), ("openrouter-api", .openRouter), (OpenCodeGoProvider.id, .openCodeGo), ("acp-cursor", .off), ("acp-custom", .off)] {
        try expectEqual(WebPages.Choice(agent: agent), choice, agent)
    }
}

private func testCodexChanges() async throws {
    let ways = CodexLaunch.ways(features: "shell_tool  stable  true\npets  removed  false\nnew_thing  stable  true\n",
                                servers: #"[{"name":"mine","enabled":true},{"name":"odd.name"}]"#, reasoningEffort: "low")
    try expectEqual(ways.last, ["app-server", "--disable", "shell_tool"], "only switches it has")
    try expect(ways[0].contains("mcp_servers.mine.enabled=false") && !ways[0].contains { $0.contains("odd") || $0.contains("pets") || $0.contains("new_thing") }, "\(ways[0])")
    try expectEqual(CodexLaunch.ways(features: "", servers: "", reasoningEffort: "low").last, ["app-server"], "it doesn't say what it has")
    // One it refuses costs only that one.
    let less = CodexLaunch.ways(features: "", servers: #"[{"name":"mine"},{"name":"plugged"}]"#, reasoningEffort: "low", refused: ["mcp_servers.plugged.enabled=false"])
    try expect(less[0].contains("mcp_servers.mine.enabled=false") && less[0].contains("notify=[]") && !less[0].contains { $0.contains("plugged") }, "\(less[0])")
    // Its own list of models, without the tools that come with each one, and first of all ways.
    let models = CodexLaunch.onlyAnswers(#"{"models":[{"slug":"gpt-6-luna","tool_mode":"code_mode_only","shell_type":"unified_exec","context_window":9}]}"#)
    let kept = (models.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["models"] as? [[String: Any]]
    try expect(kept?.first?["tool_mode"] as? String == "direct" && kept?.first?["shell_type"] as? String == "disabled" && kept?.first?["context_window"] as? Int == 9, "\(kept ?? [])")
    try expect(kept?.first?.count == 4, "something was added that this version may not know")
    try expect(CodexLaunch.onlyAnswers("error") == nil && CodexLaunch.onlyAnswers(#"{"models":[]}"#) == nil, "that isn't a list")
    let listed = CodexLaunch.ways(features: "", servers: "", models: "/a b/list.json", reasoningEffort: "low")
    try expect(listed.count == 4 && listed[0].contains("model_catalog_json=\"/a b/list.json\"") && listed[1].contains("model_catalog_json=\"/a b/list.json\"") && !listed[2].contains { $0.contains("catalog") }, "\(listed)")

    // Stands in for a newer `codex`: it quits at a setting it no longer has, it stumbles once in the middle of an answer,
    // and this account doesn't have the small model.
    let script = """
    #!/usr/bin/env python3
    import sys, json
    arguments = sys.argv[1:]
    if arguments == ["features", "list"]: print("shell_tool  stable  true"); sys.exit(0)
    if arguments[:2] == ["mcp", "list"]: print("[]"); sys.exit(0)
    if arguments != ["app-server", "--disable", "shell_tool"]: sys.exit("unknown configuration field")
    model = ""
    def out(message): print(json.dumps(message), flush=True)
    for line in sys.stdin:
        message = json.loads(line)
        method, params, number = message.get("method"), message.get("params", {}), message.get("id")
        if method == "initialize": out({"id": number, "result": {}})
        elif method == "thread/start":
            model = params["model"]
            out({"id": number, "result": {"thread": {"id": "t"}}})
        elif method == "turn/start":
            here = {"threadId": "t", "turnId": "u"}
            out({"id": number, "result": {"turn": {"id": "u"}}})
            if "luna" in model:
                out({"method": "error", "params": {**here, "willRetry": False, "error": {"message": "The model is not supported with this account."}}})
                continue
            out({"method": "item/agentMessage/delta", "params": {**here, "delta": "click e3\\n"}})
            out({"method": "error", "params": {**here, "willRetry": True, "error": {"message": "Reconnecting"}}})
            if params["input"][0]["text"] == "tool":
                # Make sure the turn ID is known before it is interrupted. The next thread reuses it.
                import time
                time.sleep(0.05)
                out({"method": "item/started", "params": {**here, "item": {"type": "mcpToolCall"}}})
            out({"method": "item/agentMessage/delta", "params": {**here, "delta": "done"}})
            out({"method": "turn/completed", "params": {"threadId": "t", "turn": {"id": "u", "status": "completed"}}})
    """
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
    try script.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    defer { try? FileManager.default.removeItem(at: file) }
    let model = CodexQuickModel(path: file.path, system: "be quick")
    func ask(_ words: String) async throws -> String {
        var all = ""
        for try await piece in model.reply(to: QuickPrompt(system: "", user: words, continues: false)) { all += piece }
        return all
    }
    // Warming up and the first question at the same time.
    let warming = Task { await model.warmUp() }
    try expectEqual(try await ask("go"), "click e3\ndone")
    await warming.value
    do {
        _ = try await ask("tool")
        throw TestFailure(message: "it used a tool, and that went through")
    } catch is QuickModelError { }
    try expectEqual(try await ask("again"), "click e3\ndone", "one bad answer ended it")
}

private func testCodexQuickModel() async throws {
    // Stands in for `codex app-server`: says which process and which conversation it is, how many messages that one has had, and the last word.
    // "slow" goes on until it is interrupted, and still says something afterwards. "bad" fails halfway.
    let script = """
    import sys, json, os, threading, time
    threads, turns, stopped = 0, 0, set()
    counts = {}
    lock = threading.Lock()
    def out(message):
        with lock: print(json.dumps(message), flush=True)
    def tell(method, thread, turn, **more): out({"method": method, "params": {"threadId": thread, "turnId": turn, **more}})
    def work(thread, turn, words):
        last = words.split("newest request, from the person: ")[-1].split()[0]
        for piece in ["%d/%s " % (os.getpid(), thread), "%d " % counts[thread], last]: tell("item/agentMessage/delta", thread, turn, delta=piece)
        while last == "slow" and turn not in stopped:
            tell("item/agentMessage/delta", thread, turn, delta=" OLD")
            time.sleep(0.02)
        if last == "slow":
            time.sleep(0.3)
            tell("item/agentMessage/delta", thread, turn, delta=" OLD")
        out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": turn, "status": "failed" if last == "bad" else "interrupted" if last == "slow" else "completed"}}})
    for line in sys.stdin:
        message = json.loads(line)
        method, params, number = message.get("method"), message.get("params", {}), message.get("id")
        if method == "initialize": out({"id": number, "result": {}})
        elif method == "thread/start":
            assert params["baseInstructions"] == "be quick" and params["model"] == "gpt-6-luna"
            threads += 1
            counts["t%d" % threads] = 0
            out({"id": number, "result": {"thread": {"id": "t%d" % threads}}})
        elif method == "turn/start":
            turns += 1
            counts[params["threadId"]] += 1
            out({"id": number, "result": {"turn": {"id": "turn%d" % turns}}})
            threading.Thread(target=work, args=(params["threadId"], "turn%d" % turns, params["input"][0]["text"]), daemon=True).start()
        elif method == "turn/interrupt":
            stopped.add(params["turnId"])
            out({"id": number, "result": {}})
    """
    let model = CodexQuickModel(path: CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3", arguments: ["-u", "-c", script], system: "be quick")
    let page = PageSnapshot(tabID: 1, docID: "d1", url: "https://shop.example/", title: "Shop", elements: [])
    func prompt(_ text: String) -> QuickPrompt {
        QuickPrompt(system: "", user: QuickPromptBuilder.user(request: text, page: page, tabs: [], history: []), continues: false,
                    look: QuickLook(request: text, added: nil, page: page, tabs: [], history: [], talk: Conversation(), id: 1))
    }
    func ask(_ prompt: QuickPrompt) async throws -> [String] {
        var all = ""
        for try await piece in model.reply(to: prompt) { all += piece }
        await model.finished()
        return all.split(separator: " ").map(String.init)
    }
    await model.warmUp()
    let first = try await ask(prompt("one"))
    try expectEqual(Array(first.dropFirst()), ["1", "one"])
    try expectEqual(try await ask(prompt("two")), [first[0], "2", "two"], "not the same conversation")

    // A stop in the middle: the program stays, and not one old word gets into the next answer.
    let start = MonotonicClock.nowMs()
    let talking = Task { for try await piece in model.reply(to: prompt("slow")) where piece == " OLD" { return } }
    try await talking.value
    try expect(MonotonicClock.nowMs() - start < 1_000, "a stop waited for the model")
    let after = try await ask(prompt("three"))
    try expect(after[0] != first[0] && after[0].split(separator: "/")[0] == first[0].split(separator: "/")[0] && Array(after.dropFirst()) == ["1", "three"], "\(after)")

    // Half an answer is not an answer, and the next one starts clean.
    do {
        _ = try await ask(prompt("bad"))
        throw TestFailure(message: "a failed answer looked finished")
    } catch is QuickModelError { }
    try expectEqual(Array(try await ask(prompt("four")).dropFirst()), ["1", "four"])
    // The test in Settings stands alone, every time.
    let alone = QuickPrompt(system: "", user: "five", continues: false)
    let (a, b) = (try await ask(alone), try await ask(alone))
    try expect(a[0] != b[0] && a[1] == "1" && b[1] == "1", "\(a) \(b)")
}

private func testClaudeCodeQuickModel() async throws {
    // Stands in for Claude Code: says which process it is, how many messages it has had, and the last word it was sent.
    // "slow" goes on talking until it is interrupted. "deaf" doesn't even listen to that.
    let script = """
    import sys, json, os, time, threading, queue
    waiting, stop = queue.Queue(), threading.Event()
    def read():
        for line in sys.stdin:
            message = json.loads(line)
            if message["type"] == "control_request": stop.set()
            else: waiting.put(message["message"]["content"][0]["text"])
        os._exit(0)
    threading.Thread(target=read, daemon=True).start()
    def say(piece): print(json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": piece}}}), flush=True)
    count = 0
    while True:
        words = waiting.get()
        count += 1
        last = words.split("newest request, from the person: ")[-1].split()[0]
        for piece in ["%d " % os.getpid(), "%d " % count, last]: say(piece)
        stop.clear()
        while (last == "slow" and not stop.is_set()) or last == "deaf":
            say(" OLD")
            time.sleep(0.02)
        if last == "slow": say(" OLD")
        print(json.dumps({"type": "result", "is_error": last == "bad", "result": "x"}), flush=True)
    """
    let model = ClaudeCodeQuickModel(path: CancellableProcess.findExecutable("python3") ?? "/usr/bin/python3", arguments: ["-u", "-c", script])
    let page = PageSnapshot(tabID: 1, docID: "d1", url: "https://shop.example/", title: "Shop", elements: [])
    func prompt(_ text: String) -> QuickPrompt {
        let whole = QuickPromptBuilder.user(request: text, page: page, tabs: [], history: [])
        return QuickPrompt(system: "", user: whole, continues: false,
                           look: QuickLook(request: text, added: nil, page: page, tabs: [], history: [], talk: Conversation(), id: 1))
    }
    func ask(_ prompt: QuickPrompt) async throws -> [String] {
        var all = ""
        for try await piece in model.reply(to: prompt) { all += piece }
        await model.finished()
        return all.split(separator: " ").map(String.init)
    }
    await model.warmUp()
    let first = try await ask(prompt("one"))
    try expectEqual(Array(first.dropFirst()), ["1", "one"])
    try expectEqual(try await ask(prompt("two")), [first[0], "2", "two"], "not the same session")

    // A stop in the middle: over at once for the owner, the program stays, and not one old word comes through.
    func stopHalfway(_ word: String) async throws {
        let talking = Task { for try await piece in model.reply(to: prompt(word)) where piece == " OLD" { return } }
        try await talking.value
    }
    let start = MonotonicClock.nowMs()
    try await stopHalfway("slow")
    try expect(MonotonicClock.nowMs() - start < 1_000, "a stop waited for the model")
    try expectEqual(try await ask(prompt("three")), [first[0], "4", "three"])
    // One that ignores a stop is ended, and the next request gets a fresh one.
    try await stopHalfway("deaf")
    try await Task.sleep(for: .milliseconds(2_000))
    let fresh = try await ask(prompt("four"))
    try expect(fresh[0] != first[0] && Array(fresh.dropFirst()) == ["1", "four"], "\(fresh)")

    // A failed answer is not an answer.
    do {
        _ = try await ask(prompt("bad"))
        throw TestFailure(message: "a failed answer looked finished")
    } catch is QuickModelError { }
    // The test in Settings stands alone, every time.
    let alone = QuickPrompt(system: "", user: "five", continues: false)
    let (a, b) = (try await ask(alone), try await ask(alone))
    try expect(a[0] != b[0] && a[1] == "1" && b[1] == "1", "\(a) \(b)")
}

// MARK: A real browser

/// mac.mjs has Chromium open with the real extension and the real helper program. No model: the steps are written here.
private func testRealBrowser(_ base: String) async throws {
    let bridge = BrowserBridge()
    try bridge.start()
    defer { bridge.stop() }
    var found: ExtensionPageBrowser?
    for _ in 0..<400 {
        if let ready = bridge.ready().first { found = await bridge.page(browserPID: ready.browserPID); break }
        try await Task.sleep(for: .milliseconds(25))
    }
    guard let browser = found else { throw TestFailure(message: "Chromium never connected") }
    try expect(await browser.address().hasPrefix(base), "wrong page in front")

    func middle(_ all: [Double]) -> String { String(format: "%.0f ms", all.sorted()[all.count / 2]) }
    var reads: [Double] = [], acts: [Double] = [], whole: [Double] = []
    for _ in 0..<10 {
        let before = MonotonicClock.nowMs()
        _ = try await browser.perform(.open(url: base + "/shop.html"), on: try await browser.read(textChars: 0))
        await browser.settle()
        let start = MonotonicClock.nowMs()
        let page = try await browser.read(textChars: 4_000)
        reads.append(MonotonicClock.nowMs() - start)
        guard let box = page.elements.first(where: \.isSearch) else { throw TestFailure(message: "no search box after \(start - before) ms") }
        let lane = PageLane(browser: browser, model: Says("type \(box.id) \"kettle\"\npress Enter\ndone\n"), ask: { _ in false })
        let result = await lane.run("Search for kettle")
        guard case .worked(_, let steps) = result, steps.count == 2 else { throw TestFailure(message: "search ended as \(result)") }
        whole.append(MonotonicClock.nowMs() - start)
        await browser.settle()
        let results = try await browser.read(textChars: 4_000)
        try expect(results.text.contains("Results for kettle"), "the search didn't happen")
        guard let red = results.elements.first(where: { $0.name == "Red kettle" }) else { throw TestFailure(message: "no second result") }
        let act = MonotonicClock.nowMs()
        _ = try await browser.perform(.click(id: red.id), on: results)
        acts.append(MonotonicClock.nowMs() - act)
        await browser.settle()
        let item = try await browser.read(textChars: 4_000)
        try expect(item.title == "Red kettle", "opened \(item.title)")
        // Buying asks, and "no" leaves it alone.
        guard let buy = item.elements.first(where: { $0.name == "Buy now" }) else { throw TestFailure(message: "no buy button") }
        let careful = PageLane(browser: browser, model: Says("click \(buy.id)\ndone\n"), ask: { _ in false })
        try expectEqual(await careful.run("Buy it"), .refused(steps: []))
        try expect(!(try await browser.read(textChars: 4_000)).text.contains("BOUGHT"), "bought without being allowed")
    }
    try await realTabs(browser, base)
    try await realWatch(browser, base)
    try await realTransfer(browser, base)
    try await realCollect(browser, base)
    try await realSignIn(browser, base)
    try await realTurns(browser, base, prepare: false)
    try await realTurns(browser, base, prepare: true)
    print("  Real browser, 10 rounds: read a page \(middle(reads)), click \(middle(acts)), type and search \(middle(whole))")
}

/// The button stays clickable throughout. Only the text tells whose turn it is.
private func realTurns(_ browser: ExtensionPageBrowser, _ base: String, prepare: Bool) async throws {
    struct Player: QuickModel {
        let name = "Scripted player"
        let prepare: Bool
        func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
            let page = prompt.look?.page
            let text = page?.text ?? ""
            let answer: String
            if text.contains("Other player"), let move = page?.elements.first(where: { $0.name == "Move" }) {
                answer = prepare ? "when \"Your turn\" click \(move.id)\ndone\n" : "wait\ndone\n"
            }
            else if prepare, text.contains("Your turn") { answer = "too_hard \"The prepared move missed its cue\"\n" }
            else if text.contains("Finished three moves") { answer = "done\n" }
            else if let button = page?.elements.first(where: { $0.role == "button" }) { answer = "click \(button.id)\ndone\n" }
            else { answer = "too_hard\n" }
            return AsyncThrowingStream { $0.yield(answer); $0.finish() }
        }
    }
    let tabs = try await browser.openTabs([ClosedTab(id: -1, url: base + "/turns.html", title: "")], front: true)
    await browser.settle()
    var limits = PageLaneLimits()
    limits.mostWatchSeconds = 8
    let timer = RequestTimer(spokenFor: nil, version: "test")
    let lane = PageLane(browser: browser, model: Player(prepare: prepare), limits: limits, timer: timer, ask: { _ in false })
    let result = await lane.run("Play this game until it finishes")
    guard case .worked(_, let steps) = result, steps.count == 4 else { throw TestFailure(message: "Turns ended as \(result)") }
    let report = try await browser.read(textChars: 1_000).text
    try expect(report.contains("Finished three moves"), "A turn was missed or played early")
    _ = try await browser.closeTabs(tabs)
    let trace = timer.finish(.worked)
    print("  Chromium waited through three turns. Prepared \(prepare). \(report)\(trace?.breakdown ?? "")")
    try expectEqual(trace?.samples?.filter { $0.kind == .pageWaitMs }.count, 3)
    try expectEqual(trace?.samples?.filter { $0.kind == .pageFirstTextMs }.count, prepare ? 5 : 8)
}

private func realSignIn(_ browser: ExtensionPageBrowser, _ base: String) async throws {
    let tabs = try await browser.openTabs([ClosedTab(id: -1, url: base + "/sign-in.html", title: "")], front: true)
    await browser.settle()
    let login = try await browser.read(textChars: 1_000)
    guard let button = login.elements.first(where: { $0.signIn == true }) else { throw TestFailure(message: "Missing sign-in button") }
    try expectEqual(login.elements.filter(\.isTextField).count, 1)
    _ = try await browser.perform(.click(id: button.id), on: login)
    let result = try await browser.read(textChars: 1_000)
    try expect(result.text.contains("Signed in after 1 click"), "The first click must be trusted and must run only once")
    _ = try await browser.closeTabs(tabs)
    print("  Chromium accepted one trusted sign-in click")
}

/// Twenty real tabs, closed by a real script from this Mac's JavaScript, with a page in front that never stops changing.
private func realTabs(_ browser: ExtensionPageBrowser, _ base: String) async throws {
    let before = try await browser.tabList().tabs
    _ = try await browser.openTabs((1...20).map { ClosedTab(id: $0, url: base + "/second.html?n=\($0)", title: "") }, front: false)
    let closed = ClosedTabMemory()
    func lane(_ model: Says?) -> PageLane {
        PageLane(browser: browser, model: model, closed: closed, runner: JavaScriptRunner(), ask: { pending in pending.riskReason.contains("20 tabs") })
    }
    var start = MonotonicClock.nowMs()
    let result = await lane(Says("run closeTabs(tabs().filter(t => !t.front && t.address.includes('second.html?n=')))\ndone\n")).run("Close the second tabs")
    let closing = MonotonicClock.nowMs() - start
    try expectEqual(result, .worked(answer: nil, steps: ["Close 20 tabs"]))
    try expectEqual(try await browser.tabList().tabs.count, before.count)
    try expect(closing < 1_000, "closing took \(closing) ms")
    start = MonotonicClock.nowMs()
    try expectEqual(await lane(nil).runExact("Bring back my tabs"), .worked(answer: nil, steps: ["Bring back 20 tabs"]))
    let back = MonotonicClock.nowMs() - start
    let open = try await browser.tabList().tabs
    try expectEqual(open.count, before.count + 20)
    _ = try await browser.closeTabs(open.map(\.id).filter { id in !before.contains { $0.id == id } })
    // A script inside the page, through the debugger connection.
    let page = try await browser.read(textChars: 0)
    start = MonotonicClock.nowMs()
    let looked = try await browser.evaluate("document.title", on: page, readOnly: true)
    let looking = MonotonicClock.nowMs() - start
    try expectEqual(looked, PageScript(value: page.title))
    try expect(try await browser.evaluate("document.body.remove()", on: page, readOnly: true).changes)
    print(String(format: "  Real tabs: a script closed 20 in %.0f ms, brought back in %.0f ms, looked inside the page in %.0f ms", closing, back, looking))
}

/// A reaction test in a real browser, played by a real script. And a stop in the middle of a watch that never ends.
private func realWatch(_ browser: ExtensionPageBrowser, _ base: String) async throws {
    let new = try await browser.openTabs([ClosedTab(id: -1, url: base + "/react.html", title: "")], front: true)
    await browser.settle()
    let game = Says("""
    run
    watch(() => {
      if (find(/finished/i)) return { done: true };
      const box = find(/click|green/i).closest('div');
      return color(box) === 'red' ? null : box;
    }, 'Play the test')
    undefined
    end
    done

    """)
    func lane(_ model: Says) -> PageLane { PageLane(browser: browser, model: model, runner: JavaScriptRunner(), ask: { _ in false }) }
    let result = await lane(game).run("Click as soon as it turns green, until it is finished")
    guard case .worked(_, let steps) = result, steps == ["Play the test, 10 times"] else { throw TestFailure(message: "\(result)") }
    let text = try await browser.read(textChars: 2_000).text
    guard let line = text.split(separator: "\n").first(where: { $0.contains("Middle") }) else { throw TestFailure(message: text) }
    try expect(line.contains("early: 0"), String(line))
    let start = MonotonicClock.nowMs()
    let endless = Task { await lane(Says("run watch(() => null, 'Wait', {seconds: 60})\ndone\n")).run("Wait for it") }
    try await Task.sleep(nanoseconds: 800_000_000)
    endless.cancel()
    try expectEqual(await endless.value, .stopped)
    try expect(MonotonicClock.nowMs() - start < 1_600, "the stop took too long")
    // And the browser is ready for the next thing right away.
    _ = try await browser.read(textChars: 100)
    _ = try await browser.closeTabs(new)
    print("  Real watch, reaction test: \(line)")
}

/// Two sites, a new script for each look and an early "done". Only the middle reply belongs in the draft.
private func realTransfer(_ browser: ExtensionPageBrowser, _ base: String) async throws {
    let clipboard = MacClipboard(), asked = Counted()
    let elsewhere = base.replacingOccurrences(of: "127.0.0.1", with: "localhost")
    let draft = try await browser.openTabs([ClosedTab(id: -1, url: elsewhere + "/transfer-draft.html", title: "")], front: false)
    let mail = try await browser.openTabs([ClosedTab(id: -1, url: base + "/feedback.html", title: "")], front: true)
    guard let tab = draft.first else { throw TestFailure(message: "no draft tab") }
    await browser.settle()
    await clipboard.leave(text: "the original clipboard", html: nil)
    let model = Listener([
        "run hold(inPage(() => document.querySelector('#feedback').innerText))\ntab \(tab)\ndone\n",
        "run pasteHeld()\ndone\n"
    ])
    let job = PageLane(browser: browser, model: model, runner: JavaScriptRunner(), clipboard: clipboard, ask: { await asked.yes($0) })
    let result = await job.run("Copy the manuscript feedback from my PI into the draft tab")
    guard case .worked = result else { throw TestFailure(message: "\(result)") }
    let page = try await browser.read(textChars: 0)
    try expectEqual(page.title, "Draft")
    let exact = "document.querySelector('textarea').value === 'Define Δ in figure 2.\\nExplain the control group.'"
    try expectEqual(try await browser.evaluate(exact, on: page, readOnly: true).value, "true")
    try expectEqual(await asked.questions.count, 1)
    try expectEqual(await clipboard.text(), "the original clipboard")
    _ = try await browser.closeTabs(mail + draft)
    print("  Real transfer: one message, one approval, exact draft, clipboard restored")
}

/// A table of 30 pages goes into another tab, on another address, with the Mac's real clipboard. Then once more, with a stop in the middle.
private func realCollect(_ browser: ExtensionPageBrowser, _ base: String) async throws {
    let clipboard = MacClipboard(), chores = ChoreMemory(), asked = Counted()
    let elsewhere = base.replacingOccurrences(of: "127.0.0.1", with: "localhost")
    await clipboard.leave(text: "what the owner had copied", html: nil)
    func lane(_ steps: String) -> PageLane {
        PageLane(browser: browser, model: Says(steps), runner: JavaScriptRunner(), chores: chores, clipboard: clipboard, ask: { await asked.yes($0) })
    }
    let copy = """
    run
    const rows = collect({rows: 'tr', next: () => find('Next')}, 'Collect the orders')
    switchTo(tabs().find(t => t.title === 'Notes'))
    paste(rows)
    end
    done

    """
    func open() async throws -> [Int] {
        let notes = try await browser.openTabs([ClosedTab(id: -1, url: elsewhere + "/note.html", title: "")], front: false)
        let orders = try await browser.openTabs([ClosedTab(id: -1, url: base + "/orders.html", title: "")], front: true)
        await browser.settle()
        return notes + orders
    }
    /// All of the page's words. Reading it as always gives the part in view, and that is the end of the list by now.
    func words() async throws -> String {
        try await browser.evaluate("document.body.innerText", on: try await browser.read(textChars: 0), readOnly: true).value ?? ""
    }
    /// The page counts its rows a moment after they came in.
    func counted() async throws -> String {
        for _ in 0..<40 {
            let text = try await words()
            if text.contains("Here: ") { return text }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return try await words()
    }
    var tabs = try await open()
    let start = MonotonicClock.nowMs()
    let result = await lane(copy).run("Copy the whole orders table into my notes")
    let took = MonotonicClock.nowMs() - start
    guard case .worked = result else { throw TestFailure(message: "questions: \(await asked.questions), \(result)") }
    let all = "Here: 594 orders, all right"
    var text = try await counted()
    try expect(text.contains(all), String(text.prefix(300)))
    let questions = await asked.questions
    try expect(questions.count == 1 && questions[0].contains("595 rows"), "one question, for the other site: \(questions)")
    try expectEqual(await clipboard.text(), "what the owner had copied", "the clipboard is the owner's again")
    _ = try await browser.closeTabs(tabs)

    tabs = try await open()
    let stopped = Task { await lane(copy).run("Copy the whole orders table into my notes") }
    // Stopped as soon as it counts, so a slow Mac and a quick one both stop in the middle.
    for _ in 0..<200 where chores.line(for: nil)?.contains("of 30") != true { try await Task.sleep(nanoseconds: 50_000_000) }
    // In the app's order: how far it got first, then the stop.
    let reached = chores.stop()
    stopped.cancel()
    try expectEqual(await stopped.value, .stopped)
    guard let line = reached else { throw TestFailure(message: "it doesn't know how far it got") }
    try expect(line.contains("of 30"), line)
    try expect(try await words().contains("Page "), "the page still works")
    let rest = await lane("run goOn()\ndone\n").run("Go on")
    guard case .worked = rest else { throw TestFailure(message: "\(rest)") }
    text = try await counted()
    try expect(text.contains(all), String(text.prefix(300)))
    _ = try await browser.closeTabs(tabs)
    print("  Real copy: 594 orders from 30 pages into another tab in \(Int(took)) ms. \(line) Then the rest, none missing and none twice")
}

private actor Counted {
    var questions: [String] = []
    func yes(_ pending: PendingConfirmation) -> Bool { questions.append(pending.riskReason); return true }
}
