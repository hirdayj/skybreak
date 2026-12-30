import CloudglideCore
import Foundation

/// What a snapshot knows when it is a Mac app and not a web page. Everything else about it is the same, so the quick model, the
/// steps, the questions and the stop work in every app like they do in Chrome.
public struct AppFacts: Sendable, Equatable {
    public var name: String
    public var bundleID: String
    public var window: String
    /// The words of the dialog on top. Empty without one.
    public var dialog: String
    /// "File: New, Open…, Export >". One line for each menu.
    public var menus: [String]
    /// What each control really is, for the rules.
    public var targets: [String: StepTarget]
    /// What has the focus. It may be something that isn't in the list.
    public var focus: StepTarget
    /// It isn't in front, and doesn't have to be.
    public var behind: Bool
    /// What was typed on this line of a terminal since the last Return.
    public var line: String

    public init(
        name: String, bundleID: String, window: String = "", dialog: String = "", menus: [String] = [], targets: [String: StepTarget] = [:], focus: StepTarget = StepTarget(read: .nothing),
        behind: Bool = false, line: String = ""
    ) {
        self.name = name
        self.bundleID = bundleID
        self.window = window
        self.dialog = dialog
        self.menus = menus
        self.targets = targets
        self.focus = focus
        self.behind = behind
        self.line = line
    }
}

/// What only a Mac app has.
public enum AppStep: Sendable, Equatable {
    /// An item of the menu bar by its name, such as ["File", "Export", "PDF"].
    case menu([String])
    /// To another app, which opens when it isn't running.
    case go(String)
    /// Keys together, such as `cmd+s`.
    case keys(String)

    static func read(_ word: String, _ rest: String) -> AppStep? {
        switch word {
        case "menu":
            let path = (ActionParser.quoted(rest) ?? rest).split(separator: ">").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"\u{201C}\u{201D}")) }.filter { !$0.isEmpty }
            return path.count >= 2 && path.count <= 5 ? .menu(path) : nil
        case "app":
            let name = (ActionParser.quoted(rest) ?? rest).trimmingCharacters(in: .whitespaces)
            // An address is for `open`, which looks at it first.
            return name.isEmpty || name.count > 60 || name.contains("/") || name.contains(":") ? nil : .go(name)
        case "press": return Self.chord(rest).map { .keys($0) }
        default: return nil
        }
    }

    /// `Cmd+Shift+S` as `shift+cmd+s`. Nil when it isn't one.
    static func chord(_ text: String) -> String? {
        let parts = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let names = ["cmd": "cmd", "command": "cmd", "meta": "cmd", "ctrl": "ctrl", "control": "ctrl", "alt": "opt", "option": "opt", "opt": "opt", "shift": "shift"]
        guard parts.count >= 2, parts.count <= 5, let key = parts.last, !key.isEmpty, key.count <= 12 else { return nil }
        let held = parts.dropLast().compactMap { names[$0] }
        guard held.count == parts.count - 1, Set(held).count == held.count else { return nil }
        return (["ctrl", "opt", "shift", "cmd"].filter(held.contains) + [key == "return" ? "enter" : key]).joined(separator: "+")
    }

    var label: String {
        switch self {
        case .menu(let path): return "Choose \u{201C}\(pageWords(path.last ?? "", max: 40))\u{201D} in \(pageWords(path[0], max: 30))"
        case .go(let name): return "Go to \(pageWords(name, max: 40))"
        case .keys(let keys):
            let signs = ["ctrl": "Control", "opt": "Option", "shift": "Shift", "cmd": "Command"]
            return "Press " + keys.split(separator: "+").map { signs[String($0)] ?? $0.capitalized }.joined(separator: " ")
        }
    }

    var action: DesktopAction {
        switch self {
        case .menu(let path): return DesktopAction(kind: .click, reason: path.last ?? "")
        case .go(let name): return DesktopAction(kind: .openApp, appName: name)
        case .keys(let keys):
            let parts = keys.split(separator: "+").map(String.init)
            return DesktopAction(kind: .pressKey, key: parts.last == "enter" ? "return" : parts.last, modifiers: Array(parts.dropLast()))
        }
    }
}

