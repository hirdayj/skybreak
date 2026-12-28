import AppKit
import ApplicationServices
import CloudglideCore
import CloudglideMacOS
import Foundation
import SkybreakBrowser
import SkybreakPage

/// Skybreak's own pointer and keys in an app that nobody here wrote: TextEdit, with a made-up document in a folder of its own.
/// A new TextEdit is started for it and ended again, so one that is open already is left alone. On GitHub: [island] in the commit message.
func testPointerInTextEdit() async throws {
    guard AXIsProcessTrusted() else { return print("   not checked: this Mac doesn't let the tests use Accessibility") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-textedit-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Harbor posters.txt")
    try "Harbor posters\nTwelve on matte paper\nReady on Friday\n".write(to: file, atomically: true, encoding: .utf8)
    let settings = NSWorkspace.OpenConfiguration()
    settings.createsNewApplicationInstance = true
    settings.addsToRecentItems = false
    settings.arguments = ["-ApplePersistenceIgnoreState", "YES"]
    guard let place = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return print("   not checked: no TextEdit") }
    let app = try await NSWorkspace.shared.open([file], withApplicationAt: place, configuration: settings)
    defer { app.forceTerminate() }
    let pid = app.processIdentifier, program = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(program, 1)

    func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var out: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    func first(_ role: String, in element: AXUIElement, deep: Int = 0) -> AXUIElement? {
        if value(element, kAXRoleAttribute) as? String == role { return element }
        guard deep < 6 else { return nil }
        for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let found = first(role, in: child, deep: deep + 1) { return found } }
        return nil
    }
    var text: AXUIElement?
    for _ in 0..<80 {
        let windows = value(program, kAXWindowsAttribute) as? [AXUIElement] ?? []
        text = windows.first { (value($0, kAXTitleAttribute) as? String)?.contains("Harbor posters") == true }.flatMap { first(kAXTextAreaRole, in: $0) }
        if text != nil { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    guard let text else { throw TestFailure(message: "TextEdit showed no document. \(screenState())") }
    app.activate()
    try await Task.sleep(for: .milliseconds(500))
    /// Where some words are on the screen.
    func box(of words: String) throws -> CGRect {
        let all = value(text, kAXValueAttribute) as? String ?? "", range = (all as NSString).range(of: words)
        var asked = CFRange(location: range.location, length: range.length), out: AnyObject?, rect = CGRect.zero
        guard range.location != NSNotFound, let parameter = AXValueCreate(.cfRange, &asked),
              AXUIElementCopyParameterizedAttributeValue(text, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &out) == .success, let out,
              AXValueGetValue(out as! AXValue, .cgRect, &rect) else { throw TestFailure(message: "no \(words) in the document") }
        return rect
    }
    func chosen() -> String { value(text, kAXSelectedTextAttribute) as? String ?? "" }
    func caret() -> Int {
        var range = CFRange(location: -1, length: 0)
        if let now = value(text, kAXSelectedTextRangeAttribute) { AXValueGetValue(now as! AXValue, .cfRange, &range) }
        return range.location
    }
    func soon(_ ready: () -> Bool) async throws -> Bool {
        for _ in 0..<40 {
            if ready() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
    let hand = MacOSInputController(), home = CGEvent(source: nil)?.location ?? .zero
    var wrong: [String] = []

    let matte = try box(of: "matte")
    let started = caret()
    try await hand.click(at: CGPoint(x: matte.midX, y: matte.midY))
    if try await !soon({ caret() != started && (18...30).contains(caret()) }) { wrong.append("a click left the caret at \(caret()), it was at \(started)") }
    try await hand.click(at: CGPoint(x: matte.midX, y: matte.midY), clicks: 2)
    if try await !soon({ chosen() == "matte" }) { wrong.append("a double click chose \u{201C}\(chosen())\u{201D}") }
    try await hand.type("glossy", into: pid)
    if try await !soon({ (value(text, kAXValueAttribute) as? String)?.contains("Twelve on glossy paper") == true }) { wrong.append("typing left \(value(text, kAXValueAttribute) as? String ?? "nothing")") }
    let day = try box(of: "Friday")
    try await hand.click(at: CGPoint(x: day.midX, y: day.midY), right: true)
    /// The menu under the pointer belongs to the text or to the app, never to the menu bar.
    func menu() -> AXUIElement? { (value(text, kAXChildrenAttribute) as? [AXUIElement] ?? []).first { value($0, kAXRoleAttribute) as? String == kAXMenuRole }
        ?? (value(program, kAXChildrenAttribute) as? [AXUIElement] ?? []).first { value($0, kAXRoleAttribute) as? String == kAXMenuRole } }
    if try await !soon({ menu() != nil }) { wrong.append("a right click opened no menu") }
    try await hand.press("escape", in: pid)
    _ = try await soon { menu() == nil }
    if let now = CGEvent(source: nil)?.location, hypot(now.x - home.x, now.y - home.y) > 3 { wrong.append("the pointer didn't go back: \(home) to \(now)") }

    // Writing along: at the end of the text, word by word, with one word put right.
    try await hand.press("cmd+down", in: pid)
    if let place = WritingPlace.now(address: nil) {
        var writing = LiveWriting(look: .numbers, lines: place.lines, before: place.before)
        let start = MonotonicClock.nowMs()
        for reading in ["one", "one blue", "one blue paint", "one blue paint two", "one blue paint two too", "one blue paint two too brushes", "one blue paint two two brushes today"] {
            if let edit = writing.hear(reading) { try await hand.write(edit, in: place) }
        }
        try await hand.write(writing.finish("One, blue paint, two, two brushes."), in: place)
        let end = "1. Blue paint\n2. Two brushes"
        if place.pid != pid || !place.lines || place.before != "\n" { wrong.append("it is taken for another place: \(place)") }
        if try await !soon({ (value(text, kAXValueAttribute) as? String)?.hasSuffix(end) == true }) { wrong.append("writing along left \((value(text, kAXValueAttribute) as? String ?? "nothing").suffix(60))") }
        print("   writing along: \(Int(MonotonicClock.nowMs() - start)) ms of keys for \(writing.written.count) letters")
    } else { wrong.append("TextEdit doesn't count as a place to write in") }
    try expect(wrong.isEmpty, wrong.joined(separator: ". ") + ". In front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"). \(screenState())")
}

/// Apps that every Mac has, read and used the way a request does it: by their own lists, not by the picture. Everything in them is made up
/// and in a folder of its own. What a window of the owner's could show is never printed. Not here: Notes, Calendar and Mail, where
/// something made up would go to the owner's other devices. On GitHub: [apps] in the commit message.
var realAppTests: [(String, () async throws -> Void)] {
    [("Finder: finds a file, opens a folder, makes a new one", testFinder), ("Calculator: 7 times 6", testCalculator),
     ("Preview: reads a document", testPreview), ("System Settings: goes to a page and reads it", testSystemSettings)]
}

/// The app's window, once `ready` finds in it what it looks for.
private func look(_ pid: pid_t, _ what: String, tries: Int = 60, _ ready: (PageSnapshot) -> Bool) async throws -> (MacAppBrowser, PageSnapshot) {
    let apps = MacAppBrowser(input: MacOSInputController(), front: { pid })
    var last = "never read"
    for _ in 0..<tries {
        do {
            let page = try await apps.read(textChars: 6_000)
            last = "\(page.elements.count) controls, \(page.text.count) letters, \(page.app?.menus.count ?? 0) menus, wants a picture: \(page.needsPicture)"
            if ready(page) {
                print("   \(what): \(last), read in \(Int(page.readMs)) ms")
                return (apps, page)
            }
        } catch { last = "\(error)" }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw TestFailure(message: "\(what) not found: \(last). \(screenState())")
}

private func does(_ apps: MacAppBrowser, _ said: String, _ script: String) async throws -> String {
    let hands = BrowserHands(browser: MacPages(apps: apps, web: nil, startsInApp: true), said: said, runner: JavaScriptRunner(), clipboard: MacClipboard(), asksFirst: { false }, ask: { _ in false })
    let start = MonotonicClock.nowMs(), ran = await hands.run(script)
    guard ran.end == .finished else { throw TestFailure(message: "\(said): \(ran.end)") }
    print(String(format: "   %@: %.0f ms for %d steps", said, MonotonicClock.nowMs() - start, ran.steps.count))
    return ran.value ?? ""
}

private func started(_ id: String, files: [URL] = []) async throws -> NSRunningApplication? {
    guard AXIsProcessTrusted(), let place = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
        print("   not checked: no \(id), or no Accessibility")
        return nil
    }
    let settings = NSWorkspace.OpenConfiguration()
    settings.createsNewApplicationInstance = true
    settings.addsToRecentItems = false
    settings.arguments = ["-ApplePersistenceIgnoreState", "YES"]
    return files.isEmpty ? try await NSWorkspace.shared.openApplication(at: place, configuration: settings) : try await NSWorkspace.shared.open(files, withApplicationAt: place, configuration: settings)
}

private func madeUpFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Harbor " + UUID().uuidString.prefix(6))
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Posters"), withIntermediateDirectories: true)
    return folder
}

/// How macOS lists something made up in a window of ours, for when it isn't seen. Only that one thing and what it is in, no other names.
private func whereIs(_ words: String, _ pid: pid_t, window title: String) -> String {
    func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var out: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    func names(_ element: AXUIElement) -> (says: [String], does: [String]) {
        var all: CFArray?, can: CFArray?
        AXUIElementCopyAttributeNames(element, &all)
        AXUIElementCopyActionNames(element, &can)
        return ((all as? [String] ?? []).filter { (value(element, $0) as? String)?.contains(words) == true }, can as? [String] ?? [])
    }
    guard let window = (value(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []).first(where: { value($0, kAXTitleAttribute) as? String == title }) else { return "no such window" }
    var stack = [(window, "")], found: [String] = [], seen = 0
    let end = MonotonicClock.nowMs() + 5_000
    while let (element, path) = stack.popLast(), MonotonicClock.nowMs() < end, found.count < 4 {
        seen += 1
        let role = value(element, kAXRoleAttribute) as? String ?? "?", here = path + " > " + role
        let own = names(element)
        if !own.says.isEmpty, role != "AXWindow" { found.append("\(here) says it in \(own.says), does \(own.does)") }
        for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { stack.append((child, here)) }
    }
    return found.isEmpty ? "macOS doesn't list it, among \(seen) things" : found.joined(separator: "; ")
}

private func testFinder() async throws {
    guard AXIsProcessTrusted(), let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return print("   not checked: no Finder, or no Accessibility") }
    let folder = try madeUpFolder(), posters = folder.appendingPathComponent("Posters"), files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    try "Twelve on matte paper".write(to: folder.appendingPathComponent("Order list.txt"), atomically: true, encoding: .utf8)
    try "Blue".write(to: posters.appendingPathComponent("Blue print.txt"), atomically: true, encoding: .utf8)
    NSWorkspace.shared.open(folder)
    func shows(_ page: PageSnapshot, _ title: String, _ name: String) -> Bool { page.app?.window == title && (page.elements.contains { $0.name.contains(name) || $0.value?.contains(name) == true } || page.text.contains(name)) }
    let (apps, _) = try await look(finder.processIdentifier, "the made-up folder's window") { $0.app?.window == folder.lastPathComponent }
    /// Only ever in a window that is ours.
    func close() async {
        for _ in 0..<3 {
            guard let page = try? await apps.read(textChars: 0), [folder.lastPathComponent, "Posters"].contains(page.app?.window ?? "") else { return }
            _ = try? await apps.perform(.press(key: "cmd+w"), on: page)
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
    do {
        // Whoever uses it has their files as icons, in a list, in columns or in the gallery.
        var hidden: [String] = []
        for view in ["Icons", "List", "Columns", "Gallery"] {
            _ = try await does(apps, "show it as \(view)", "menu('View > as \(view)')")
            do {
                let (_, page) = try await look(finder.processIdentifier, view, tries: 25) { shows($0, folder.lastPathComponent, "Order list") }
                let kinds = page.elements.filter { $0.name.contains("Order list") || $0.value?.contains("Order list") == true }.map(\.role)
                let chosen = try await does(apps, "choose it", "click(find('Order list')); find('Order list').selected")
                print("   as \(view) it is \(kinds), chosen: \(chosen)")
            } catch {
                hidden.append(view)
                print("   as \(view) it isn't seen: \(error.localizedDescription.prefix(120)). \(whereIs("Order list", finder.processIdentifier, window: folder.lastPathComponent))")
            }
        }
        try expect(hidden.isEmpty, "files aren't seen as \(hidden.joined(separator: ", "))")
        _ = try await does(apps, "show it as icons", "menu('View > as Icons')")
        _ = try await does(apps, "open the posters folder", "doubleClick(find('Posters'))")
        let (_, inside) = try await look(finder.processIdentifier, "the folder in it") { shows($0, "Posters", "Blue print") }
        guard inside.app?.window == "Posters" else { return }
        let before = Set(try files.contentsOfDirectory(atPath: posters.path))
        _ = try await does(apps, "make a new folder", "menu('File > New Folder')")
        var made: Set<String> = []
        for _ in 0..<30 where made.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            made = Set(try files.contentsOfDirectory(atPath: posters.path)).subtracting(before).filter { !$0.hasPrefix(".") }
        }
        try expectEqual(made.count, 1, "no new folder")
    } catch {
        await close()
        throw error
    }
    await close()
    // Whose files lie there is nobody's business, so only what kind of things they are.
    guard let desktop = try? await apps.read(textChars: 0) else { return print("   the desktop can't be read") }
    let kinds = Dictionary(grouping: desktop.elements, by: \.role).mapValues(\.count)
    print("   with our window closed: a window is open \(desktop.elements.contains { $0.name == "Close" }), the title is empty \(desktop.app?.window.isEmpty ?? true), it has \(kinds)")
}

private func testCalculator() async throws {
    guard let app = try await started("com.apple.calculator") else { return }
    defer { app.forceTerminate() }
    let (apps, page) = try await look(app.processIdentifier, "the buttons") { $0.elements.count > 12 }
    _ = try await does(apps, "7 times 6", "click(find('All Clear') || find('Clear')); for (const b of ['7', 'Multiply', '6', 'Equals']) click(find(b))")
    func shows(_ number: String) async throws {
        let after = try await apps.read(textChars: 4_000)
        let all = after.text + " " + after.elements.map { "\($0.name) \($0.value ?? "")" }.joined(separator: " ")
        try expect(all.contains(number), "no \(number). Before: \(page.elements.map(\.name)). After: \(after.text.prefix(200))")
    }
    try await shows("42")
    // The second press is as good as the first, and needs no pointer.
    let pointer = CGEvent(source: nil)?.location ?? .zero
    _ = try await does(apps, "the same key twice", "click(find('5')); click(find('5'))")
    try await shows("55")
    if let now = CGEvent(source: nil)?.location { print("   the pointer stayed: \(hypot(now.x - pointer.x, now.y - pointer.y) < 1)") }
}

private func testPreview() async throws {
    let folder = try madeUpFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Harbor offer.pdf")
    var sheet = CGRect(x: 0, y: 0, width: 420, height: 300)
    guard let paper = CGContext(file as CFURL, mediaBox: &sheet, nil) else { throw TestFailure(message: "no document") }
    paper.beginPDFPage(nil)
    paper.textPosition = CGPoint(x: 40, y: 200)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Twelve posters for 184 euros", attributes: [.font: NSFont.systemFont(ofSize: 20)])), paper)
    paper.endPDFPage()
    paper.closePDF()
    guard let app = try await started("com.apple.Preview", files: [file]) else { return }
    defer { app.forceTerminate() }
    let (_, page) = try await look(app.processIdentifier, "the document") { $0.app?.window.contains("Harbor offer") == true }
    // Read as text, or it says itself that it needs a picture. Never neither.
    print("   its words are read as text: \(page.text.contains("184 euros") || page.elements.contains { ($0.value ?? $0.name).contains("184 euros") })")
    try expect(page.text.contains("184 euros") || page.elements.contains { ($0.value ?? $0.name).contains("184 euros") } || page.needsPicture, "it neither reads the document nor asks for a picture")
}

private func testSystemSettings() async throws {
    let id = "com.apple.systempreferences"
    guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { return print("   not checked: System Settings is open already") }
    guard AXIsProcessTrusted(), let page = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") else { return print("   not checked: no Accessibility") }
    NSWorkspace.shared.open(page)
    var app: NSRunningApplication?
    for _ in 0..<50 where app == nil {
        try await Task.sleep(for: .milliseconds(100))
        app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    }
    guard let app else { throw TestFailure(message: "System Settings didn't open") }
    defer { app.terminate() }
    let (apps, _) = try await look(app.processIdentifier, "Displays") { $0.app?.window == "Displays" && $0.elements.count > 8 }
    _ = try await does(apps, "go to Appearance", "click(find('Appearance'))")
    _ = try await look(app.processIdentifier, "Appearance") { $0.app?.window == "Appearance" && $0.elements.count > 8 }
}
