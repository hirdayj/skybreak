import AppKit
import ApplicationServices
import Carbon
import CloudglideCore
import SkybreakPage

/// The app in front as a page. The page lane talks to it like it talks to Chrome: it reads text, presses a control by its number
/// and hears what changed. No picture is taken and nothing is sent anywhere from here.
///
/// How typing is checked, and what counts as the same thing again, was worked out from Freefall
/// (`FreefallClient/Executor.swift`, MIT).
public final class MacAppBrowser: AppBrowser, @unchecked Sendable {
    /// Which app this is about, when no step has said so yet. Nil without one.
    private let front: @Sendable () -> pid_t?
    private let input: MacOSInputController
    /// Everything that asks an app something runs here, one after another, and never on the main thread.
    private let queue = DispatchQueue(label: "skybreak.app-reader", qos: .userInitiated)
    private let news = AppNews()

    /// Only touched on `queue`.
    private struct Seen {
        var held: [String: AppPageReader.Held] = [:]
        var numbers: [Key: String] = [:]
        var windows: [Key: Int] = [:]
        var menus: (lines: [String], at: Double)?
        var next = 1
        var reads = 0
        /// What the last look saw, in one number, and how much text it asked for.
        var shown: (all: Int, letters: Int)?
    }
    private var apps: [pid_t: Seen] = [:]
    private var current: pid_t?

    /// Two handles for the same thing are equal, though they aren't the same object.
    private struct Key: Hashable {
        let element: AXUIElement
        static func == (a: Key, b: Key) -> Bool { CFEqual(a.element, b.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    }

    public init(input: MacOSInputController, front: @escaping @Sendable () -> pid_t? = MacAppBrowser.inFront) {
        self.input = input
        self.front = front
    }

    /// Not Skybreak itself.
    public static func inFront() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app.processIdentifier
    }

    /// Quick enough to ask before every request: whether there is an app in front that may be read.
    public static func canRead(_ pid: pid_t) -> Bool {
        guard AXIsProcessTrusted(), pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        return !isPrivate(app, window: "")
    }

    private static func isPrivate(_ app: NSRunningApplication, window: String) -> Bool {
        let id = app.bundleIdentifier ?? ""
        return AccessibilityService.isForbiddenBundleID(id) || PrivateSites.isVault(bundleID: id, app: app.localizedName ?? "", window: window)
    }

    private func work<T: Sendable>(_ job: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in queue.async { done.resume(with: Result { try job() }) } }
    }
    private func pause(_ ms: Double) async throws { try await Task.sleep(nanoseconds: UInt64(ms * 1_000_000)) }

    // MARK: Reading

    public func tabList() async throws -> TabList { throw PageBrowserError.unavailable }

    public func read(textChars: Int) async throws -> PageSnapshot {
        guard let pid = try await work({ [self] in current }) ?? front() else { throw PageBrowserError.unavailable }
        return try await read(pid, textChars: textChars)
    }

    public func read(tab: Int, textChars: Int) async throws -> PageSnapshot {
        guard let pid = PageSnapshot.app(ofNumber: tab) else { throw PageBrowserError.unavailable }
        return try await read(pid, textChars: textChars)
    }

    private func read(_ pid: pid_t, textChars: Int) async throws -> PageSnapshot {
        guard Self.canRead(pid) else { throw AXIsProcessTrusted() && NSRunningApplication(processIdentifier: pid) != nil ? PageBrowserError.sensitiveSite : PageBrowserError.unavailable }
        news.listen(to: pid)
        // Such an app builds its list only now. It is there after a moment.
        if try await work({ HiddenContent.show(pid) }) {
            for _ in 0..<12 {
                try await pause(100)
                if try await look(pid, letters: textChars).elements.count > 8 { break }
            }
        }
        return try await look(pid, letters: textChars)
    }

    private func look(_ pid: pid_t, letters: Int) async throws -> PageSnapshot { try await work { [self] in try snapshot(pid, letters: letters) } }