extension PageSnapshot {
    /// Which app or site its words belong to, so that they don't end up somewhere else without a question.
    var home: String { app.map { "app:" + ($0.bundleID.isEmpty ? $0.name : $0.bundleID).lowercased() } ?? host }
    /// For the owner.
    var place: String { app?.name ?? (host.isEmpty ? "your browser" : host) }

    /// Apps and pages are told apart by their number, so one task can go from one to the other.
    public static func number(ofApp pid: Int32) -> Int { -Int(pid) - 10 }
    public static func app(ofNumber tab: Int) -> Int32? { tab <= -10 ? Int32(-(tab + 10)) : nil }
}

/// The rules for a step in an app: `AppRisk` for what the control is, and the page's rules too when the app shows a web page.
extension PageRisk {
    func assess(_ action: PageAction, in app: AppFacts, on page: PageSnapshot, request: String) -> SafetyAssessment? {
        func judged(_ step: DesktopAction, _ target: StepTarget) -> SafetyAssessment {
            let policy = SafetyPolicy()
            let base = policy.assess(action: step, targetApp: app.name, bundleID: app.bundleID, userInstruction: request, windowTitle: app.window, target: target, maySend: true)
            let maySend = SafetyPolicy.isExplicitRoutineSendAuthorized(
                userInstruction: request, actionReason: step.reason, targetApp: app.name, bundleID: app.bundleID, windowTitle: app.window)
            let found = AppRisk(page: self).judge(StepToJudge(
                action: step, target: target, app: app.name, bundleID: app.bundleID, window: app.window, said: request, line: app.line, maySend: maySend, base: base))
            return found
        }
        func target(_ id: String) -> StepTarget { app.targets[id] ?? StepTarget(read: .failed) }
        func name(_ id: String) -> String { page.element(id)?.name ?? "" }
        var found: SafetyAssessment
        switch action {
        case .click(let id): found = judged(DesktopAction(kind: .click, x: 0, y: 0, reason: name(id)), target(id))
        case .doubleClick(let id): found = judged(DesktopAction(kind: .doubleClick, x: 0, y: 0, reason: name(id)), target(id))
        case .rightClick: return SafetyAssessment(tier: .reversible, reason: "Opens a menu.")
        case .drag(let id, let onto):
            let step = DesktopAction(kind: .drag, x: 0, y: 0, reason: name(id))
            found = AppRisk(page: self).judge(StepToJudge(
                action: step, target: target(id), dropsOn: target(onto), app: app.name, bundleID: app.bundleID, window: app.window, said: request,
                base: SafetyAssessment(tier: .reversible, reason: "Moves something.")))
        case .type(let id, let text): found = judged(DesktopAction(kind: .typeText, text: text), target(id))
        case .select(let id, let option):
            guard !PageRisk.isSerious(option) else { return assess(.select(id: id, option: option), on: page.withoutApp, request: request) }
            return SafetyAssessment(tier: .reversible, reason: "Chooses from a list.")
        case .press(let key): found = judged(DesktopAction(kind: .pressKey, key: key == "Enter" ? "return" : key.lowercased()), app.focus)
        case .inApp(.keys(let keys)): found = judged(AppStep.keys(keys).action, app.focus)
        case .inApp(.menu(let path)):
            found = judged(AppStep.menu(path).action, StepTarget(role: "menuitem", name: path.last ?? "", around: path.dropLast().last ?? ""))
        case .inApp(.go(let name)): return SafetyPolicy().assess(action: AppStep.go(name).action, targetApp: "", bundleID: "", userInstruction: request)
        default: return nil
        }
        // A web page in a browser without the extension, or in an app: "Confirm" pays on the last page of a shop.
        if !page.url.isEmpty, action.elementID != nil { found = AppRisk.strictest(found, assess(action, on: page.withoutApp, request: request)) }
        return found
    }
}

