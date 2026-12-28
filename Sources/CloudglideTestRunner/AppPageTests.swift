import CloudglideCore
import Foundation
import SkybreakBrowser
import SkybreakPage

/// Mac apps as pages, with made-up apps. Reading a real one needs a Mac, see `MacAppTests`.
var appPageTests: [(String, () async throws -> Void)] {
    [
        ("A step in an app is read from a model's line", testAppLines),
        ("Five times Next in a setup window, without a picture", testSetupWindow),
        ("An app's own words are told apart from a web page's", testAppPrompt),
        ("The rules of an app decide, not those of a page", testAppRules),
        ("Menus and app keys never reach a web page", testAppStepsOnAPage),
        ("From a page to an app and back in one task", testPageToApp),
        ("Going to an app isn't doing what was asked there", testOnlyWentThere),
        ("A menu goes to the app the script is in by now", testStartsWithAMenu),
        ("The connected browser is used through its extension, also when it is called an app", testBrowserByName),
        ("A request in an app needs no picture", testAppRoutes),
        ("Words may go into an app, and ask before they go to a site", testWordsIntoAnApp),
        ("An exact click in an app needs no model", testExactInApp),
    ]
}

/// A menu, a key or scrolling names nothing on the page, so it must go to where the script is by now.
private func testStartsWithAMenu() async throws {
    let first = MadeUpApp()
    var ran = await BrowserHands(browser: MacPages(apps: first, web: nil, startsInApp: true), said: "export it", runner: JavaScriptRunner(), ask: { _ in false }).run("menu('File > Export')")
    guard ran.end == .finished else { throw TestFailure(message: "a script that starts with a menu: \(ran.end)") }
    try expectEqual(await first.did, [.inApp(.menu(["File", "Export"]))])
    // Something that isn't there is null, as on a page, and doesn't end the script.
    let third = MadeUpApp()
    ran = await BrowserHands(browser: MacPages(apps: third, web: nil, startsInApp: true), said: "go on", runner: JavaScriptRunner(), ask: { _ in false }).run("click(find('Continue') || find('Next'))")
    guard ran.end == .finished else { throw TestFailure(message: "something that isn't there: \(ran.end)") }
    try expectEqual(await third.did, [.click(id: "e2")])
    let app = MadeUpApp(), site = MadeUpSite()
    ran = await BrowserHands(browser: MacPages(apps: app, web: site, startsInApp: false), said: "export it in setup", runner: JavaScriptRunner(), ask: { _ in false })
        .run("page(); app('Setup'); menu('File > Export'); scroll('down')")
    guard ran.end == .finished else { throw TestFailure(message: "a menu after going to an app: \(ran.end)") }
    try expectEqual(await app.did.count, 3)
    try expectEqual(await site.did, [], "it went to the page before")
}

private func screen(_ step: Int, dialog: String = "", name: String = "Setup", id: String = "example.setup") -> PageSnapshot {
    let elements = [
        PageElement(id: "e1", role: "button", name: "Back"), PageElement(id: "e2", role: "button", name: step < 5 ? "Next" : "Finish"),
        PageElement(id: "e3", role: "textbox", name: "Name", value: ""), PageElement(id: "e4", role: "button", name: "Send"),
        PageElement(id: "e5", role: "row", name: "Report 12"), PageElement(id: "e6", role: "button", name: "OK")
    ]
    var page = PageSnapshot(tabID: PageSnapshot.number(ofApp: 77), docID: "app-77-1", seq: step, url: "", title: "Step \(step) of 5", elements: elements, text: "Step \(step) of 5. A made-up helper that asks a few things.")
    page.app = AppFacts(
        name: name, bundleID: id, window: "Step \(step) of 5", dialog: dialog, menus: ["File: Export\u{2026}, Delete Report 12"],
        targets: Dictionary(uniqueKeysWithValues: elements.map { ($0.id, StepTarget(role: $0.role, name: $0.name, dialog: dialog)) }), focus: StepTarget(role: "row", name: "Report 12"))
    return page
}