    /// The window the person works in.
    private static func window(of app: AppThing) -> AppThing? {
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] { if let window = app.thing(name)?.limit(AppReader.oneMs) { return window } }
        if let window = app.things(kAXWindowsAttribute).first(where: { $0.limit(AppReader.oneMs).value(kAXMinimizedAttribute) as? Bool != true }) { return window }
        // The desktop with its files is no window. It hangs off Finder itself.
        return app.children.first { $0.limit(AppReader.oneMs).role == "AXScrollArea" }
    }

    private func snapshot(_ pid: pid_t, letters: Int) throws -> PageSnapshot {
        let start = MonotonicClock.nowMs()
        guard let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated else { throw PageBrowserError.unavailable }
        var seen = apps[pid] ?? Seen()
        let app = AppThing.app(pid)
        if case .failed = app.ask(kAXRoleAttribute) { throw PageBrowserError.unsure }
        let window = Self.window(of: app)
        let title = window?.text(kAXTitleAttribute) ?? ""
        guard !Self.isPrivate(running, window: title) else { throw PageBrowserError.sensitiveSite }
        let focus = app.thing(kAXFocusedUIElementAttribute)
        let reader = AppPageReader(window: window, app: app, focus: focus, letters: letters) { thing in
            let key = Key(element: thing.element)
            if let known = seen.numbers[key] { return known }
            let id = "e\(seen.next)"
            seen.next += 1
            seen.numbers[key] = id
            return id
        }
        // The first look at an app is slower, because the app wakes up its own lists.
        let found = reader.read(until: start + (seen.reads == 0 ? 900 : AppReader.allMs))
        if PrivateSites.isPrivate(address: found.address) { throw PageBrowserError.sensitiveSite }
        seen.shown = AppPageReader.seen(found).map { ($0, letters) }
        seen.held = Dictionary(found.held.map { ($0.element.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Menus change little. They are looked up again now and then, and always just before one is chosen.
        if seen.menus.map({ start - $0.at > 30_000 }) ?? true {
            let lines = AppMenus.list(app, until: MonotonicClock.nowMs() + 250)
            if !lines.isEmpty { seen.menus = (lines, MonotonicClock.nowMs()) }
        }
        let number = window.map { window -> Int in
            let key = Key(element: window.element)
            if let known = seen.windows[key] { return known }
            seen.windows[key] = seen.windows.count + 1
            return seen.windows.count
        } ?? 0
        seen.reads += 1
        // Things that are gone would pile up in a long task.
        if seen.numbers.count > 6_000 { let now = Set(seen.held.keys); seen.numbers = seen.numbers.filter { now.contains($0.value) } }
        apps[pid] = seen
        current = pid

        var elements: [PageElement] = [], ids: Set<String> = []
        for held in found.held where ids.insert(held.element.id).inserted { elements.append(held.element) }
        var page = PageSnapshot(
            tabID: PageSnapshot.number(ofApp: pid), docID: "app-\(pid)-\(number)", seq: seen.reads, url: found.address, title: title.nonEmpty ?? running.localizedName ?? "", elements: elements,
            text: String(found.text.prefix(letters)), drawn: window != nil && (elements.filter { !["Close", "Minimize", "Full screen"].contains($0.name) }.count < 3 || found.painted > 0.5 && elements.count < 12),
            readMs: MonotonicClock.nowMs() - start)
        page.app = AppFacts(
            name: running.localizedName ?? "", bundleID: running.bundleIdentifier ?? "", window: title, dialog: found.dialog, menus: seen.menus?.lines ?? [], targets: seen.held.mapValues(\.target),
            focus: AppReader.focused(front: pid), behind: NSWorkspace.shared.frontmostApplication?.processIdentifier != pid)
        return page
    }

    public func followFront() async { try? await work { [self] in current = nil } }

    public func settle() async { if let pid = (try? await work { [self] in current }) ?? front() { await quiet(pid) } }
    public func settle(tab: Int) async { if let pid = PageSnapshot.app(ofNumber: tab) { await quiet(pid) } }

    /// Until the app has said nothing new for a moment.
    private func quiet(_ pid: pid_t, most: Double = 1_200, still: Double = 90) async {
        let start = MonotonicClock.nowMs()
        while MonotonicClock.nowMs() - start < most, !Task.isCancelled {
            let last = max(news.lastAt(pid), start)
            if MonotonicClock.nowMs() - last >= still { return }
            try? await pause(15)
        }
    }

    // MARK: Steps

    /// What can be seen of an app at a glance, before and after a step.
    private struct Glance: Equatable { var window: Int, sheets: Int, title: String, focus: Int, words: String }
    private func glance(_ pid: pid_t, _ thing: AppThing?) -> Glance {
        let app = AppThing.app(pid), window = Self.window(of: app)
        return Glance(
            window: window.map { Int(bitPattern: CFHash($0.element)) } ?? 0, sheets: AppPageReader.onTop(app: app, window: window).count, title: window?.text(kAXTitleAttribute) ?? "",
            focus: app.thing(kAXFocusedUIElementAttribute).map { Int(bitPattern: CFHash($0.element)) } ?? 0,
            words: thing.map { "\($0.value(kAXValueAttribute).map { "\($0)" } ?? "")|\($0.value(kAXSelectedAttribute) as? Bool ?? false)|\($0.value(kAXEnabledAttribute) as? Bool ?? true)|\($0.text(kAXTitleAttribute))" } ?? "")
    }

    private func pid(of page: PageSnapshot) throws -> pid_t {
        guard page.app != nil, let pid = PageSnapshot.app(ofNumber: page.tabID) else { throw PageBrowserError.unavailable }
        guard Self.canRead(pid) else { throw PageBrowserError.sensitiveSite }
        return pid
    }

    /// The same thing as in the list, still there, and nothing new on top of it.
    private func check(_ id: String, _ pid: pid_t, _ page: PageSnapshot) throws -> AppPageReader.Held {
        guard let held = apps[pid]?.held[id], AppPageReader.same(held) else { throw PageBrowserError.stale }
        let app = AppThing.app(pid), window = Self.window(of: app)
        if let window { guard apps[pid]?.windows[Key(element: window.element)].map({ page.docID == "app-\(pid)-\($0)" }) ?? false else { throw PageBrowserError.stale } }
        let dialog = AppPageReader.onTop(app: app, window: window).first { AppRole.isDialog(role: $0.role, subrole: "") }
        if dialog != nil, page.app?.dialog.isEmpty != false { throw PageBrowserError.stale }
        return held
    }

    /// Whether the window shows something else than at the last look. For apps that never say that something changed, such as Calculator.
    private func looksDifferent(_ pid: pid_t) -> Bool {
        guard let before = apps[pid]?.shown else { return false }
        let app = AppThing.app(pid)
        let reader = AppPageReader(window: Self.window(of: app), app: app, focus: nil, letters: before.letters) { _ in "" }
        guard let now = AppPageReader.seen(reader.read(until: MonotonicClock.nowMs() + AppReader.allMs)), now != before.all else { return false }
        apps[pid]?.shown = (now, before.letters)
        return true
    }

    /// Does it, and says whether anything changed. An app that says nothing and looks the same after 400 ms didn't react.
    private func step(_ pid: pid_t, _ page: PageSnapshot, on thing: AppThing? = nil, wait: Double = 400, _ act: () async throws -> Void) async throws -> PageEffect {
        let box = thing
        let before = try await work { [self] in glance(pid, box) }, count = news.count(pid)
        try Task.checkCancellation()
        try await act()
        let start = MonotonicClock.nowMs()
        var changed = false, nextLook = 60.0
        while !changed, MonotonicClock.nowMs() - start < wait {
            try await pause(20)
            changed = news.count(pid) != count
            if !changed { changed = try await work { [self] in glance(pid, box) } != before }
            // A whole look takes longer than the rest, so only now and then.
            if !changed, MonotonicClock.nowMs() - start > nextLook {
                changed = try await work { [self] in looksDifferent(pid) }
                nextLook = MonotonicClock.nowMs() - start + 120
            }
        }
        if changed { await quiet(pid, most: 700, still: 60) }
        let now = NSWorkspace.shared.frontmostApplication?.processIdentifier, reacted = changed
        return try await work { [self] in
            let after = glance(pid, box)
            // An app that closed or gave way to another one is another page.
            let gone = NSRunningApplication(processIdentifier: pid)?.isTerminated ?? true
            if gone { current = nil }
            return PageEffect(changed: reacted, newPage: gone || after.window != before.window || after.sheets != before.sheets || now != pid && page.app?.behind == false)
        }
    }

    public func perform(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect {
        if case .inApp(.go(let name)) = action { return try await go(to: name) }
        let pid = try self.pid(of: page)
        switch action {
        case .click(let id): return try await press(id, pid, page)
        case .doubleClick(let id):
            let held = try await work { [self] in try check(id, pid, page) }
            if held.thing.actions.contains("AXOpen") {
                return try await step(pid, page, on: held.thing) { _ = try await work { AXUIElementPerformAction(held.thing.element, "AXOpen" as CFString) == .success } }
            }
            return try await mouse(held, pid, page, clicks: 2)
        case .rightClick(let id):
            let held = try await work { [self] in try check(id, pid, page) }
            if held.thing.actions.contains(kAXShowMenuAction) {
                // The app answers only when the menu is closed again, so nobody waits for the answer.
                return try await step(pid, page, on: held.thing, wait: 800) { detached(held.thing, kAXShowMenuAction) }
            }
            return try await mouse(held, pid, page, right: true)
        case .type(let id, let text): return try await type(text, into: id, pid, page)
        case .select(let id, let option): return try await choose(option, in: id, pid, page)
        case .scroll(let dx, let dy): return try await scroll(dx, dy, pid, page)
        case .press(let key): return try await keys(key, pid, page)
        case .small(.keys(let keys)): return try await self.keys(keys.keys, pid, page)
        case .inApp(.keys(let keys)): return try await self.keys(keys, pid, page)
        case .inApp(.menu(let path)): return try await menu(path, pid, page)
        case .drag: throw PageBrowserError.refused("dragging in an app needs a picture. Write too_hard, unless there is a menu item for it")
        case .hover: throw PageBrowserError.refused("nothing happens by pointing in an app. Click it, or look in the menus")
        default: throw PageBrowserError.refused("that only works in the browser")
        }
    }

    private func detached(_ thing: AppThing, _ action: String) {
        DispatchQueue.global(qos: .userInitiated).async { AXUIElementPerformAction(thing.limit(1_000).element, action as CFString) }
    }

    private static let opensMenu: Set<String> = ["AXPopUpButton", "AXMenuButton", "AXMenuBarItem", "AXComboBox"]

    private func press(_ id: String, _ pid: pid_t, _ page: PageSnapshot) async throws -> PageEffect {
        let held = try await work { [self] in try check(id, pid, page) }
        guard try await work({ AppPageReader.isEnabled(held.thing) }) else { throw PageBrowserError.refused("it is greyed out right now") }
        if AppRole.fields.contains(held.element.role), !Self.opensMenu.contains(held.role) {
            return try await step(pid, page, on: held.thing) { if try await !focus(held.thing, pid) { try await click(held, pid) } }
        }
        let can = held.thing.actions
        if can.contains(kAXPressAction) {
            if Self.opensMenu.contains(held.role) { return try await step(pid, page, on: held.thing, wait: 800) { detached(held.thing, kAXPressAction) } }
            return try await step(pid, page, on: held.thing) {
                let result = try await work { AXUIElementPerformAction(held.thing.limit(600).element, kAXPressAction as CFString) }
                switch result {
                // A button that opens a dialog may not answer until the dialog is closed. It was pressed, so never press again.
                case .success, .cannotComplete: break
                case .invalidUIElement: throw PageBrowserError.stale
                default: try await click(held, pid)
                }
            }
        }
        // A row or a cell is chosen, not pressed.
        if ["row", "treeitem", "cell"].contains(held.element.role) {
            return try await step(pid, page, on: held.thing) {
                let chosen = try await work {
                    // The name of a file lies in a box of its own, and the list knows only the box.
                    var one = held.thing
                    for _ in 0..<3 {
                        if one.canSet(kAXSelectedAttribute), one.set(kAXSelectedAttribute, kCFBooleanTrue), one.value(kAXSelectedAttribute) as? Bool == true { return true }
                        guard let list = one.parent?.limit(AppReader.oneMs), !["AXWindow", "AXApplication"].contains(list.role) else { return false }
                        for name in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] where list.canSet(name) && list.set(name, [one.element] as CFArray) {
                            if one.value(kAXSelectedAttribute) as? Bool == true || list.things(name).contains(where: { CFEqual($0.element, one.element) }) { return true }
                        }
                        if ["AXList", "AXTable", "AXOutline", "AXGrid", "AXBrowser"].contains(list.role) { return false }
                        one = list
                    }
                    return false
                }
                if !chosen { try await click(held, pid) }
            }
        }
        return try await mouse(held, pid, page)
    }

    /// With the pointer, for what can't be pressed by its handle.
    public func realClick(_ id: String, on page: PageSnapshot) async throws -> PageEffect {
        let pid = try self.pid(of: page)
        let held = try await work { [self] in try check(id, pid, page) }
        return try await mouse(held, pid, page)
    }

    private func mouse(_ held: AppPageReader.Held, _ pid: pid_t, _ page: PageSnapshot, right: Bool = false, clicks: Int = 1) async throws -> PageEffect {
        try await step(pid, page, on: held.thing, wait: 700) { try await click(held, pid, right: right, clicks: clicks) }
    }

    private func click(_ held: AppPageReader.Held, _ pid: pid_t, right: Bool = false, clicks: Int = 1) async throws {
        _ = try? await work { AXUIElementPerformAction(held.thing.element, "AXScrollToVisible" as CFString) }
        try await comeForward(pid)
        let point = try await work { () -> CGPoint in
            guard let place = held.thing.place, place.width > 0, place.height > 0 else { throw PageBrowserError.stale }
            let point = CGPoint(x: place.midX, y: place.midY)
            // Another window can lie over it. Then a click would land on that one.
            var under: AXUIElement?
            if AXUIElementCopyElementAtPosition(AppThing(AXUIElementCreateSystemWide()).limit(AppReader.oneMs * 2).element, Float(point.x), Float(point.y), &under) == .success, let under, AppThing(under).pid != pid {
                throw PageBrowserError.refused("another window covers it")
            }
            return point
        }
        try Task.checkCancellation()
        try await input.click(at: point, right: right, clicks: clicks)
    }

    private func comeForward(_ pid: pid_t) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw PageBrowserError.unavailable }
        if app.isHidden { app.unhide() }
        try await work { if let window = Self.window(of: AppThing.app(pid)) { AXUIElementPerformAction(window.element, kAXRaiseAction as CFString) } }
        if app.isActive { return }
        app.activate()
        for _ in 0..<30 {
            if app.isActive { return }
            try await pause(20)
        }
        throw PageBrowserError.refused("the app didn't come to the front")
    }

    private func focus(_ thing: AppThing, _ pid: pid_t) async throws -> Bool {
        try await work {
            func has() -> Bool { AppThing.app(pid).thing(kAXFocusedUIElementAttribute).map { CFEqual($0.element, thing.element) } ?? false }
            if has() { return true }
            guard thing.canSet(kAXFocusedAttribute), thing.set(kAXFocusedAttribute, kCFBooleanTrue) else { return false }
            for _ in 0..<10 { if has() || thing.value(kAXFocusedAttribute) as? Bool == true { return true }; usleep(10_000) }
            return false
        }
    }

    // MARK: Typing

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
    }
    /// Editors on web pages say "one empty line" when they are empty, and add one at the end.
    static func arrived(_ text: String, before: String, now: String, replaces: Bool) -> Bool {
        let wanted = plain(text), old = plain(before), new = plain(now)
        if replaces { return new == wanted || new == wanted + "\n" || new.trimmingCharacters(in: .whitespacesAndNewlines) == wanted.trimmingCharacters(in: .whitespacesAndNewlines) }
        return new != old && new.components(separatedBy: wanted).count > old.components(separatedBy: wanted).count
    }

    private static func value(_ thing: AppThing) -> String? { thing.value(kAXValueAttribute) as? String }
    private static func range(_ start: Int, _ length: Int) -> CFTypeRef? {
        var range = CFRange(location: start, length: length)
        return AXValueCreate(.cfRange, &range)
    }

    /// In a field it replaces what is there, in a document it goes where the cursor is. Read back each time, so the next step
    /// never builds on something that didn't arrive.
    private func type(_ text: String, into id: String, _ pid: pid_t, _ page: PageSnapshot) async throws -> PageEffect {
        let held = try await work { [self] in try check(id, pid, page) }
        guard !held.target.secure else { throw PageBrowserError.refused("I don't type into password fields") }
        let thing = held.thing, isCell = ["cell", "row", "table", "list"].contains(held.element.role)
        let replaces = !held.target.document && !isCell
        // The check just before typing: the focus may have gone to a password field meanwhile.
        let ready = try await focus(thing, pid)
        if !ready { try await click(held, pid) }
        let now = try await work { AppReader.focused(front: pid) }
        guard !now.secure else { throw PageBrowserError.refused("the cursor is in a password field") }
        guard now.read != .failed else { throw PageBrowserError.unsure }
        if isCell { return try await step(pid, page, on: thing) { try await input.type(text, into: pid) } }

        let before = try await work { Self.value(thing) ?? "" }
        if replaces, Self.plain(before) == Self.plain(text) { return PageEffect(changed: true) }
        return try await step(pid, page, on: thing) {
            let done = try await work { () -> Bool in
                func waits(_ replaces: Bool) -> Bool {
                    for _ in 0..<20 {
                        if let now = Self.value(thing), Self.arrived(text, before: before, now: now, replaces: replaces) { return true }
                        usleep(10_000)
                    }
                    return false
                }
                if replaces {
                    // Everything is chosen first, and only when that is certain is it replaced.
                    let length = before.utf16.count
                    if thing.canSet(kAXSelectedTextAttribute), let all = Self.range(0, length), length == 0 || thing.set(kAXSelectedTextRangeAttribute, all),
                       thing.set(kAXSelectedTextAttribute, text as CFString), waits(true) { return true }
                    let now = Self.value(thing)
                    // Something arrived, but not what was meant. The whole value sets it right.
                    if thing.canSet(kAXValueAttribute), thing.set(kAXValueAttribute, text as CFString), waits(true) { return true }
                    if now != before || Self.value(thing) != before { throw PageBrowserError.unsure }
                    return false
                }
                if thing.canSet(kAXSelectedTextAttribute), thing.set(kAXSelectedTextAttribute, text as CFString) {
                    if waits(false) { return true }
                    if Self.value(thing) != before { throw PageBrowserError.unsure }
                }
                return false
            }
            if done { return }
            // The app doesn't take it that way, so it gets the keys.
            if replaces, !before.isEmpty { try await input.press("cmd+a", in: pid) }
            if text.isEmpty { try await input.press("backspace", in: pid) } else { try await input.type(text, into: pid) }
            let arrived = try await work { () -> Bool in
                for _ in 0..<30 {
                    guard let now = Self.value(thing) else { return true }
                    if Self.arrived(text, before: before, now: now, replaces: replaces) { return true }
                    usleep(10_000)
                }
                return Self.value(thing) != before
            }
            if !arrived { throw PageBrowserError.refused("the field didn't take the text") }
        }
    }

    private func keys(_ keys: String, _ pid: pid_t, _ page: PageSnapshot) async throws -> PageEffect {
        let chord = keys.lowercased()
        // Never lock, log out or end an app by force.
        guard !["ctrl+cmd+q", "shift+cmd+q", "opt+shift+cmd+q", "opt+cmd+escape", "opt+shift+cmd+escape", "opt+cmd+esc"].contains(chord) else { throw PageBrowserError.refused("I don't press that") }
        let focus = try await work { AppReader.focused(front: pid) }
        if focus.secure, !["tab", "escape"].contains(chord) { throw PageBrowserError.refused("the cursor is in a password field") }
        // What the rules looked at must still have the cursor.
        if ["enter", "return", "space"].contains(chord), let was = page.app?.focus, was.read == .found, focus.role != was.role || focus.name != was.name { throw PageBrowserError.stale }
        return try await step(pid, page) { try await input.press(chord == "enter" ? "return" : chord, in: pid) }
    }

    // MARK: Lists, menus and scrolling

    private func choose(_ option: String, in id: String, _ pid: pid_t, _ page: PageSnapshot) async throws -> PageEffect {
        let held = try await work { [self] in try check(id, pid, page) }
        if held.role == "AXComboBox" || !Self.opensMenu.contains(held.role) {
            if AppRole.fields.contains(held.element.role) { return try await type(option, into: id, pid, page) }
            throw PageBrowserError.refused("it has no list to choose from")
        }
        return try await step(pid, page, on: held.thing, wait: 800) {
            detached(held.thing, kAXPressAction)
            var menu: AppThing?
            for _ in 0..<40 where menu == nil {
                try await pause(20)
                menu = try await work {
                    let app = AppThing.app(pid)
                    return held.thing.children.first { $0.role == "AXMenu" && $0.place != nil } ?? AppPageReader.onTop(app: app, window: Self.window(of: app)).first { $0.role == "AXMenu" }
                }
            }
            guard let menu else { throw PageBrowserError.refused("its list didn't open") }
            let names = try await work { menu.children.map { ($0, $0.text(kAXTitleAttribute)) } }
            let wanted = AppMenus.plain(option)
            let close = { [self] in _ = try? await work { AXUIElementPerformAction(menu.element, kAXCancelAction as CFString) } }
            guard let found = names.first(where: { AppMenus.plain($0.1) == wanted }) ?? names.first(where: { !wanted.isEmpty && AppMenus.plain($0.1).hasPrefix(wanted) }) else {
                await close()
                throw PageBrowserError.refused("there is no such choice. These are there: " + names.map(\.1).filter { !$0.isEmpty }.prefix(30).joined(separator: ", "))
            }
            if Task.isCancelled { await close(); throw CancellationError() }
            detached(found.0, kAXPressAction)
        }
    }

    private func menu(_ path: [String], _ pid: pid_t, _ page: PageSnapshot) async throws -> PageEffect {
        // Many items only work in the app that is in front.
        try await comeForward(pid)
        let found = try await work { AppMenus.find(path, in: AppThing.app(pid)) }
        switch found {
        case .missing(let there): throw PageBrowserError.refused("there is no such menu item." + (there.isEmpty ? "" : " These are there: \(there)"))
        case .off(let title): throw PageBrowserError.refused("\u{201C}\(title)\u{201D} is greyed out right now")
        case .item(let item):
            guard item.enabled else { throw PageBrowserError.refused("it is greyed out right now") }
            let effect = try await step(pid, page, wait: 900) { detached(item.thing, kAXPressAction) }
            try await work { [self] in apps[pid]?.menus = nil }
            return effect
        }
    }

    private func scroll(_ dx: Double, _ dy: Double, _ pid: pid_t, _ page: PageSnapshot) async throws -> PageEffect {
        let area = try await work { () -> (AppThing, CGRect)? in
            guard let window = Self.window(of: AppThing.app(pid)) else { return nil }
            var queue = [window], best: (AppThing, CGRect)?, seen = 0
            let end = MonotonicClock.nowMs() + 200
            while !queue.isEmpty, seen < 400, MonotonicClock.nowMs() < end {
                let thing = queue.removeFirst().limit(AppReader.oneMs)
                seen += 1
                let role = thing.role
                if role == "AXScrollArea", let place = thing.place, thing.thing(dy != 0 ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute) != nil {
                    // The one with the cursor in it would be right too, but the biggest is what people mean.
                    if place.width * place.height > (best.map { $0.1.width * $0.1.height } ?? 0) { best = (thing, place) }
                }
                if !["AXTable", "AXOutline", "AXList", "AXWebArea"].contains(role) { queue += thing.children }
            }
            return best
        }
        guard let (thing, place) = area else { throw PageBrowserError.refused("nothing here scrolls") }
        return try await step(pid, page, wait: 250) {
            let moved = try await work { () -> Bool in
                guard let bar = thing.thing(dy != 0 ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute), bar.canSet(kAXValueAttribute),
                      let now = (bar.value(kAXValueAttribute) as? NSNumber)?.doubleValue else { return false }
                let by = dy != 0 ? dy : dx, seen = dy != 0 ? place.height : place.width
                let inside = thing.things(kAXContentsAttribute).first?.place ?? thing.children.first { $0.role != "AXScrollBar" }?.place
                let whole = inside.map { dy != 0 ? $0.height : $0.width } ?? seen * 4
                let next = by.isInfinite || abs(by) > 50_000 ? (by > 0 ? 1 : 0) : min(1, max(0, now + by / Double(max(1, whole - seen))))
                return bar.set(kAXValueAttribute, next as CFNumber)
            }
            if !moved { throw PageBrowserError.refused("it doesn't scroll any further") }
        }
    }

    private func go(to name: String) async throws -> PageEffect {
        let pid: pid_t
        do { pid = try await input.openApp(named: name) } catch is CancellationError { throw CancellationError() } catch { throw PageBrowserError.refused("I can't find an app called \(name)") }
        guard Self.canRead(pid) else { throw PageBrowserError.sensitiveSite }
        try await work { [self] in current = pid }
        // A window can take a while the first time.
        for _ in 0..<50 {
            if try await work({ Self.window(of: AppThing.app(pid)) != nil }) { break }
            try await pause(100)
        }
        return PageEffect(changed: true, newPage: true, tab: PageSnapshot.number(ofApp: pid))
    }

    // MARK: Tables

    private struct Field { var kind: String; var words: String?; var rows: Int? }
    private func field(_ pid: pid_t) -> Field {
        guard let thing = AppReader.focus(front: pid) else { return Field(kind: "drawn") }
        let role = thing.role
        if role == kAXTextAreaRole { return Field(kind: "text", words: Self.value(thing)) }
        if ["AXTextField", "AXSearchField", "AXComboBox"].contains(role) {
            // A cell of a table that is being written in takes one value, and the table itself takes many.
            return Field(kind: "line", words: Self.value(thing))
        }
        var up: AppThing? = thing
        for _ in 0..<6 {
            guard let list = up?.limit(AppReader.oneMs) else { break }
            if ["AXTable", "AXOutline", "AXList", "AXGrid", "AXLayoutArea"].contains(list.role) {
                return Field(kind: "editor", words: nil, rows: (list.value(kAXRowCountAttribute) as? Int) ?? list.count(kAXRowsAttribute))
            }
            up = list.parent
        }
        return Field(kind: "drawn")
    }

    public func pasteSpot(on page: PageSnapshot) async throws -> PasteSpot {
        let pid = try self.pid(of: page)
        return try await work { [self] in
            guard !AppReader.focused(front: pid).secure else { throw PageBrowserError.refused("the cursor is in a password field") }
            let field = self.field(pid)
            return PasteSpot(kind: field.kind, newLine: field.kind == "text" ? field.words.map { !$0.isEmpty && !$0.hasSuffix("\n") } : nil)
        }
    }

    public func paste(ends: [String], on page: PageSnapshot) async throws -> Pasted {
        let pid = try self.pid(of: page)
        let before = try await work { [self] in field(pid) }
        try await comeForward(pid)
        guard try await !work({ AppReader.focused(front: pid).secure }) else { throw PageBrowserError.refused("the cursor is in a password field") }
        let news = self.news.count(pid)
        try await input.press("cmd+v", in: pid)
        // A thousand rows take some apps a few seconds.
        let start = MonotonicClock.nowMs()
        var changed = false
        while MonotonicClock.nowMs() - start < 6_000 {
            try await pause(40)
            let now = try await work { [self] in field(pid) }
            changed = now.words != before.words || now.rows != before.rows || self.news.count(pid) != news
            if changed || before.kind == "drawn" && MonotonicClock.nowMs() - start > 700 { break }
        }
        await quiet(pid, most: 8_000, still: 250)
        let now = try await work { [self] in field(pid) }
        if before.kind == "drawn" { return Pasted(unseen: true, changed: changed) }
        let wanted = ends.map(Self.plain)
        let ends = now.words.map { words in let words = Self.plain(words); return wanted.allSatisfy(words.contains) }
        return Pasted(unseen: changed || now.words != nil ? nil : true, changed: changed, lines: now.words?.components(separatedBy: "\n").count, rows: now.rows, ends: ends)
    }

    public func copyAll(on page: PageSnapshot) async throws {
        let pid = try self.pid(of: page)
        guard try await !work({ AppReader.focused(front: pid).secure }) else { throw PageBrowserError.refused("the cursor is in a password field") }
        try await comeForward(pid)
        try await input.press("cmd+a", in: pid)
        try await pause(80)
        try await input.press("cmd+c", in: pid)
    }

    public func rows(in id: String, on page: PageSnapshot, most: Int) async throws -> [[String]] {
        let pid = try self.pid(of: page)
        return try await work { [self] in
            guard let held = apps[pid]?.held[id] else { throw PageBrowserError.stale }
            let app = AppThing.app(pid), list = held.thing, end = MonotonicClock.nowMs() + 15_000
            let reader = AppPageReader(window: Self.window(of: app), app: app, focus: nil, letters: 0) { _ in "" }
            // All of them, also those that aren't in view, when the app has them.
            let name = [kAXRowsAttribute, kAXChildrenAttribute].first { (list.count($0) ?? 0) > 0 } ?? kAXChildrenAttribute
            let count = min(list.count(name) ?? 0, max(0, most))
            var out: [[String]] = [], from = 0
            while from < count, MonotonicClock.nowMs() < end {
                let some = list.things(name, from: from, most: min(200, count - from))
                if some.isEmpty { break }
                for row in some { let cells = reader.cells(of: row, until: end); if !cells.allSatisfy(\.isEmpty) { out.append(cells) } }
                from += some.count
            }
            if from < count { throw PageBrowserError.refused("the list is too slow to read at once, \(out.count) of \(count) rows came") }
            return out
        }
    }
}