/// Every app on this Mac, read as text.
public protocol AppBrowser: PageBrowser {}

/// The apps and the browser as one. A task can read a page, go to an app and paste there. Each step goes where its page came from.
public final class MacPages: PageBrowser, @unchecked Sendable {
    private let apps: any AppBrowser
    private let web: (any PageBrowser)?
    private let lock = NSLock()
    private var inApp: Bool
    /// The name of the connected browser, and whether it is in front.
    private let webName: String
    private let webInFront: (@Sendable () async -> Bool)?

    public init(apps: any AppBrowser, web: (any PageBrowser)?, startsInApp: Bool, webName: String = "", webInFront: (@Sendable () async -> Bool)? = nil) {
        self.apps = apps
        self.web = web
        self.webName = webName
        self.webInFront = webInFront
        inApp = startsInApp || web == nil
    }

    private var now: any PageBrowser { lock.withLock { inApp } ? apps : web ?? apps }
    private func place(_ tab: Int) -> any PageBrowser { PageSnapshot.app(ofNumber: tab) != nil ? apps : web ?? apps }
    private func place(_ page: PageSnapshot) -> any PageBrowser { page.app != nil ? apps : page.docID.isEmpty ? now : web ?? apps }
    private func pages() throws -> any PageBrowser { if let web { return web } else { throw PageBrowserError.unavailable } }
    private func went(toApp: Bool) { lock.withLock { inApp = toApp } }

    public func read(textChars: Int) async throws -> PageSnapshot { try await now.read(textChars: textChars) }
    public func read(tab: Int, textChars: Int) async throws -> PageSnapshot { try await place(tab).read(tab: tab, textChars: textChars) }
    public func pageChanged(since page: PageSnapshot, waitMs: Int) async -> Bool? {
        await place(page).pageChanged(since: page, waitMs: waitMs)
    }

