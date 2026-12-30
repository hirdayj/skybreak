import CloudglideCore
import Foundation

/// Everything Skybreak can do in the browser, in one place: the quick model's steps, the agent's and a script's all go
/// through here. So there is one set of risk rules, one way of asking and one stop.
public actor BrowserHands {
    public typealias Ask = @Sendable (PendingConfirmation) async -> Bool

    public enum Taken: Sendable, Equatable {
        case did(PageEffect, label: String)
        case stale, notAllowed, sensitive, unavailable, stopped
        /// The owner said something that changes the task, so this step was not done.
        case newWords
        case refusedByPage(String)
        case unsure(label: String)
        /// The page has a question of its own on the screen.
        case pageAsks
        /// "Show me how" waited, and nothing came.
        case nobodyClicked
    }

    /// What a script did, and what it ended with.
    public struct ScriptResult: Sendable, Equatable {
        public enum End: Sendable, Equatable { case finished, failed(String), notAllowed, stopped, newWords, unsure(String), sensitive }
        public var end: End
        public var steps: [String]
        /// For the owner.
        public var answer: String?
        /// For the model, to go on with. It can hold a page's words.
        public var value: String?

        public init(end: End, steps: [String], answer: String? = nil, value: String? = nil) {
            self.end = end
            self.steps = steps
            self.answer = answer
            self.value = value
        }
    }

    /// More than this at once, and the owner is asked even when they said "close".
    static let fewTabs = 3
    static let mostCalls = 300

    let browser: any PageBrowser
    let risk: PageRisk
    let limits: PageLaneLimits
    let timer: RequestTimer?
    private let closed: ClosedTabMemory
    let inbox: TaskInbox?
    let runner: (any ScriptRunner)?
    /// What a long script did so far.
    let chores: ChoreMemory
    let clipboard: (any Clipboard)?
    let files: UploadFiles
    let asksFirst: @Sendable () async -> Bool
    private let ask: Ask
    let show: @Sendable (String) async -> Void
    /// What it only looks at. That is no step, but the owner sees that it works.
    let reads: @Sendable (String) async -> Void

    /// The owner's own words. Only these decide what was named or asked for.
    var said: String
    /// The sites that were read for this request, and the words on them.
    private var read: [String: Set<String>] = [:]
    /// Addresses of links and tabs that were shown. Opening one of those carries nothing away: its site wrote it itself.
    private var links: Set<String> = []
    /// The tab the task is in. The owner may look at another one meanwhile.
    var tab: Int?
    /// The page in front was left. It is waited for once somebody wants to read it, and not before.
    var leaving = false
    /// How many things were pointed at for this request.
    var guides = 0
    private var pages: [Int: PageSnapshot] = [:]
    private var newest: PageSnapshot?
    /// The last click that changed nothing, and when.
    private var ignored: (key: String, atMs: Double)?
    /// The last step only worked on a newer look at the page. The numbers of the one before are worth nothing any more.
    public private(set) var foundAgain = false
    /// Some pages answer late. A real click before that would be a second one.
    static let lateMs: Double = 700
    /// The last address that was opened, so that the name the owner used for it can be remembered.
    public private(set) var opened: String?

    // One script.
    private var calls = 0
    var scriptSteps: [String] = []
    private var answers: [String] = []
    var halt: ScriptResult.End?
    /// The script that is running, as far as it got. `replay` and `resume` are only there while one goes on after a stop.
    var chore: ChoreMemory.Job?
    var replay: [ChoreMemory.Call]?
    var resume: ChoreMemory.Part?
    /// What the owner said yes to, in this watch or this long list.
    var agreed: Set<String> = []
    var chainID: String?
    /// What this request changed, so that it can be put back.
    let undo: UndoBook?
    var puttingBack = false
    /// What was pasted for this request, and on which page.
    var pasted: Set<String> = []
    var progress = TaskProgress()

    func changedRequest() { progress = TaskProgress() }

    public init(
        browser: any PageBrowser, said: String, risk: PageRisk = PageRisk(), limits: PageLaneLimits = PageLaneLimits(), timer: RequestTimer? = nil,
        closed: ClosedTabMemory = ClosedTabMemory(), inbox: TaskInbox? = nil, runner: (any ScriptRunner)? = nil,
        chores: ChoreMemory = ChoreMemory(), clipboard: (any Clipboard)? = nil, files: UploadFiles = UploadFiles(), undo: UndoBook? = nil, asksFirst: @escaping @Sendable () async -> Bool = { true }, ask: @escaping Ask, show: @escaping @Sendable (String) async -> Void = { _ in },
        reads: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.browser = browser
        self.said = said
        self.risk = risk
        self.limits = limits
        self.timer = timer
        self.closed = closed
        self.inbox = inbox
        self.runner = runner
        self.chores = chores
        self.clipboard = clipboard
        self.files = files
        self.undo = undo
        self.asksFirst = asksFirst
        self.ask = ask
        self.show = show
        self.reads = reads
    }

    public func hear(_ said: String) { self.said = said }

    // MARK: Looking

    public func look(textChars: Int, first: Bool) async throws -> PageSnapshot {
        if leaving {
            leaving = false
            await settle()
            if Task.isCancelled { throw CancellationError() }
        }
        let page = try await limited(first ? limits.firstReadMs : limits.readMs) { [browser, tab] in
            if let tab { return try await browser.read(tab: tab, textChars: textChars) }
            return try await browser.read(textChars: textChars)
        }
        if page.tabID != -1 { tab = page.tabID }
        timer?.mark(.pageRead)
        keep(page)
        return page
    }

    /// How the page the task is in is built. Nil when it can't say.
    func outline(maxChars: Int = 4_000) async -> String? {
        guard let built = try? await limited(limits.readMs * 2, { [browser, tab] in try await browser.outline(tab: tab, maxChars: maxChars) }), !built.isEmpty else { return nil }
        if let page = newest { remember(built, from: page.home) }
        return built
    }

    private func settle() async { if let tab { await browser.settle(tab: tab) } else { await browser.settle() } }

    private func keep(_ page: PageSnapshot) {
        pages[page.tabID] = page
        newest = page
        if !page.home.isEmpty { remember(page.title + " " + page.text, from: page.home) }
        if links.count < 5_000 { links.formUnion(page.elements.compactMap(\.href)) }
    }

    func remember(_ text: String, from host: String) {
        let site = Self.place(host)
        guard (read[site]?.count ?? 0) < 50_000 else { return }
        read[site, default: []].formUnion(PageRisk.words(text))
    }

    /// An address, by the rules, or one that was on a page already.
    private func judge(_ address: String, on page: PageSnapshot) -> SafetyAssessment {
        links.contains(address) ? SafetyAssessment(tier: .reversible, reason: "Opens a link.") : risk.assess(.open(url: address), on: page, request: said)
    }

    public func tabs() async throws -> TabList {
        let list = try await limited(1_500) { [browser] in try await browser.tabList() }
        links.formUnion(list.open.map(\.url))
        return list
    }

    // MARK: One step

    public func take(_ step: PageAction, on page: PageSnapshot, allowed: Bool = false, pinned: Bool = false) async -> Taken {
        let taken = await go(step, on: page, allowed: allowed, pinned: pinned)
        if case .did(let effect, _) = taken {
            if effect.changed != false { progress.record(step, on: page) }
            if case .inApp(.go(let name)) = step { inbox?.worked(in: name) } else if !page.docID.isEmpty { inbox?.worked(in: page.place) }
        }
        if let undo, !puttingBack, case .did(let effect, let label) = taken, effect.changed != false, let change = change(by: step, on: page, effect) {
            await undo.add(UndoBook.Step(label: label, change: change, tab: page.tabID, doc: page.docID))
        }
        return taken
    }

    private func change(by step: PageAction, on page: PageSnapshot, _ effect: PageEffect) -> UndoBook.Change? {
        switch step {
        case .open, .search: return effect.tab.map { .opened($0) } ?? (page.tabID == -1 ? nil : .front(was: page.tabID))
        case .openTabs(let addresses): return addresses.count == 1 ? effect.tab.map { .opened($0) } : .final
        case .switchTab: return page.tabID == -1 ? nil : .front(was: page.tabID)
        case .closeTab, .closeTabs: return .closed
        case .changeTabs(let ids, let change): return UndoBook.opposite(change).map { .tabs(ids, $0) } ?? .final
        default: return UndoBook.change(step, on: page, sends: risk.assess(step, on: page, request: said).tier == .consequential)
        }
    }

    private func go(_ step: PageAction, on page: PageSnapshot, allowed: Bool, pinned: Bool) async -> Taken {
        if Task.isCancelled { return .stopped }
        // The owner paused, this began, and now they go on. What a few more words can put right happens meanwhile.
        if inbox?.holdsFinal == true, !step.isPutRight(on: page), let no = await mayGoOn() { return no }
        let action = Self.forApp(step, page)
        switch action {
        case .click(let id) where page.element(id)?.signIn == true && progress.signInDocument == page.docID:
            return .refusedByPage("Sign-in was already submitted. Check the result or ask the person to finish in Chrome.")
        case .closeTab(let id): return await close([id])
        case .closeTabs(let ids): return await close(ids)
        case .openTabs(let addresses): return await open(addresses, on: page)
        case .changeTabs(let ids, let change): return await self.change(ids, change)
        case .reopenTabs: return await reopen()
        case .upload(let id, let file): return await upload(file, into: id, on: page)
        case .show(let id, let text): return await showHow(id, text, on: page)
        case .inApp(.go): break
        case .inApp(let step) where page.app == nil:
            if case .keys = step { return .refusedByPage("those keys belong to the browser, a page never gets them") }
            return .refusedByPage("this is a web page, only an app has a menu bar")
        case .drag(_, let onto) where page.element(onto) == nil: return .refusedByPage("\(onto) is not on the page")
        default: break
        }
        let label = PageLane.label(action, on: page)
        var judged = risk.assess(action, on: page, request: said)
        if case .open(let url) = action { judged = judge(url, on: page) }
        if case .type(_, let text) = action, judged.tier == .reversible, carriesText(text, to: page) {
            judged = SafetyAssessment(tier: .consequential, reason: "This puts words from another site or app into \(pageWords(page.place, max: 60)).")
        }
        // Read somewhere else, and it would go to the search engine.
        if case .search(let text) = action, judged.tier == .reversible, carriesText(text, to: PageLane.nowhere) {
            judged = SafetyAssessment(tier: .consequential, reason: "This would search for words from another site or app.")
        }
        switch judged.tier {
        case .forbidden: return .refusedByPage(judged.reason)
        case .consequential:
            if let no = await mayGoOn() { return no }
            if !allowed, judged.always, !judged.asksAnyway, await !asksFirst() {
                return .refusedByPage("the person didn't name that address." + (judged.frontPage.map { " Open \($0) and go on from there" } ?? ""))
            }
            if !allowed, await asks(judged, on: page, again: { risk.assess(action, on: $0, request: said) }) {
                let site = page.place
                let row = action.elementID.flatMap { page.element($0)?.context }.map { " It is the one at \u{201C}\(pageWords($0, max: 40))\u{201D}." } ?? ""
                // How much is on the button, and a yes is only for that much.
                let sum = judged.pays ? await amount(for: action, on: page) : nil
                if let no = await question(label, judged.reason + row, site: site, judged: judged, amount: sum) { return no }
                if judged.pays {
                    let now = await amount(for: action, on: page)
                    if Task.isCancelled { return .stopped }
                    if now != sum { return .stale }
                }
                // The page had time to change while the question was open. It must still be the same button.
                if let id = action.elementID {
                    guard let now = try? await look(textChars: 0, first: false), !Task.isCancelled else { return Task.isCancelled ? .stopped : .stale }
                    guard now.docID == page.docID, let old = page.element(id), let new = now.element(id),
                          old.name == new.name, old.role == new.role, old.context == new.context || new.context == nil else { return .stale }
                } else if Self.goesToTheCursor(action) {
                    guard let now = try? await look(textChars: 0, first: false), !Task.isCancelled else { return Task.isCancelled ? .stopped : .stale }
                    guard now.docID == page.docID, now.elements.first(where: { $0.focused == true })?.id == page.elements.first(where: { $0.focused == true })?.id else {
                        return .stale
                    }
                }
            }
        case .safe, .reversible: break
        }
        // It took no notice of this click before, so now it gets a real one.
        let real = action.elementID.map { ignored?.key == page.docID + $0 } ?? false
        if real, case .click = action, let ignored {
            let wait = Self.lateMs - (MonotonicClock.nowMs() - ignored.atMs)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000)) }
            guard let now = try? await look(textChars: 0, first: false), !Task.isCancelled else { return Task.isCancelled ? .stopped : .stale }
            // It did something after all, only late.
            if !now.showsTheSame(as: page) { self.ignored = nil; return .stale }
        }
        let loses = Box<Bool>()
        // A long page takes a while to become a file.
        let limit = action == .small(.savePDF) ? limits.scriptMs : limits.actMs
        func once(_ action: PageAction, _ page: PageSnapshot) async -> Taken {
            await act(label) { [browser] in
                try await Self.limited(limit) {
                    if real, case .click(let id) = action { return try await browser.realClick(id, on: page) }
                    do { return try await browser.perform(action, on: page) } catch PageBrowserError.wouldLose {
                        loses.value = true
                        throw PageBrowserError.wouldLose
                    }
                }
            }
        }
        var doing = action, at = page
        foundAgain = false
        var taken = await once(doing, at)
        // The page sorted itself again since it was read. The same thing has another number then, and nobody has to think about that.
        if taken == .stale, !real, !pinned, let there = await moved(action, from: page) {
            (doing, at) = there
            taken = await once(doing, at)
            foundAgain = true
        }
        if loses.value == true, !Task.isCancelled {
            if let no = await mayGoOn() { return no }
            if let no = await question(label, "Something you typed on this page would be lost.", site: page.place) { return no }
            // The page checks by itself that it is still the same button.
            taken = await act(label) { [browser, doing, at] in try await Self.limited(limit) { try await browser.performLosing(doing, on: at) } }
        }
        if case .click(let id) = doing, case .did(let effect, _) = taken { ignored = effect.changed == false && !real ? (key: at.docID + id, atMs: MonotonicClock.nowMs()) : nil }
        if case .did(let effect, _) = taken {
            if effect.newPage || Self.leavesPage(action) { leaving = true }
            if case .switchTab(let id) = action { tab = id } else if let new = effect.tab { tab = new } else if Self.opensTab(action) { tab = nil }
            if case .open(let url) = action { opened = url }
        }
        return taken
    }

    /// The same step on the page as it is now, when it is certain that it is the same thing. Never one that sends, deletes, pays or publishes.
    private func moved(_ action: PageAction, from page: PageSnapshot) async -> (PageAction, PageSnapshot)? {
        guard let id = action.elementID, let old = page.element(id), !old.name.isEmpty, risk.assess(action, on: page, request: said).tier != .consequential,
              let now = try? await look(textChars: 0, first: false), !Task.isCancelled, inbox?.hasNews != true,
              now.docID == page.docID || page.app == nil && now.url == page.url, now.app?.dialog == page.app?.dialog else { return nil }
        func like(_ other: PageElement) -> Bool { other.role == old.role && other.name == old.name && (other.context == old.context || old.href != nil && other.href == old.href) }
        // Two links with one address are the same thing. Anything else has to be the only one of its kind, before and now.
        let there = now.elements.filter(like)
        let same = there.filter { old.href != nil && $0.href == old.href }
        guard let new = same.first ?? (there.count == 1 && page.elements.filter(like).count == 1 ? there[0] : nil), new.disabled != true, let step = action.on(new.id) else { return nil }
        guard [.safe, .reversible].contains(risk.assess(step, on: now, request: said).tier) else { return nil }
        return (step, now)
    }

    /// The same line, but the keys of an app and not of a page.
    private static func forApp(_ step: PageAction, _ page: PageSnapshot) -> PageAction {
        guard page.app != nil, case .small(.keys(let keys)) = step, let own = AppStep.chord(keys.keys) else { return step }
        return .inApp(.keys(own))
    }

    /// Keys land wherever the cursor is.
    private static func goesToTheCursor(_ action: PageAction) -> Bool {
        switch action {
        case .press, .small(.keys), .inApp(.keys): return true
        default: return false
        }
    }

    /// Nil when a step that sends, deletes, pays or publishes may go on. It waits until the owner's last words are sorted.
    func mayGoOn() async -> Taken? {
        guard let inbox else { return nil }
        let sorted = await inbox.sorted()
        if Task.isCancelled { return .stopped }
        return !sorted || inbox.hasNews ? .newWords : nil
    }

    /// Spending money always asks, and so does losing what the owner typed. The rest only when they didn't switch that off.
    /// The page's text can be missing here. It is read before a step that would go without a question, because "Confirm" pays on the last page of a shop.
    func asks(_ judged: SafetyAssessment, on page: PageSnapshot, again: (PageSnapshot) -> SafetyAssessment) async -> Bool {
        if judged.asksAnyway { return true }
        if await asksFirst() { return true }
        guard page.text.isEmpty, let full = try? await look(textChars: 8_000, first: false), full.docID == page.docID else { return false }
        return again(full).asksAnyway
    }

    /// Nil when the owner said yes.
    func question(_ label: String, _ reason: String, site: String, judged: SafetyAssessment? = nil, amount: String? = nil) async -> Taken? {
        if Task.isCancelled { return .stopped }
        timer?.asked()
        let allowed = await ask(PendingConfirmation(action: DesktopAction(kind: .click, reason: label), riskReason: reason, targetApp: site,
                                                      needs: judged?.pays == true ? .pay : judged?.signs == true ? .sign : nil, amount: amount))
        if Task.isCancelled { return .stopped }
        // A question that was closed because the owner changed the task is not a no.
        if inbox?.hasNews == true { return .newWords }
        return allowed ? nil : .notAllowed
    }

    /// Read from the page: on the button, or next to its total. Nil when that isn't clear.
    private func amount(for action: PageAction, on page: PageSnapshot) async -> String? {
        guard let full = try? await look(textChars: 8_000, first: false), full.docID == page.docID else { return nil }
        let button = action.elementID.flatMap { full.element($0) }
        return MoneyWords.amount(in: [button?.name ?? "", button?.context ?? "", full.text])
    }

    func act(_ label: String, _ work: @Sendable () async throws -> PageEffect) async -> Taken {
        if Task.isCancelled { return .stopped }
        await show(label)
        if Task.isCancelled { return .stopped }
        timer?.mark(.actionSent)
        do {
            let effect = try await work()
            timer?.step()
            if Task.isCancelled { return .stopped }
            if effect.changed != false { timer?.mark(.changeSeen) }
            return .did(effect, label: label)
        } catch let error as PageBrowserError {
            if Task.isCancelled { return .stopped }
            switch error {
            case .stale: return .stale
            case .refused(let why): return .refusedByPage(why)
            case .unsure: return .unsure(label: label)
            case .sensitiveSite: return .sensitive
            case .unavailable: return .unavailable
            case .wouldLose: return .refusedByPage("something typed on the page would be lost")
            case .pageAsks: return .pageAsks
            }
        } catch {
            return Task.isCancelled ? .stopped : .unsure(label: label)
        }
    }

    /// A site with all that belongs to it, or an app.
    static func place(_ home: String) -> String { home.hasPrefix("app:") ? home : PageRisk.site(home).full }

    /// Words from one site must not end up on another by themselves.
    func carriesText(_ text: String, to page: PageSnapshot) -> Bool {
        // Words that go into an app stay on this Mac. A step that sends them on is asked about by itself.
        if page.app != nil, page.url.isEmpty { return false }
        let here = Self.place(page.home)
        let elsewhere = read.filter { $0.key != here }.values
        guard !elsewhere.isEmpty else { return false }
        let own = Set(PageRisk.words(said))
        let foreign = PageRisk.words(text).filter { !own.contains($0) && $0.count > 3 }
        // What the model writes by itself, such as "Kind regards", is not from a page. A page's words are.
        return foreign.filter { word in elsewhere.contains { $0.contains(word) } }.count >= 3
    }

    // MARK: Tabs, as a set

    private static func names(_ tabs: [PageTab]) -> String {
        let shown = tabs.prefix(4).map { tab in
            let title = pageWords(tab.title, max: 30)
            return "\u{201C}\(title.isEmpty ? pageWords(PageRisk.site(URL(string: tab.url)?.host ?? "").full, max: 30) : title)\u{201D}"
        }
        return shown.joined(separator: ", ") + (tabs.count > shown.count ? " and \(tabs.count - shown.count) more" : "")
    }

    private func close(_ ids: [Int]) async -> Taken {
        guard let list = try? await tabs() else { return Task.isCancelled ? .stopped : .unavailable }
        let wanted = Set(ids)
        var tabs = list.open.filter { wanted.contains($0.id) }
        guard !tabs.isEmpty else { return .refusedByPage("those tabs are already closed") }
        let checked = try? await limited(400) { [browser, tabs] in try await browser.unsavedTabs(tabs.map(\.id)) }
        // Nobody knows about the ones that didn't answer.
        let unknown = Set(checked.map(\.unchecked) ?? tabs.map(\.id))
        let unsaved = Set(checked?.tabs ?? []).union(checked?.unchecked ?? [])
        let asks = await asksFirst()
        // What can't be brought back is not closed without a word.
        var kept: [PageTab] = []
        if !asks, tabs.count > 1 {
            kept = tabs.filter { unsaved.contains($0.id) || unknown.contains($0.id) }
            tabs.removeAll { tab in kept.contains { $0.id == tab.id } }
            guard !tabs.isEmpty else { return .refusedByPage("something may be typed in them that would be lost") }
        }
        let label = tabs.count == 1 ? "Close \u{201C}\(pageWords(tabs[0].title, max: 40))\u{201D}" : "Close \(tabs.count) tabs"
        // One tab goes without a question, also when it plays something. Typed text never does.
        let special = tabs.filter { unsaved.contains($0.id) || tabs.count > 1 && ($0.pinned == true || $0.audible == true) }
        /// The owner knows that something may be lost, and said yes.
        var losing = false
        let saidClose = PageRisk.words(said).contains { ["close", "closed", "shut", "cierra", "cerrar", "quit", "clean", "clear", "rid", "keep"].contains($0) }
        if tabs.count > Self.fewTabs || !special.isEmpty || !saidClose || !unknown.isEmpty {
            if let no = await mayGoOn() { return no }
            // One tab with something typed in it asks in any case.
            if asks || tabs.contains(where: { unsaved.contains($0.id) || unknown.contains($0.id) }) {
                var why = "This closes \(tabs.count == 1 ? "a tab" : "\(tabs.count) tabs"): \(Self.names(tabs))."
                let typed = tabs.filter { unsaved.contains($0.id) && !unknown.contains($0.id) }, pinned = tabs.filter { $0.pinned == true }, playing = tabs.filter { $0.audible == true }
                if !typed.isEmpty { why += " Typed text would be lost in \(Self.names(typed))." }
                if !unknown.isEmpty {
                    let which = unknown.count < tabs.count ? Self.names(tabs.filter { unknown.contains($0.id) }) : tabs.count == 1 ? "it" : "them"
                    why += " I couldn't check \(which) for typed text."
                }
                if !pinned.isEmpty { why += " Pinned: \(Self.names(pinned))." }
                if !playing.isEmpty { why += " Playing sound: \(Self.names(playing))." }
                let secret = list.tabs.count - list.open.count
                if secret > 0 { why += secret == 1 ? " One bank or password tab stays open." : " \(secret) bank or password tabs stay open." }
                if let no = await question(label, why, site: "your browser") { return no }
                losing = !typed.isEmpty || !unknown.isEmpty
            }
        }
        let going = tabs.map(\.id), mayLose = losing
        let front = tabs.contains(where: \.active)
        let result = Box<ClosedTabs>()
        let taken = await act(label) { [browser, limits] in
            let done = try await Self.limited(limits.actMs) { try await mayLose ? browser.closeTabsLosing(going) : browser.closeTabs(going) }
            result.value = done
            return PageEffect(changed: !done.closed.isEmpty, newPage: front)
        }
        if let done = result.value {
            closed.keep(done.closed)
            if front { leaving = true }
            if let tab, done.closed.contains(where: { $0.id == tab }) { self.tab = nil }
            if case .did(let effect, _) = taken {
                let left = tabs.filter { done.stayed.contains($0.id) }
                var but: [String] = []
                if !left.isEmpty { but.append("\(Self.names(left)) asked something and is still open") }
                if !kept.isEmpty { but.append("\(Self.names(kept)) may have something typed in it and is still open") }
                if !but.isEmpty { return .did(effect, label: "\(label), but \(but.joined(separator: ", and "))") }
            }
        }
        return taken
    }

    private func open(_ addresses: [String], on page: PageSnapshot) async -> Taken {
        var seen: Set<String> = []
        let urls = addresses.compactMap { ActionParser.webAddress($0) }.filter { seen.insert($0).inserted }
        guard !urls.isEmpty else { return .refusedByPage("that is not a web address") }
        guard urls.count <= 50 else { return .refusedByPage("that is too many tabs at once") }
        let judged = urls.map { judge($0, on: page) }
        // Many addresses carry more than one.
        let carried = urls.filter { !links.contains($0) }.map { min(PageRisk.unsaid($0, in: said), 1_000) }.reduce(0, +)
        let label = urls.count == 1 ? PageLane.label(.open(url: urls[0]), on: page) : "Open \(urls.count) tabs"
        if let bad = judged.first(where: { $0.tier == .forbidden }) { return .refusedByPage(bad.reason) }
        if urls.count > 12 || carried > 3 * PageRisk.mostUnsaid && urls.count > 1 || judged.contains(where: { $0.tier == .consequential }) {
            if let no = await mayGoOn() { return no }
            if await asksFirst() {
                var sites: [String] = []
                for url in urls { let site = PageRisk.site(URL(string: url)?.host?.lowercased() ?? "").full; if !sites.contains(site) { sites.append(site) } }
                let why = "This opens \(urls.count == 1 ? "a page" : "\(urls.count) pages") on \(sites.prefix(4).map { pageWords($0, max: 60) }.joined(separator: ", "))\(sites.count > 4 ? " and \(sites.count - 4) more sites" : "")."
                if let no = await question(label, why, site: "your browser") { return no }
            } else if let unnamed = judged.first(where: \.always) {
                return .refusedByPage("the person didn't name one of those addresses." + (unnamed.frontPage.map { " Open \($0) and go on from there" } ?? ""))
            }
        }
        let front = urls.count == 1, home = tab
        let taken = await act(label) { [browser, limits] in
            let new = try await Self.limited(limits.actMs) { try await browser.openTabs(urls.map { ClosedTab(id: -1, url: $0, title: "", beside: home) }, front: front) }
            return PageEffect(changed: true, newPage: front, tab: front ? new.first { $0 >= 0 } : nil)
        }
        if case .did(let effect, _) = taken, front { leaving = true; tab = effect.tab }
        return taken
    }

    private func reopen() async -> Taken {
        guard let tabs = closed.last else { return .refusedByPage("I haven't closed any tabs") }
        let taken = await act(tabs.count == 1 ? "Bring back a tab" : "Bring back \(tabs.count) tabs") { [browser, limits] in
            _ = try await Self.limited(limits.actMs) { try await browser.openTabs(tabs, front: false) }
            return PageEffect(changed: true)
        }
        if case .did = taken { closed.forgetLast() }
        return taken
    }

    private func change(_ ids: [Int], _ change: TabChange) async -> Taken {
        guard let list = try? await tabs() else { return Task.isCancelled ? .stopped : .unavailable }
        let wanted = Set(ids)
        var found = list.open.filter { wanted.contains($0.id) }.map(\.id)
        if change == .sleep, !found.isEmpty {
            // A tab that sleeps loses what was typed in it.
            guard let checked = try? await limited(400, { [browser, found] in try await browser.unsavedTabs(found) }) else {
                return Task.isCancelled ? .stopped : .refusedByPage("I couldn't check them for typed text")
            }
            let kept = Set(checked.tabs + checked.unchecked)
            found.removeAll { kept.contains($0) }
            guard !found.isEmpty else { return .refusedByPage("something may be typed in them that would be lost") }
        }
        guard !found.isEmpty else { return .refusedByPage("there is no such tab") }
        let going = found
        return await act(change.label(going.count)) { [browser, limits] in
            let done = try await Self.limited(limits.actMs) { try await browser.changeTabs(going, change) }
            return PageEffect(changed: !done.isEmpty)
        }
    }

    private static func opensTab(_ action: PageAction) -> Bool {
        switch action {
        case .open, .search, .inApp(.go): return true
        default: return false
        }
    }

    /// Somebody else brought another app or tab to the front, and the task goes on there.
    public func startOver() async {
        tab = nil
        await browser.followFront()
    }

    static func leavesPage(_ action: PageAction) -> Bool {
        switch action {
        case .open, .search, .back, .forward, .switchTab, .small(.reload), .inApp(.go): return true
        default: return false
        }
    }

    // MARK: A script

    /// Runs what the model wrote. Every call it makes comes back here, so it can do what a step can do and nothing more.
    public func run(_ script: String) async -> ScriptResult {
        guard let runner else { return ScriptResult(end: .failed("scripts don't work here"), steps: []) }
        guard script.count <= 20_000 else { return ScriptResult(end: .failed("the script is too long"), steps: []) }
        calls = 0
        scriptSteps = []
        answers = []
        halt = nil
        chore = ChoreMemory.Job(script: script, said: said)
        replay = nil
        resume = nil
        chainID = nil
        defer { chores.ended() }
        let end = await runner.run(script) { [weak self] name, input in await self?.call(name, input) ?? Self.stopAnswer }
        let answer = answers.isEmpty ? nil : answers.joined(separator: " ")
        if case .value = end, halt == nil, !Task.isCancelled, var chore, chore.calls.contains(where: { Self.long.contains($0.name) }) {
            chore.over = true
            chore.calls = []
            chores.keep(chore, progress: nil)
        }
        if Task.isCancelled { return ScriptResult(end: .stopped, steps: scriptSteps, answer: answer) }
        if let halt { return ScriptResult(end: halt, steps: scriptSteps, answer: answer) }
        switch end {
        case .value(let value): return ScriptResult(end: .finished, steps: scriptSteps, answer: answer, value: value)
        case .failed(let why): return ScriptResult(end: .failed(pageWords(why, max: 300)), steps: scriptSteps, answer: answer)
        case .stopped: return ScriptResult(end: .stopped, steps: scriptSteps, answer: answer)
        }
    }

    /// For the owner, whatever the script says itself.
    func note(_ words: String) { answers.append(words) }

    static let stopAnswer = #"{"stop":true}"#

    static func answer(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "value": value], options: [.sortedKeys]) else { return #"{"ok":false,"error":"no answer"}"# }
        return String(decoding: data, as: UTF8.self)
    }
    static func problem(_ why: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": why], options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The ones that can take minutes. With one of them in it, a script is worth keeping.
    private static let long: Set<String> = ["watch", "collect", "each"]

    /// One call from a script. `input` is a JSON list.
    func call(_ name: String, _ input: String) async -> String {
        if Task.isCancelled || halt != nil { return Self.stopAnswer }
        // These are about a script, not part of one.
        if name == "goOn" { return await goOn() }
        if name == "kept" { return lastRows() }
        // A held passage belongs to this job only. Never put the call in a resumable script's log.
        if name == "hold" || name == "pasteHeld" { return await perform(name, input) }
        if let before = fromBefore(name, input) { return before }
        if Self.long.contains(name), chore?.calls.contains(where: { Self.long.contains($0.name) }) == false { chores.start() }
        let answer = await perform(name, input)
        if Task.isCancelled || halt != nil || answer == Self.stopAnswer { return answer }
        chore?.calls.append(ChoreMemory.Call(name: name, input: input, answer: answer))
        // One that failed is tried again from where it was, not taken for its answer.
        if answer.hasPrefix(#"{"error""#) { chore?.calls.removeLast() }
        if let chore, chore.calls.contains(where: { Self.long.contains($0.name) }) { chores.keep(chore, progress: nil) }
        return answer
    }

    /// What a call only looks at, in a few words.
    private static func reading(_ name: String, count: Int) -> String? {
        switch name {
        case "tabs": return "Looking at your tabs"
        case "readTabs": return count == 1 ? "Reading a tab" : "Reading \(count) tabs"
        case "page", "outline", "inPage": return "Reading the page"
        case "rows": return "Reading the table"
        case "wait": return "Waiting for the page"
        default: return nil
        }
    }

    private func perform(_ name: String, _ input: String) async -> String {
        calls += 1
        guard calls <= Self.mostCalls else {
            halt = .failed("the script made too many calls")
            return Self.stopAnswer
        }
        guard let list = try? JSONSerialization.jsonObject(with: Data(input.utf8), options: [.fragmentsAllowed]) as? [Any] else { return Self.problem("wrong input") }
        func text(_ index: Int) -> String? { index < list.count ? list[index] as? String : nil }
        func number(_ index: Int) -> Int? { index < list.count ? (list[index] as? NSNumber)?.intValue : nil }
        func ids(_ index: Int) -> [Int] { index < list.count ? (list[index] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue } : [] }
        if let label = Self.reading(name, count: ids(0).count) { await reads(label) }
        switch name {
        case "tabs":
            guard let open = try? await tabs() else { return Self.problem("the browser didn't answer") }
            return Self.answer(open.open.map(Self.describe))
        case "readTabs":
            let most = min(max(number(1) ?? 4_000, 200), 20_000), wanted = ids(0)
            guard let read = try? await limited(6_000, { [browser] in try await browser.readTabs(wanted, maxChars: most) }) else { return Self.problem("the tabs couldn't be read") }
            for page in read where page.text != nil {
                remember((page.title ?? "") + " " + (page.text ?? ""), from: URL(string: page.url ?? "")?.host?.lowercased() ?? "")
            }
            return Self.answer(read.map { page -> [String: Any] in
                var out: [String: Any] = ["id": page.id, "title": page.title ?? "", "text": page.text ?? ""]
                if let error = page.error { out["error"] = error }
                return out
            })
        case "page":
            do {
                let page: PageSnapshot
                if let tab = number(0) {
                    page = try await limited(limits.firstReadMs) { [browser] in try await browser.read(tab: tab, textChars: 12_000) }
                    keep(page)
                } else {
                    page = try await look(textChars: 12_000, first: true)
                }
                return Self.answer(Self.describe(page))
            } catch PageBrowserError.sensitiveSite {
                halt = .sensitive
                return Self.stopAnswer
            } catch { return Task.isCancelled ? Self.stopAnswer : Self.problem("this page can't be read") }
        case "outline":
            let wanted = number(0) ?? tab
            guard let built = try? await limited(limits.firstReadMs, { [browser] in try await browser.outline(tab: wanted, maxChars: 5_000) }) else {
                return Task.isCancelled ? Self.stopAnswer : Self.problem("this page can't be read")
            }
            if let page = newest, wanted == nil || wanted == page.tabID { remember(built, from: page.home) }
            return Self.answer(built)
        case "say":
            if let words = text(0), !words.isEmpty { answers.append(pageWords(words, max: 600)) }
            return Self.answer(NSNull())
        case "wait":
            if let ms = number(0) { try? await Task.sleep(nanoseconds: UInt64(min(max(ms, 0), 3_000)) * 1_000_000) } else { leaving = false; await settle() }
            return Task.isCancelled ? Self.stopAnswer : Self.answer(NSNull())
        default: break
        }
        // From here on it changes something. New words from the owner come first.
        if ["paste", "pasteHeld", "clickAll", "inPage", "watch", "collect", "each"].contains(name), inbox?.holdsFinal == true { _ = await inbox?.sorted() }
        if inbox?.hasNews == true { halt = .newWords; return Self.stopAnswer }
        // An unqualified id after navigation still names the old page. Never click or type back at the source.
        if leaving, number(2) == nil, ["click", "hover", "clickAll", "doubleClick", "rightClick", "type", "choose", "upload", "drag", "rows"].contains(name) {
            return Self.problem("the page changed. Read the destination with page() and use its new ids")
        }
        // These name nothing that was read, so without a look they would go to where the script was before, or to nothing.
        if ["menu", "press", "scroll"].contains(name), newest == nil || leaving {
            guard (try? await look(textChars: 0, first: true)) != nil else { return Task.isCancelled ? Self.stopAnswer : Self.problem("this page can't be read") }
        }
        let page = number(2).flatMap { pages[$0] } ?? newest ?? PageLane.nowhere
        switch name {
        case "closeTabs": return await finish(.closeTabs(ids(0)), on: page)
        case "openTabs": return await finish(.openTabs((list.first as? [Any] ?? []).compactMap { $0 as? String }), on: page)
        case "reopenTabs": return await finish(.reopenTabs, on: page)
        case "changeTabs":
            guard let change = text(1).flatMap(TabChange.init) else { return Self.problem("no such change") }
            return await finish(.changeTabs(ids(0), change), on: page)
        case "switchTo":
            guard let id = number(0) else { return Self.problem("which tab?") }
            return await finish(.switchTab(id), on: page)
        case "open":
            guard let url = text(0).flatMap(ActionParser.webAddress) else { return Self.problem("that is not a web address") }
            return await finish(.open(url: url), on: page)
        case "search":
            guard let words = text(0)?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty, words.count <= 200 else { return Self.problem("search for what?") }
            return await finish(.search(words), on: page)
        case "back": return await finish(.back, on: page)
        case "forward": return await finish(.forward, on: page)
        case "press", "scroll":
            guard var action = ActionParser.read("\(name) \(text(0) ?? "")") else { return Self.problem("no such \(name == "press" ? "key" : "direction")") }
            if case .small(.keys(let keys)) = action, page.app != nil, let own = AppStep.chord(keys.keys) { action = .inApp(.keys(own)) }
            if case .inApp(.keys(let keys)) = action, keys.contains("cmd") { return await finish(action, on: page) }
            var mayAct = false
            switch action {
            case .press(let key): mayAct = key == "Enter" || key == "Space"
            case .inApp: mayAct = true
            default: break
            }
            if mayAct {
                // These do what is under the cursor, and a click may have moved it since the page was read.
                guard let now = try? await look(textChars: 0, first: false) else { return Task.isCancelled ? Self.stopAnswer : Self.problem("this page can't be read") }
                return await finish(action, on: now)
            }
            return await finish(action, on: page)
        case "click", "hover":
            guard let id = text(0), page.element(id) != nil else { return Self.problem("that is not on the page") }
            return await finish(name == "click" ? .click(id: id) : .hover(id: id), on: page)
        case "menu", "app":
            guard let step = AppStep.read(name, "\"" + (text(0) ?? "") + "\"") else { return Self.problem(name == "menu" ? "write it as \"File > Export\"" : "which app?") }
            return await finish(.inApp(step), on: page)
        case "rows":
            guard let id = text(0), page.element(id) != nil else { return Self.problem("that is not on the page") }
            do {
                let found = try await limited(limits.scriptMs) { [browser] in try await browser.rows(in: id, on: page, most: 20_000) }
                remember(found.prefix(20_000).map { $0.joined(separator: " ") }.joined(separator: "\n"), from: page.home)
                return Self.answer(found)
            } catch PageBrowserError.refused(let why) { return Self.problem(why) } catch { return Task.isCancelled ? Self.stopAnswer : Self.problem("it can't be read, call page() again") }
        case "doubleClick", "rightClick":
            guard let id = text(0), page.element(id) != nil else { return Self.problem("that is not on the page") }
            return await finish(name == "doubleClick" ? .doubleClick(id: id) : .rightClick(id: id), on: page)
        case "drag":
            guard let id = text(0), let onto = text(1), id != onto, page.element(id) != nil, page.element(onto) != nil else { return Self.problem("that is not on the page") }
            return await finish(.drag(id: id, onto: onto), on: page)
        case "upload":
            guard let id = text(0), page.element(id) != nil, let file = text(1), !file.isEmpty else { return Self.problem("that is not on the page") }
            return await finish(.upload(id: id, file: file), on: page)
        case "type", "choose":
            guard let id = text(0), page.element(id) != nil, let words = text(1) else { return Self.problem("that is not on the page") }
            return await finish(name == "type" ? .type(id: id, text: words) : .select(id: id, option: words), on: page)
        case "inPage":
            guard let code = text(0), !code.isEmpty else { return Self.problem("no script") }
            return await inPage(code, what: text(1) ?? "")
        case "watch", "collect", "each":
            guard let code = text(0), !code.isEmpty else { return Self.problem("no function to look with") }
            let how = list.count > 2 ? list[2] as? [String: Any] ?? [:] : [:]
            var chain = Chain(times: (how["times"] as? NSNumber)?.intValue, seconds: (how["seconds"] as? NSNumber)?.doubleValue, input: input)
            if name == "collect" { chain.kind = .collect }
            if name == "each" {
                chain.kind = .each
                chain.id = how["chain"] as? String
                chain.count = (how["of"] as? NSNumber)?.intValue
                if let items = how["items"], let data = try? JSONSerialization.data(withJSONObject: items, options: [.fragmentsAllowed]) { chain.words = Set(PageRisk.words(String(decoding: data, as: UTF8.self))) }
            }
            return await watch(code, what: text(1) ?? "", chain)
        case "hold":
            progress.held = nil
            guard let source = newest, !source.docID.isEmpty, !leaving else { return Self.problem("read the source first with page()") }
            guard let passage = text(0), !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  passage.utf8.count <= 2_000_000 else { return Self.problem("hold needs nonempty text of at most 2 MB") }
            progress.held = TaskProgress.Held(text: passage, source: source.home)
            progress.wrote = false
            scriptSteps.append("Hold text for this task")
            return Self.answer(NSNull())
        case "pasteHeld":
            guard let held = progress.held else { return Self.problem("no text is held for this task") }
            return await paste(held.text, from: held.source)
        case "paste":
            if let held = progress.held, text(0) == held.text { return await paste(held.text, from: held.source) }
            return await paste(list.first)
        case "clipboard": return await leaveOnClipboard(list.first)
        case "copyAll": return await copyAll()
        case "clickAll": return await clickAll((list.first as? [Any] ?? []).compactMap { $0 as? String }, on: page)
        default: return Self.problem("there is no \(pageWords(name, max: 30))")
        }
    }

    private func finish(_ action: PageAction, on page: PageSnapshot) async -> String {
        switch await take(action, on: page) {
        case .did(let effect, let label):
            scriptSteps.append(label)
            if case .type(let id, let words) = action, let page = pages[page.tabID] { keep(page.withCursor(in: id, typed: words)) }
            return Self.answer(effect.changed ?? true)
        case .stale: return Self.problem("the page changed, read it again with page()")
        case .refusedByPage(let why): return Self.problem(why)
        case .unavailable: return Self.problem("the browser can't do that here")
        case .pageAsks: return Self.problem("the page is asking the person whether to leave, and answers nothing until then")
        case .nobodyClicked: return Self.problem("the person didn't click it")
        case .notAllowed: halt = .notAllowed
        case .sensitive: halt = .sensitive
        case .newWords: halt = .newWords
        case .unsure(let label): halt = .unsure(label)
        case .stopped: halt = .stopped
        }
        return Self.stopAnswer
    }

    /// A script inside the page in front. Chrome proves that it only looks. If it doesn't, the owner is asked first.
    private func inPage(_ code: String, what: String) async -> String {
        guard let page = try? await look(textChars: 0, first: true), !page.docID.isEmpty else { return Task.isCancelled ? Self.stopAnswer : Self.problem("no script can run in this page") }
        do {
            var result = try await limited(limits.actMs) { [browser] in try await browser.evaluate(code, on: page, readOnly: true) }
            if result.changes {
                if let no = await mayGoOn() { halt = no == .stopped ? .stopped : .newWords; return Self.stopAnswer }
                let does = pageWords(what, max: 80)
                let label = does.isEmpty ? "Change the page with a script" : does
                let first = await asksFirst()
                let full = first ? page : (try? await look(textChars: 8_000, first: false)) ?? page
                if first || PageRisk.isCheckout(full) || PageRisk.mayMail(code, on: full) {
                    switch await question(label, "This runs a small program Skybreak wrote on \(page.host). I can't check beforehand what it changes.", site: page.host) {
                    case nil: break
                    case .stopped?: halt = .stopped; return Self.stopAnswer
                    case .newWords?: halt = .newWords; return Self.stopAnswer
                    default: halt = .notAllowed; return Self.stopAnswer
                    }
                    // Yes was for this page, not for whatever came in the meantime.
                    guard let now = try? await look(textChars: 0, first: false), now.docID == page.docID else {
                        return Task.isCancelled ? Self.stopAnswer : Self.problem("the page changed, try again")
                    }
                }
                let out = Box<PageScript>()
                let taken = await act(label) { [browser, limits] in
                    out.value = try await Self.limited(limits.scriptMs) { try await browser.evaluate(code, on: page, readOnly: false) }
                    return PageEffect(changed: true, newPage: out.value?.left == true)
                }
                switch taken {
                case .did: scriptSteps.append(label)
                case .stopped: halt = .stopped; return Self.stopAnswer
                case .unsure: halt = .unsure(label); return Self.stopAnswer
                case .refusedByPage(let why): return Self.problem(why)
                default: return Self.problem("the page changed, try again")
                }
                guard let done = out.value else { return Self.problem("no answer") }
                result = done
            }
            if result.left {
                leaving = true
                return Self.answer("It ran, and then the page moved on. Look with page() what came of it, and don't run it again.")
            }
            if let error = result.error { return Self.problem(pageWords(error, max: 300)) }
            if let value = result.value { remember(String(value.prefix(20_000)), from: page.home) }
            return Self.answer(result.value.map { $0 as Any } ?? NSNull())
        } catch PageBrowserError.refused(let why) {
            return Self.problem(why)
        } catch PageBrowserError.stale {
            return Self.problem("the page changed, try again")
        } catch { return Task.isCancelled ? Self.stopAnswer : Self.problem("no script can run in this page") }
    }

    private static func same(_ one: PageElement, _ other: PageElement) -> Bool { one.name == other.name && one.role == other.role && one.context == other.context }

    /// The same button on many things. One question for all of them.
    private func clickAll(_ ids: [String], on page: PageSnapshot) async -> String {
        let targets = ids.compactMap { page.element($0) }
        guard !targets.isEmpty else { return Self.problem("those are not on the page") }
        guard targets.count <= 100 else { return Self.problem("that is too many at once") }
        let judged = targets.map { risk.assess(.click(id: $0.id), on: page, request: said) }
        if let bad = judged.first(where: { $0.tier == .forbidden }) { return Self.problem(bad.reason) }
        if let serious = judged.first(where: { $0.tier == .consequential }) {
            if let no = await mayGoOn() { halt = no == .stopped ? .stopped : .newWords; return Self.stopAnswer }
            if await asks(judged.first(where: \.asksAnyway) ?? serious, on: page, again: { full in targets.map { risk.assess(.click(id: $0.id), on: full, request: said) }.first(where: \.asksAnyway) ?? serious }) {
                let where_ = targets.compactMap(\.context).filter { !$0.isEmpty }.prefix(3).map { "\u{201C}\(pageWords($0, max: 30))\u{201D}" }.joined(separator: ", ")
                let why = serious.reason + " It is clicked \(targets.count) times" + (where_.isEmpty ? "." : ": \(where_)\(targets.count > 3 ? " and more" : "").")
                switch await question("Click \(targets.count) times", why, site: page.place, judged: judged.first(where: \.pays)) {
                case nil: break
                case .stopped?: halt = .stopped; return Self.stopAnswer
                case .newWords?: halt = .newWords; return Self.stopAnswer
                default: halt = .notAllowed; return Self.stopAnswer
                }
            }
        }
        var now = page
        var clicked = 0
        for target in targets {
            if inbox?.hasNews == true { halt = .newWords; return Self.stopAnswer }
            for attempt in 0..<2 {
                // The same thing by its name and its row. Never by its place, and never by its number alone: a page that keeps
                // its rows and fills them again gives the next one the same number.
                var found = now.element(target.id).flatMap { Self.same($0, target) ? $0 : nil }
                if found == nil, page.elements.filter({ Self.same($0, target) }).count == 1 { found = now.elements.first { Self.same($0, target) } }
                if found == nil {
                    // The last one left has no row any more, because nothing shares its name. The page checks the row itself.
                    let left = now.elements.filter { $0.name == target.name && $0.role == target.role }
                    if left.count == 1, left[0].context == nil, target.context != nil { found = left[0] }
                }
                guard var element = found else { break }
                element.context = target.context
                let taken = await take(.click(id: element.id), on: now.replacing(element), allowed: true)
                if case .did(let effect, let label) = taken {
                    clicked += 1
                    scriptSteps.append(label)
                    if effect.newPage { now = (try? await look(textChars: 0, first: false)) ?? now }
                    break
                }
                if taken == .stopped { halt = .stopped; return Self.stopAnswer }
                if taken == .newWords { halt = .newWords; return Self.stopAnswer }
                if case .unsure(let label) = taken { halt = .unsure(label); return Self.stopAnswer }
                if taken == .notAllowed { halt = .notAllowed; return Self.stopAnswer }
                guard attempt == 0, taken == .stale, let fresh = try? await look(textChars: 0, first: false) else { break }
                now = fresh
            }
        }
        return Self.answer(clicked)
    }

    static func describe(_ tab: PageTab) -> [String: Any] {
        let host = URL(string: tab.url)?.host?.lowercased() ?? ""
        var out: [String: Any] = [
            "id": tab.id, "title": pageWords(tab.title, max: 200), "site": host.hasPrefix("www.") ? String(host.dropFirst(4)) : host, "address": tab.url, "front": tab.active,
            "shown": tab.shown ?? tab.active, "pinned": tab.pinned ?? false, "playing": tab.audible ?? false, "muted": tab.muted ?? false, "asleep": tab.asleep ?? false
        ]
        if let idle = tab.idleMs { out["minutes"] = Int(idle / 60_000) }
        if let window = tab.windowId { out["window"] = window }
        if let group = tab.groupId { out["group"] = group }
        return out
    }

    static func describe(_ page: PageSnapshot) -> [String: Any] {
        [
            "app": page.app != nil, "loading": page.busy, "tab": page.tabID, "title": page.title, "address": page.url, "text": page.text,
            "controls": page.elements.map { element -> [String: Any] in
                var out: [String: Any] = ["id": element.id, "role": element.role, "name": element.name, "tab": page.tabID]
                if let value = element.value { out["value"] = value }
                if let context = element.context { out["context"] = context }
                if let href = element.href { out["href"] = href }
                if let options = element.options { out["options"] = options }
                if element.selected == true { out["selected"] = true }
                if element.disabled == true { out["disabled"] = true }
                return out
            }
        ]
    }

    // MARK: Time limits

    func limited<T: Sendable>(_ ms: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await Self.limited(ms, work)
    }

    /// Runs `work` with a time limit. It does not wait for work that ignores being cancelled. With `afterStop`, what it still says
    /// within that time after a stop counts: something it did may be in there.
    static func limited<T: Sendable>(_ ms: Double, afterStop: Double = 0, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.wait(continuation)
                let job = Task {
                    do { once.give(.success(try await work())) } catch { once.give(.failure(error)) }
                }
                let clock = Task {
                    try? await Task.sleep(nanoseconds: UInt64(ms * 1_000_000))
                    if !Task.isCancelled { once.give(.failure(PageBrowserError.unsure)) }
                }
                once.keep { job.cancel(); clock.cancel() }
            }
        } onCancel: {
            guard afterStop > 0 else { return once.give(.failure(CancellationError())) }
            once.cut()
            Task {
                try? await Task.sleep(nanoseconds: UInt64(afterStop * 1_000_000))
                once.give(.failure(CancellationError()))
            }
        }
    }

    final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: T?
        var value: T? {
            get { lock.withLock { kept } }
            set { lock.withLock { kept = newValue } }
        }
    }

    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<T, Error>?
        private var early: Result<T, Error>?
        private var given = false, isCut = false
        private var cleanUp: (@Sendable () -> Void)?

        func wait(_ continuation: CheckedContinuation<T, Error>) {
            let ready: Result<T, Error>? = lock.withLock {
                if early == nil { waiting = continuation }
                return early
            }
            if let ready { continuation.resume(with: ready) }
        }

        func keep(_ action: @escaping @Sendable () -> Void) {
            let now = lock.withLock { () -> Bool in
                if given || isCut { return true }
                cleanUp = action
                return false
            }
            if now { action() }
        }

        /// Tells the work to stop, and still takes its answer.
        func cut() {
            let action = lock.withLock { () -> (@Sendable () -> Void)? in
                isCut = true
                return cleanUp
            }
            action?()
        }

        func give(_ result: Result<T, Error>) {
            let (continuation, after) = lock.withLock { () -> (CheckedContinuation<T, Error>?, (@Sendable () -> Void)?) in
                guard !given else { return (nil, nil) }
                given = true
                if waiting == nil { early = result }
                defer { waiting = nil; cleanUp = nil }
                return (waiting, cleanUp)
            }
            continuation?.resume(with: result)
            after?()
        }
    }
}
