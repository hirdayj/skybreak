import AppKit
import ApplicationServices
import CloudglideCore
import Foundation

/// Adds Skybreak's extension to a browser, the way a person would: opens the page for extensions, switches on Developer mode and picks the
/// folder. Only after a click on "Connect it for me". Things are found by the names the browser and macOS give them inside, never by the
/// words on them, so the language doesn't matter. The pointer isn't used.
public struct ExtensionConnector: Sendable {
    public enum Step: Int, Sendable { case page, developer, folder }
    /// Where it got stuck. The owner goes on by hand from there.
    public struct Stuck: Error, Sendable { public let step: Step; public let detail: String }

    let input: MacOSInputController
    public init(input: MacOSInputController) { self.input = input }

    /// `begins` hears about each step as it starts. Ends when the folder was handed over. Whether the extension answers is for the caller to see.
    public func connect(_ pid: pid_t, folder: URL, begins: @escaping @MainActor @Sendable (Step) -> Void) async throws {
        await begins(.page)
        guard AXIsProcessTrusted() else { throw Stuck(step: .page, detail: "no access") }
        Self.reads(pid, true)
        defer { Self.reads(pid, false) }
        try await openPage(pid)
        await begins(.developer)
        guard let toggle = try await soon(4, { Self.page(pid).flatMap { Self.find("devMode", in: $0) } }) else { throw Stuck(step: .developer, detail: "no switch. " + Self.outline(pid)) }
        if !Self.isOn(toggle) { _ = toggle.press() }
        guard let add = try await soon(4, { Self.page(pid).flatMap { page in Self.find("devMode", in: page).map(Self.isOn) == true ? Self.find("loadUnpacked", in: page) : nil } }) else {
            throw Stuck(step: .developer, detail: "the switch stays off. " + Self.outline(pid))
        }
        await begins(.folder)
        try await pick(folder, with: add, in: pid)
    }

    // MARK: The page