    public func perform(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect {
        switch action {
        case .inApp(.go):
            let effect = try await apps.perform(action, on: page)
            // The connected browser is an app too, but its pages are read and used through the extension, never by hand.
            if case .inApp(.go(let name)) = action, web != nil, Self.isName(name, of: webName) {
                went(toApp: false)
                return PageEffect(changed: true, newPage: true)
            }
            went(toApp: true)
            return effect
        case .open, .search, .switchTab:
            let effect = try await (web ?? apps).perform(action, on: page.app == nil ? page : PageLane.nowhere)
            went(toApp: web == nil)
            return effect
        default: return try await place(page).perform(action, on: page)
        }
    }

    /// "Chrome", "my browser".
    public static func isName(_ said: String, of app: String) -> Bool {
        let own = Set(PageRisk.words(said)).subtracting(["my", "the", "app"])
        return !own.isEmpty && !app.isEmpty && (own == ["browser"] || own.isSubset(of: Set(PageRisk.words(app)).union(["browser"])))
    }

    public func followFront() async {
        guard let webInFront else { return }
        await apps.followFront()
        went(toApp: web == nil ? true : !(await webInFront()))
    }

    public func settle() async { await now.settle() }
    public func settle(tab: Int) async { await place(tab).settle(tab: tab) }
    public func realClick(_ id: String, on page: PageSnapshot) async throws -> PageEffect { try await place(page).realClick(id, on: page) }
    public func pasteSpot(on page: PageSnapshot) async throws -> PasteSpot { try await place(page).pasteSpot(on: page) }
    public func paste(ends: [String], on page: PageSnapshot) async throws -> Pasted { try await place(page).paste(ends: ends, on: page) }
    public func copyAll(on page: PageSnapshot) async throws { try await place(page).copyAll(on: page) }
    public func rows(in id: String, on page: PageSnapshot, most: Int) async throws -> [[String]] {
        return try await place(page).rows(in: id, on: page, most: most)
    }

    // Only a browser has these.
    public func tabList() async throws -> TabList { try await pages().tabList() }
    public func closeTabs(_ ids: [Int]) async throws -> ClosedTabs { try await pages().closeTabs(ids) }
    public func closeTabsLosing(_ ids: [Int]) async throws -> ClosedTabs { try await pages().closeTabsLosing(ids) }
    public func openTabs(_ tabs: [ClosedTab], front: Bool) async throws -> [Int] {
        defer { if front { went(toApp: false) } }
        return try await pages().openTabs(tabs, front: front)
    }
    public func changeTabs(_ ids: [Int], _ change: TabChange) async throws -> [Int] { try await pages().changeTabs(ids, change) }
    public func readTabs(_ ids: [Int], maxChars: Int) async throws -> [TabText] { try await pages().readTabs(ids, maxChars: maxChars) }
    public func unsavedTabs(_ ids: [Int]) async throws -> TypedText { try await pages().unsavedTabs(ids) }

    // Only a page of the browser has these.
    private func onPage(_ page: PageSnapshot) throws -> any PageBrowser { if page.app == nil, let web { return web } else { throw PageBrowserError.refused("that is only for a page in the browser") } }
    public func evaluate(_ code: String, on page: PageSnapshot, readOnly: Bool) async throws -> PageScript { try await onPage(page).evaluate(code, on: page, readOnly: readOnly) }
    public func watch(_ stretch: WatchStretch, on page: PageSnapshot) async throws -> WatchAnswer { try await onPage(page).watch(stretch, on: page) }
    public func outline(tab: Int?, maxChars: Int) async throws -> String {
        guard tab.map({ PageSnapshot.app(ofNumber: $0) == nil }) ?? !lock.withLock({ inApp }) else { throw PageBrowserError.unavailable }
        return try await pages().outline(tab: tab, maxChars: maxChars)
    }
    public func performLosing(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect { try await place(page).performLosing(action, on: page) }
    public func picture(tab: Int?) async throws -> TabPicture { try await pages().picture(tab: tab) }
    public func guide(_ id: String?, text: String, number: Int, on page: PageSnapshot) async throws -> GuideState { try await onPage(page).guide(id, text: text, number: number, on: page) }
    public func guideOff(on page: PageSnapshot) async { try? await onPage(page).guideOff(on: page) }
    public func upload(_ file: UploadFile, into id: String, on page: PageSnapshot) async throws -> PageEffect { try await onPage(page).upload(file, into: id, on: page) }
}

extension QuickPromptBuilder {
    /// Told once, when the first app shows up. It isn't in the system prompt, so a page in Chrome has nothing more to read.
    static let appManual = """
    This is an app on the Mac, not a web page. The same steps work here: click, type, select, press, scroll, double_click, right_click, drag, say and done. And these:
    menu "File > Export"      any item of the app's menu bar, by its name. It opens nothing on the screen. Submenus work too: menu "File > Open Recent > Budget"
    press Cmd+S               any keys of the app
    app "Notes"               goes to another app, or opens it
    open https://example.com/ goes to the browser
    \(ScriptTools.appManual)
    - In a document, "type" writes at the cursor. In a field it replaces what is there. In a cell of a sheet, press Enter after it.
    - A row or a file is opened with double_click. Things marked "not in view" can be used without scrolling.
    - Prefer a menu item or a shortcut you can see in the list over looking for a button.

    """

    static func describeApp(_ page: PageSnapshot, _ app: AppFacts, tabs: [PageTab] = []) -> String {
        var lines = ["App: " + mark(app.name, 60) + (app.behind ? " (behind other windows, which is fine)" : ""), "Window: " + mark(page.title, 120)]
        if !page.url.isEmpty { lines.append("Address: " + address(page.url)) }
        if !app.dialog.isEmpty { lines.append("A dialog is open: " + mark(app.dialog, 400)) }
        if !app.menus.isEmpty { lines += ["Menus:"] + app.menus.map { "| " + mark($0, 600) } }
        lines += tabLines(tabs)
        lines.append("Controls:")
        lines += page.elements.map { describe($0) }
        if !page.text.isEmpty { lines.append("Text:\n" + textLines(page.text).joined(separator: "\n")) }
        return lines.joined(separator: "\n")
    }
}
