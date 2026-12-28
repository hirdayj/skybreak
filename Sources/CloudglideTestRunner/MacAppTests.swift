import AppKit
import ApplicationServices
import CloudglideCore
import CloudglideMacOS
import CloudglideUI
import Foundation
import SkybreakBrowser
import SkybreakPage
import SwiftUI

/// Real windows of a made-up app, in a process of its own, read and used through Accessibility like any other app.
/// Only where that is allowed. Where it isn't, they say so and check nothing.
var macAppTests: [(String, () async throws -> Void)] {
    [("A real window: setup, a form, menus, a dialog, a big table and a stop", testRealWindow),
     ("A question can be answered with the mouse, and the app goes on meanwhile", testQuestion),
     ("A click on the island talks, and holding it stops the asking", testIslandClicks),
     ("What is typed goes into the open line, and back to the app after it", testIslandKeys),
     ("Quitting with Settings open is not a crash", testQuitting),
     ("The permission has the name this macOS gives it", testControlName)]
}

/// Why no window can be read: a locked or dark screen, somebody else's session, or something on top. Names of programs only, never titles.
func screenState() -> String {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var owners: [String] = []
    for window in windows {
        let owner = "\(window[kCGWindowOwnerName as String] as? String ?? "?") (\(window[kCGWindowLayer as String] as? Int ?? 0))"
        if !owners.contains(owner) { owners.append(owner) }
    }
    let since = (session["CGSSessionScreenLockedTime"] as? Double).map { " for \(Int((Date().timeIntervalSince1970 - $0) / 60)) minutes" } ?? ""
    return "The screen: locked \(session["CGSSessionScreenIsLocked"] as? Bool ?? false)\(since), in front \(session["kCGSSessionOnConsoleKey"] as? Bool ?? false), "
        + "dark \(CGDisplayIsAsleep(CGMainDisplayID()) != 0), \(NSScreen.screens.count) of them, from the top: \(owners.prefix(15).joined(separator: ", "))"
}