    /// Chrome keeps what is on a page to itself until this is on. It changes how the browser's windows move, so only while it connects.
    /// Chrome says it failed (-25208) and does it all the same, seen in Chrome on December 27, 2026.
    public static func reads(_ pid: pid_t, _ on: Bool) {
        AXUIElementSetAttributeValue(AppThing.app(pid).element, "AXEnhancedUserInterface" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// How far the owner is by hand: the page is open, Developer mode is on, and where its switch is on the screen.
    public static func seen(_ pid: pid_t) -> (page: Bool, developer: Bool, place: CGRect?) {
        guard AXIsProcessTrusted(), let page = page(pid) else { return (false, false, nil) }
        let toggle = find("devMode", in: page)
        return (true, toggle.map(isOn) == true, toggle?.place)
    }

    private func openPage(_ pid: pid_t) async throws {
        try await front(pid, .page)
        if Self.page(pid) != nil { return }
        // Without a window there is nothing to type in.
        if AppThing.app(pid).things(kAXWindowsAttribute).isEmpty {
            try await input.press("cmd+n", in: pid)
            _ = try await soon(3) { AppThing.app(pid).things(kAXWindowsAttribute).first }
        }
        // A tab of its own, so that nothing the owner has open goes away.
        try await input.press("cmd+t", in: pid)
        try await input.press("cmd+l", in: pid)
        try await Task.sleep(for: .milliseconds(150))
        try await input.type("chrome://extensions/", into: pid)
        try await input.press("return", in: pid)
        guard try await soon(6, { Self.page(pid) }) != nil else { throw Stuck(step: .page, detail: Self.outline(pid)) }
    }

    /// Keys only ever go to the browser.
    private func front(_ pid: pid_t, _ step: Step) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw Stuck(step: step, detail: "it isn't running") }
        for _ in 0..<30 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return }
            app.activate()
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Stuck(step: step, detail: "it doesn't come to the front")
    }

    /// The page for extensions, in the window in front.
    static func page(_ pid: pid_t) -> AppThing? {
        let app = AppThing.app(pid)
        guard let window = (app.thing(kAXFocusedWindowAttribute) ?? app.thing(kAXMainWindowAttribute) ?? app.things(kAXWindowsAttribute).first)?.limit(300) else { return nil }
        return search(window) { $0.role == "AXWebArea" && ($0.value("AXURL") as? URL)?.host == "extensions" }
    }

    static func isOn(_ toggle: AppThing) -> Bool { (toggle.value(kAXValueAttribute) as? NSNumber)?.intValue == 1 }

    static func find(_ id: String, in thing: AppThing) -> AppThing? { search(thing) { $0.text("AXDOMIdentifier") == id } }

    /// Nearest first. Such a page has some hundred things in it.
    private static func search(_ start: AppThing, _ fits: (AppThing) -> Bool) -> AppThing? {
        var level = [start], seen = 0
        while !level.isEmpty, seen < 2_500 {
            var next: [AppThing] = []
            for thing in level {
                seen += 1
                if fits(thing.limit(300)) { return thing }
                next += thing.children
            }
            level = next
        }
        return nil
    }

    // MARK: The folder

    private func pick(_ folder: URL, with add: AppThing, in pid: pid_t) async throws {
        try await front(pid, .folder)
        _ = add.press()
        guard try await soon(6, { Self.panel(pid) }) != nil else { throw Stuck(step: .folder, detail: "no window to choose from. " + Self.outline(pid)) }
        try await Task.sleep(for: .milliseconds(300))
        try await input.press("cmd+shift+g", in: pid)
        guard let field = try await soon(3, { Self.panel(pid).flatMap { Self.search($0) { $0.text(kAXIdentifierAttribute) == "PathTextField" } } }) else {
            throw Stuck(step: .folder, detail: "nowhere to type the folder. " + Self.outline(pid))
        }
        try await input.press("cmd+a", in: pid)
        try await input.type(folder.path, into: pid)
        guard try await soon(3, { field.text(kAXValueAttribute).hasPrefix(folder.path) ? field : nil }) != nil else {
            throw Stuck(step: .folder, detail: "the folder's name didn't get there: \(field.text(kAXValueAttribute))")
        }
        try await Task.sleep(for: .milliseconds(250))
        try await input.press("return", in: pid)
        guard let open = try await soon(4, { Self.panel(pid).flatMap { panel -> AppThing? in
            guard Self.search(panel, { $0.text(kAXIdentifierAttribute) == "PathTextField" }) == nil else { return nil }
            return Self.search(panel) { $0.text(kAXIdentifierAttribute) == "OKButton" && $0.value(kAXEnabledAttribute) as? Bool == true }
        } }) else { throw Stuck(step: .folder, detail: "nothing to press at the end. " + Self.outline(pid)) }
        _ = open.press()
        guard try await soon(5, { Self.panel(pid) == nil ? true : nil }) != nil else { throw Stuck(step: .folder, detail: "the window stays open. " + Self.outline(pid)) }
    }

    /// The window of macOS to choose a folder in, on its own or on the browser's.
    private static func panel(_ pid: pid_t) -> AppThing? {
        let app = AppThing.app(pid)
        for window in app.things(kAXWindowsAttribute) + [app.thing(kAXFocusedWindowAttribute)].compactMap({ $0 }) {
            for thing in [window] + window.limit(300).children where thing.limit(300).text(kAXIdentifierAttribute) == "open-panel" { return thing }
        }
        return nil
    }

    // MARK: Waiting

    private func soon<T>(_ seconds: Double, _ look: () -> T?) async throws -> T? {
        let end = MonotonicClock.nowMs() + seconds * 1_000
        while true {
            if let found = look() { return found }
            guard MonotonicClock.nowMs() < end else { return nil }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// What it is made of, for finding out why it got stuck: names from inside only, never a title, an address or words the owner could have there.
    static func outline(_ pid: pid_t) -> String {
        let app = AppThing.app(pid)
        var lines: [String] = [], level = app.things(kAXWindowsAttribute), depth = 0
        while !level.isEmpty, depth < 40, lines.count < 220 {
            var next: [AppThing] = []
            for thing in level {
                let id = thing.limit(300).text(kAXIdentifierAttribute), dom = thing.text("AXDOMIdentifier")
                if depth < 3 || !id.isEmpty || !dom.isEmpty { lines.append("\(depth):\(thing.role)" + (id.isEmpty ? "" : "#" + id) + (dom.isEmpty ? "" : "@" + dom)) }
                next += thing.children
            }
            (level, depth) = (Array(next.prefix(400)), depth + 1)
        }
        return lines.joined(separator: " ")
    }
}

extension AppThing {
    func press() -> Bool { AXUIElementPerformAction(element, kAXPressAction as CFString) == .success }
}