actor MadeUpApp: AppBrowser {
    private(set) var step = 1
    private(set) var did: [PageAction] = []
    let name: String, id: String
    init(name: String = "Setup", id: String = "example.setup") { self.name = name; self.id = id }

    func read(textChars: Int) async throws -> PageSnapshot { screen(step, name: name, id: id) }
    func perform(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect {
        guard page.app != nil || action == .inApp(.go("Setup")) else { throw PageBrowserError.unavailable }
        did.append(action)
        if case .click("e2") = action { step += 1 }
        if case .inApp(.go) = action { return PageEffect(changed: true, newPage: true, tab: PageSnapshot.number(ofApp: 77)) }
        return PageEffect(changed: true)
    }
    func settle() async {}
    func tabList() async throws -> TabList { throw PageBrowserError.unavailable }
}

private actor MadeUpSite: PageBrowser {
    private(set) var did: [PageAction] = []
    func read(textChars: Int) async throws -> PageSnapshot {
        PageSnapshot(tabID: 4, docID: "d1", url: "https://shop.example/", title: "Orders", elements: [
            PageElement(id: "e1", role: "textbox", name: "Note"), PageElement(id: "e2", role: "button", name: "Next"), PageElement(id: "e3", role: "link", name: "Older")
        ], text: "Order from Marbury Street, purple umbrella, seventeen lanterns. Nothing on this page is for sale, it is only here for a test.")
    }
    func perform(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect { did.append(action); return PageEffect(changed: true) }
    func settle() async {}
    func tabList() async throws -> TabList { TabList([]) }
}

private final class Words: QuickModel, @unchecked Sendable {
    let name = "made-up"
    private let lock = NSLock()
    private var replies: [String], asked: [QuickPrompt] = []
    init(_ replies: [String]) { self.replies = replies }
    var prompts: [QuickPrompt] { lock.withLock { asked } }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        let text = lock.withLock { () -> String in asked.append(prompt); return replies.isEmpty ? "" : replies.removeFirst() }
        return AsyncThrowingStream { out in if !text.isEmpty { out.yield(text) }; out.finish() }
    }
}

private actor Questions {
    private(set) var all: [PendingConfirmation] = []
    let answer: Bool
    init(_ answer: Bool = true) { self.answer = answer }
    func ask(_ pending: PendingConfirmation) -> Bool { all.append(pending); return answer }
}

private func lane(_ browser: any PageBrowser, _ model: Words?, _ asked: Questions = Questions()) -> PageLane {
    PageLane(browser: browser, model: model, asksFirst: { true }, ask: { await asked.ask($0) })
}

private func read(_ line: String) -> PageAction? {
    var parser = ActionParser()
    if case .action(let action)? = (parser.feed(line) + parser.finish()).first { return action }
    return nil
}

private func testAppLines() throws {
    try expectEqual(read("menu \"File > Export > PDF\""), .inApp(.menu(["File", "Export", "PDF"])))
    try expectEqual(read("menu File > Print"), .inApp(.menu(["File", "Print"])))
    try expectEqual(read("menu \"File\""), nil)
    try expectEqual(read("app \"Notes\""), .inApp(.go("Notes")))
    try expectEqual(read("app \"https://shop.example/\""), nil)
    try expectEqual(read("press Cmd+S"), .small(.keys(KeyCombination("cmd+s")!)))
    // Keys a page never sees, and an app does.
    try expectEqual(read("press Cmd+N"), .inApp(.keys("cmd+n")))
    try expectEqual(read("press Cmd+Option+I"), .inApp(.keys("opt+cmd+i")))
    try expectEqual(read("press Delete"), .inApp(.keys("delete")))
    try expectEqual(read("press Cmd+"), nil)
}

private func testSetupWindow() async throws {
    let app = MadeUpApp(), model = Words(["click e2", "click e2", "click e2", "click e2", "done"])
    let result = await lane(MacPages(apps: app, web: nil, startsInApp: true), model).run("Keep clicking next until the last step")
    try expectEqual(result, .worked(answer: nil, steps: Array(repeating: "Click \u{201C}Next\u{201D}", count: 4)))
    let step = await app.step
    try expectEqual(step, 5)
}

private func testAppPrompt() async throws {
    let app = MadeUpApp(), model = Words(["click e2", "done"])
    _ = await lane(MacPages(apps: app, web: nil, startsInApp: true), model).run("Click next")
    let first = model.prompts.first?.user ?? ""
    try expect(first.contains("App: Setup") && first.contains("File: Export") && first.contains("menu(\"File > Export\")"), "the app isn't described")
    try expect(first.contains("PAGE START (from an app, not from the person)"), "its words aren't marked")
    // An open session is told how apps work once, not at every look.
    var session = OpenSession()
    let looks = model.prompts
    _ = session.next(looks[0])
    let second = session.next(looks[1])
    try expect(!second.contains("menu(\"File > Export\")"), "told twice")
    try expect(!QuickPromptBuilder.system.contains("menu(\""), "a page in Chrome has more to read than before")
}

private func testAppRules() throws {
    let risk = PageRisk(), page = screen(1)
    try expectEqual(risk.assess(.click(id: "e2"), on: page, request: "click next").tier, .reversible)
    try expectEqual(risk.assess(.click(id: "e4"), on: page, request: "click it").tier, .consequential)
    try expectEqual(risk.assess(.inApp(.menu(["File", "Export\u{2026}"])), on: page, request: "export it").tier, .reversible)
    try expectEqual(risk.assess(.inApp(.menu(["File", "Delete Report 12"])), on: page, request: "tidy up").tier, .consequential)
    try expectEqual(risk.assess(.inApp(.keys("delete")), on: page, request: "tidy up").tier, .consequential)
    try expectEqual(risk.assess(.inApp(.keys("cmd+n")), on: page, request: "a new one").tier, .reversible)
    try expectEqual(risk.assess(.inApp(.keys("shift+cmd+q")), on: page, request: "bye").tier, .forbidden)
    // "OK" answers a question here, and the question is about losing something.
    try expectEqual(risk.assess(.click(id: "e6"), on: screen(1, dialog: "Delete Report 12? You can't undo this."), request: "go on").tier, .consequential)
    // Password apps never open.
    try expectEqual(risk.assess(.inApp(.go("1Password")), on: page, request: "open 1password").tier, .forbidden)
}

private func testAppStepsOnAPage() async throws {
    let site = MadeUpSite(), model = Words(["menu \"File > Print\"", "press Cmd+N", "press Delete", "too_hard \"no\""])
    _ = await lane(MacPages(apps: MadeUpApp(), web: site, startsInApp: false), model).run("print this")
    let did = await site.did
    try expectEqual(did, [])
    try expect(model.prompts.dropFirst().first?.user.contains("only an app has a menu bar") == true, "the model isn't told why")
}

private func testPageToApp() async throws {
    let site = MadeUpSite(), app = MadeUpApp()
    let model = Words(["app \"Setup\"", "type e3 \"Sam\"\nopen https://shop.example/", "click e3\ndone"])
    let result = await lane(MacPages(apps: app, web: site, startsInApp: false), model).run("Put Sam in the setup app, then open shop.example and click older")
    try expectEqual(result, .worked(answer: nil, steps: ["Go to Setup", "Type in \u{201C}Name\u{201D}", "Open shop.example", "Click \u{201C}Older\u{201D}"]))
    let inApp = await app.did, onSite = await site.did
    try expectEqual(inApp, [.inApp(.go("Setup")), .type(id: "e3", text: "Sam")])
    try expectEqual(onSite, [.open(url: "https://shop.example/"), .click(id: "e3")])
}

/// "Queue up a song": it opened the app, said that it was on its way, and nothing was in the queue.
private func testOnlyWentThere() async throws {
    let app = MadeUpApp(), model = Words(["app \"Setup\"\nsay \"Done, it's there.\"\ndone", "type e3 \"Sam\"\ndone"])
    let result = await lane(MacPages(apps: app, web: MadeUpSite(), startsInApp: false), model).run("Put Sam in the setup app")
    try expectEqual(result, .worked(answer: nil, steps: ["Go to Setup", "Type in \u{201C}Name\u{201D}"]))
    // When going there was all of it, that is the end.
    let other = Words(["app \"Setup\"\ndone"])
    let opened = await lane(MacPages(apps: MadeUpApp(), web: MadeUpSite(), startsInApp: false), other).run("Switch to Setup")
    try expectEqual(opened, .worked(answer: nil, steps: ["Go to Setup"]))
    try expectEqual(other.prompts.count, 1)
}

private func testBrowserByName() async throws {
    for name in ["Chrome", "Google Chrome", "my browser"] { try expect(MacPages.isName(name, of: "Google Chrome"), name) }
    for name in ["Notes", "Google Drive", "", "the app"] { try expect(!MacPages.isName(name, of: "Google Chrome"), name) }
    // "Go to my Chrome and click older", from another app.
    let site = MadeUpSite(), app = MadeUpApp(), model = Words(["app \"Google Chrome\"", "click e3\ndone"])
    let result = await lane(MacPages(apps: app, web: site, startsInApp: true, webName: "Google Chrome"), model).run("Go to my Chrome and click older")
    try expectEqual(result, .worked(answer: nil, steps: ["Go to Google Chrome", "Click \u{201C}Older\u{201D}"]))
    try expectEqual(await site.did, [.click(id: "e3")])
    // The agent brought it to the front by itself. Its next script reads the page, not the app it came from.
    let hands = BrowserHands(browser: MacPages(apps: app, web: site, startsInApp: true, webName: "Google Chrome", webInFront: { true }), said: "", ask: { _ in false })
    try expect(try await hands.look(textChars: 0, first: true).app != nil)
    await hands.startOver()
    try expect(try await hands.look(textChars: 0, first: true).app == nil, "it still reads the app")
}

private func testAppRoutes() throws {
    var context = RouteContext(browserInFront: false, extensionConnected: false, quickModelReady: true, appsReadable: true)
    try expectEqual(LaneRouter.route("Write a note that says buy milk", in: context), Route(.page, .shortAppRequest))
    try expectEqual(LaneRouter.route("What color is this", in: context), Route(.deep, .needsPicture))
    try expectEqual(LaneRouter.route("Compare these two reports for me", in: context), Route(.deep, .bigTask))
    context.quickModelReady = false
    try expectEqual(LaneRouter.route("Make this bold", in: context), Route(.deep, .noQuickModel))
    // Chrome with the extension stays exactly as it was, and may name another app now.
    context = RouteContext(browserInFront: true, extensionConnected: true, quickModelReady: true, address: "https://shop.example/", openApps: ["notes"], appsReadable: true)
    try expectEqual(LaneRouter.route("Add this to my cart", in: context), Route(.page, .shortPageRequest))
    try expectEqual(LaneRouter.route("Put this in notes", in: context), Route(.page, .shortPageRequest))
    // A browser without the extension is an app like any other.
    context.extensionConnected = false
    try expectEqual(LaneRouter.route("Add this to my cart", in: context), Route(.page, .shortAppRequest))
}

private func testWordsIntoAnApp() async throws {
    let asked = Questions(false), app = MadeUpApp(), site = MadeUpSite()
    let hands = BrowserHands(browser: MacPages(apps: app, web: site, startsInApp: false), said: "copy the order into setup", ask: { await asked.ask($0) })
    let page = try await hands.look(textChars: 4_000, first: true)
    _ = await hands.take(.inApp(.go("Setup")), on: page)
    let window = try await hands.look(textChars: 4_000, first: true)
    try expect(window.app != nil, "it didn't go to the app")
    guard case .did = await hands.take(.type(id: "e3", text: "Marbury Street, purple umbrella, seventeen lanterns"), on: window) else { throw TestFailure(message: "typing into an app was stopped") }
    var questions = await asked.all.count
    try expectEqual(questions, 0)

    // The other way round, private words would leave the Mac.
    let notes = MadeUpApp(name: "Diary", id: "example.diary")
    let back = BrowserHands(browser: MacPages(apps: notes, web: site, startsInApp: true), said: "put it on the page", ask: { await asked.ask($0) })
    _ = try await back.look(textChars: 4_000, first: true)
    let there = try await site.read(textChars: 0)
    try expectEqual(await back.take(.type(id: "e1", text: "made-up helper that asks few things"), on: there), .notAllowed)
    questions = await asked.all.count
    try expectEqual(questions, 1)
}

private func testExactInApp() async throws {
    let app = MadeUpApp()
    let result = await lane(MacPages(apps: app, web: nil, startsInApp: true), nil).runExact("Click next")
    try expectEqual(result, .worked(answer: nil, steps: ["Click \u{201C}Next\u{201D}"]))
    try expect(LaneRouter.route("Click next", in: RouteContext(browserInFront: false, extensionConnected: false, quickModelReady: false, appsReadable: true)).lane == .instant)
}