/// The app for that. Started as `cloudglide-tests --made-up-app`.
@MainActor
final class MadeUpWindow: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    nonisolated static let argument = "--made-up-app"
    final class Table: NSTableView {
        var onPaste: ((String) -> Void)?
        @objc func paste(_ sender: Any?) { NSPasteboard.general.string(forType: .string).map { onPaste?($0) } }
    }

    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let step = NSTextField(labelWithString: "Step 1 of 6"), stamp = NSTextField(labelWithString: "No stamp"), sums = NSTextField(labelWithString: "Nothing added")
    private var fields: [NSTextField] = [], rows: [[String]] = [["Item", "Price"]], number = 1, sheet: NSWindow?
    private let sound = NSButton(checkboxWithTitle: "Play sounds", target: nil, action: nil), table = Table()

    static func run() {
        let app = NSApplication.shared, owner = MadeUpWindow()
        app.setActivationPolicy(.regular)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu()
        main.addItem(withTitle: "Made up", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Made up")
        let file = NSMenu(title: "File"), more = NSMenu(title: "Mark")
        more.addItem(withTitle: "Stamp", action: #selector(putStamp), keyEquivalent: "").target = self
        file.addItem(withTitle: "Mark", action: nil, keyEquivalent: "").submenu = more
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main

        window.title = "Made-up setup"
        window.isReleasedWhenClosed = false
        func add(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 24) {
            view.frame = NSRect(x: x, y: y, width: width, height: height)
            window.contentView?.addSubview(view)
        }
        add(step, 20, 580, 200)
        add(stamp, 240, 580, 200)
        add(sums, 460, 580, 240)
        add(NSButton(title: "Next", target: self, action: #selector(next)), 20, 540, 100, 30)
        add(NSButton(title: "Options\u{2026}", target: self, action: #selector(options)), 140, 540, 120, 30)
        for index in 0..<10 {
            let label = NSTextField(labelWithString: "Field \(index + 1)"), field = NSTextField()
            field.setAccessibilityLabel("Field \(index + 1)")
            add(label, 20 + CGFloat(index % 2) * 340, 500 - CGFloat(index / 2) * 34, 60)
            add(field, 90 + CGFloat(index % 2) * 340, 500 - CGFloat(index / 2) * 34, 230)
            fields.append(field)
        }
        for name in ["Item", "Price"] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name
            column.width = 300
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Prices")
        table.onPaste = { [weak self] text in
            self?.rows = text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            self?.table.reloadData()
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        add(scroll, 20, 20, 680, 290)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let column = tableColumn?.identifier.rawValue == "Price" ? 1 : 0
        return NSTextField(labelWithString: rows[row].indices.contains(column) ? rows[row][column] : "")
    }

    @objc private func next() { number += 1; step.stringValue = "Step \(number) of 6" }
    @objc private func putStamp() { stamp.stringValue = "Stamped" }
    @objc private func options() {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 140), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "Options"
        sound.frame = NSRect(x: 20, y: 80, width: 200, height: 24)
        let done = NSButton(title: "Done", target: self, action: #selector(closeOptions))
        done.frame = NSRect(x: 180, y: 20, width: 100, height: 30)
        sheet.contentView?.addSubview(sound)
        sheet.contentView?.addSubview(done)
        self.sheet = sheet
        window.beginSheet(sheet)
    }
    @objc private func closeOptions() {
        if let sheet { window.endSheet(sheet) }
        sums.stringValue = sound.state == .on ? "Sounds on" : "Sounds off"
    }
}

private func testRealWindow() async throws {
    guard AXIsProcessTrusted() else {
        // A version for the owner never goes out without this one.
        if ProcessInfo.processInfo.environment["SKYBREAK_NEEDS_WINDOW"] == "1" { throw TestFailure(message: "this Mac doesn't let the tests use Accessibility") }
        return print("   not checked: this Mac doesn't let the tests use Accessibility")
    }
    let process = Process()
    process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [MadeUpWindow.argument]
    process.standardOutput = FileHandle.nullDevice
    let troubles = Pipe()
    process.standardError = troubles
    try process.run()
    defer { process.terminate() }
    let pid = process.processIdentifier
    let apps = MacAppBrowser(input: MacOSInputController(), front: { pid })
    // While it starts, macOS doesn't always know it yet.
    var found: PageSnapshot?, last = "never read"
    for _ in 0..<80 where found == nil && process.isRunning {
        try await Task.sleep(for: .milliseconds(100))
        do {
            let page = try await apps.read(textChars: 4_000)
            last = "\(page.elements.map(\.name)) \(page.text.prefix(200))"
            if page.elements.contains(where: { $0.name == "Next" }) { found = page }
        } catch { last = "\(error)" }
    }
    guard let page = found else {
        let screen = screenState()
        let ended = !process.isRunning
        process.terminate()
        let words = String(decoding: troubles.fileHandleForReading.availableData, as: UTF8.self).suffix(1_500)
        throw TestFailure(message: "no window to read. Ended by itself: \(ended) \(ended ? "\(process.terminationReason.rawValue) \(process.terminationStatus)" : ""), last look: \(last), it said: \(words). \(screen)")
    }
    try expectEqual(page.app?.window, "Made-up setup")
    try expect(page.app?.menus.contains { $0.hasPrefix("File") } == true, "no menus: \(page.app?.menus ?? [])")
    try expect(!page.needsPicture, "it wants a picture")
    let again = MonotonicClock.nowMs()
    _ = try await apps.read(textChars: 4_000)
    print(String(format: "   a look at a window with %d controls took %.0f ms, the next one %.0f ms", page.elements.count, page.readMs, MonotonicClock.nowMs() - again))

    let hands = BrowserHands(
        browser: MacPages(apps: apps, web: nil, startsInApp: true), said: "press next five times, fill in the form, stamp it, switch on sounds and put my prices in", runner: JavaScriptRunner(),
        clipboard: MacClipboard(), asksFirst: { false }, ask: { _ in false })
    func does(_ script: String, _ what: String) async throws -> String {
        let start = MonotonicClock.nowMs()
        let ran = await hands.run(script)
        guard ran.end == .finished else { throw TestFailure(message: "\(what): \(ran.end), after \(ran.steps.suffix(3))") }
        print(String(format: "   %@: %.0f ms for %d steps", what, MonotonicClock.nowMs() - start, ran.steps.count))
        return ran.value ?? ""
    }
    func text() async throws -> String { try await apps.read(textChars: 6_000).text }

    _ = try await does("for (let i = 0; i < 5; i++) click(find('Next'))", "five times Next")
    var seen = try await text()
    try expect(seen.contains("Step 6 of 6"), "after five times Next: \(seen.prefix(300))")

    _ = try await does("const all = page().controls.filter(c => c.role === 'textbox' && c.name.startsWith('Field')); all.forEach((f, i) => type(f, 'Value ' + (i + 1)))", "a form of ten fields")
    let values = try await apps.read(textChars: 0).elements.filter { $0.role == "textbox" && $0.name.hasPrefix("Field") }.compactMap(\.value)
    try expectEqual(values.sorted(), (1...10).map { "Value \($0)" }.sorted())

    _ = try await does("menu('File > Mark > Stamp')", "an item in a menu's own menu")
    seen = try await text()
    try expect(seen.contains("Stamped"), "the menu item did nothing")

    _ = try await does("click(find('Options')); wait(); click(find('Play sounds')); click(find('Done'))", "a setting in a dialog")
    seen = try await text()
    try expect(seen.contains("Sounds on"), "the setting isn't on")

    let count = try await does("const t = page().controls.find(c => c.name === 'Prices' || c.role === 'table' || c.role === 'row'); click(t); paste(Array.from({length: 500}, (_, i) => ['Thing ' + i, String(i * 2)])); const list = page().controls.find(c => c.role === 'table'); return list ? rows(list).length : -1", "500 rows into a table")
    try expectEqual(count, "500")

    // A stop in the middle: what it says it did is what was done.
    let before = Int(try await text().components(separatedBy: "Step ").last?.prefix { $0.isNumber } ?? "") ?? 0
    let job = Task { await hands.run("for (let i = 0; i < 50; i++) click(find('Next'))") }
    try await Task.sleep(for: .milliseconds(400))
    job.cancel()
    let stopped = await job.value
    try expectEqual(stopped.end, .stopped)
    try await Task.sleep(for: .milliseconds(300))
    let now = Int(try await text().components(separatedBy: "Step ").last?.prefix { $0.isNumber } ?? "") ?? 0
    try await Task.sleep(for: .milliseconds(300))
    let later = Int(try await text().components(separatedBy: "Step ").last?.prefix { $0.isNumber } ?? "") ?? 0
    try expect(now == later && now - before < 50 && now - before - stopped.steps.count <= 1, "it went on after the stop: \(before), \(now), \(later), \(stopped.steps.count) steps")
}

private func testControlName() async throws {
    func name(_ major: Int, _ minor: Int) -> String { PermissionsManager.controlName(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)) }
    try expectEqual([name(14, 0), name(26, 4), name(27, 0), name(27, 2), name(27, 3), name(28, 0)], [
        "Accessibility", "Accessibility", "Device Control and Data Access", "Device Control and Data Access", "System & App Protection Override", "System & App Protection Override",
    ])
}

/// A window with a button that asks a question, like choosing another agent in Settings. Started as `cloudglide-tests --made-up-question`.
@MainActor
final class MadeUpQuestion: NSObject, NSApplicationDelegate, ObservableObject {
    nonisolated static let argument = "--made-up-question"
    @Published var heard = "Nothing"
    @Published var ticks = 0
    private var window: NSWindow?

    private struct Content: View {
        @ObservedObject var owner: MadeUpQuestion
        var body: some View {
            VStack(spacing: 20) {
                Text(verbatim: "Heard \(owner.heard), tick \(owner.ticks)")
                Button("Switch") {
                    Task { owner.heard = await SmallWindow.ask("Use the other one?", "Made up.", buttons: ["Use it", "Cancel"]) == 0 ? "yes" : "no" }
                }
                // How it was until build 126.
                Button("Hold up") { owner.heard = SmallWindow.askBeforeStart("Use the other one?", "Made up.", buttons: ["Use it", "Cancel"]) == 0 ? "yes" : "no" }
            }
            .frame(width: 360, height: 200)
        }
    }

    static func run() {
        let app = NSApplication.shared, owner = MadeUpQuestion()
        app.setActivationPolicy(.regular)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Made-up settings"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Content(owner: self))
        window.setFrameOrigin(NSPoint(x: 60, y: 120))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        Task { while true { try? await Task.sleep(for: .milliseconds(100)); ticks += 1 } }
    }
}

/// Clicked with the real pointer: pressing through Accessibility goes another way, and would not have found the freeze.
private func testQuestion() async throws {
    guard AXIsProcessTrusted() else { return print("   not checked: this Mac doesn't let the tests use Accessibility") }
    func open() throws -> Process {
        let process = Process()
        process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [MadeUpQuestion.argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
    func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var out: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    /// Everything with words in it, and the middle of it.
    func things(_ pid: pid_t) -> [(words: String, middle: CGPoint)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var open = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [], out: [(String, CGPoint)] = []
        // Behind a locked screen an app can be its own window, so this could go round for ever.
        var looked = 0
        while let next = open.popLast(), out.count < 200, looked < 1_000 {
            looked += 1
            // The menu bar lists files and programs of this Mac, which don't belong in a log.
            if value(next, kAXRoleAttribute) as? String == kAXMenuBarRole { continue }
            open += value(next, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let words = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { value(next, $0) as? String }.first { !$0.isEmpty }
            var place = CGPoint.zero, size = CGSize.zero
            if let words, let at = value(next, kAXPositionAttribute), let big = value(next, kAXSizeAttribute),
               AXValueGetValue(at as! AXValue, .cgPoint, &place), AXValueGetValue(big as! AXValue, .cgSize, &size) {
                out.append((words, CGPoint(x: place.x + size.width / 2, y: place.y + size.height / 2)))
            }
        }
        return out
    }
    func find(_ words: String, in pid: pid_t, seconds: Double = 4) async throws -> CGPoint? {
        let end = MonotonicClock.nowMs() + seconds * 1_000
        while MonotonicClock.nowMs() < end {
            if let found = things(pid).first(where: { $0.words.contains(words) }) { return found.middle }
            try await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }
    let hand = MacOSInputController()
    func click(_ words: String, in pid: pid_t) async throws {
        guard let place = try await find(words, in: pid, seconds: 8) else { throw TestFailure(message: "no \(words) among the \(things(pid).count) things in its windows. \(screenState())") }
        try await hand.click(at: place)
    }
    func ticks(_ pid: pid_t) -> Int { things(pid).compactMap { $0.words.components(separatedBy: "tick ").last.flatMap(Int.init) }.first ?? -1 }

    let now = try open()
    defer { now.terminate() }
    let pid = now.processIdentifier
    for round in 1...10 {
        let (button, heard) = round % 2 == 1 ? ("Cancel", "Heard no") : ("Use it", "Heard yes")
        try await click("Switch", in: pid)
        guard try await find("Use it", in: pid) != nil else { throw TestFailure(message: "no question came") }
        let before = ticks(pid)
        try await Task.sleep(for: .milliseconds(500))
        try expect(ticks(pid) > before, "the app stands still while it asks: \(before), \(ticks(pid))")
        try await click(button, in: pid)
        guard try await find(heard, in: pid, seconds: 2) != nil else {
            let front = NSWorkspace.shared.frontmostApplication, place = try await find(button, in: pid, seconds: 0.2)
            let state = "in front: \(front?.localizedName ?? "none") \(front?.processIdentifier == pid), pointer \(CGEvent(source: nil)?.location ?? .zero), button \(place ?? .zero)"
            // Something of macOS may lie on top of it.
            let open = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).filter { window in
                guard let place, let box = window[kCGWindowBounds as String] as? [String: Any], let rect = CGRect(dictionaryRepresentation: box as CFDictionary) else { return false }
                return rect.contains(place)
            }.map { "\($0[kCGWindowOwnerName as String] ?? "?") at level \($0[kCGWindowLayer as String] ?? "?")" }
            try await click(button, in: pid)
            let second = try await find(heard, in: pid, seconds: 2) != nil
            throw TestFailure(message: "round \(round), \(button) did nothing. \(state), windows there: \(open). A second click \(second ? "works" : "does nothing"): \(things(pid).map(\.words))")
        }
        try expect(try await find("Use it", in: pid, seconds: 0.1) == nil, "the question stayed")
    }

    // The old way, to know that this test would have found it.
    let old = try open()
    defer { kill(old.processIdentifier, SIGKILL) }
    try await click("Hold up", in: old.processIdentifier)
    let asked = try await find("Cancel", in: old.processIdentifier) != nil
    if asked { try await click("Cancel", in: old.processIdentifier) }
    let answered = try await find("Heard no", in: old.processIdentifier, seconds: 2) != nil
    print("   the old way: the question \(asked ? "came" : "never came"), and a click on Cancel \(answered ? "worked" : "did nothing")")
}
