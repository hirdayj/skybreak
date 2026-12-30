import CloudglideCore
import Foundation

/// What a step did, as the page itself reported it.
public struct PageEffect: Sendable, Equatable {
    /// False when nothing on the page changed. Nil when the page can't say.
    public var changed: Bool?
    /// The page was left or replaced, so its ids are no longer good.
    public var newPage: Bool
    /// The tab the task goes on in, when the step opened or chose one.
    public var tab: Int?

    public init(changed: Bool? = nil, newPage: Bool = false, tab: Int? = nil) {
        self.changed = changed
        self.newPage = newPage
        self.tab = tab
    }
}

/// What closing some tabs would lose.
public struct TypedText: Sendable, Equatable {
    /// Those with text somebody typed and didn't send.
    public var tabs: [Int]
    /// Those that didn't answer in time. Nobody knows, so they count as if they had some.
    public var unchecked: [Int]

    public init(tabs: [Int] = [], unchecked: [Int] = []) {
        self.tabs = tabs
        self.unchecked = unchecked
    }
}

public enum PageBrowserError: Error, Sendable, Equatable {
    /// The page changed since it was read. Nothing was done.
    case stale
    /// The browser said no, and nothing was done. The text is for the model and the owner.
    case refused(String)
    /// No clear answer came back, so the step may or may not have happened. Never repeat it.
    case unsure
    case sensitiveSite
    /// A page extensions can't read, or no extension.
    case unavailable
    /// Something typed on the page would be lost. Nothing was done yet.
    case wouldLose
    /// The page itself asks "Leave site?", and answers nothing until the owner did.
    case pageAsks
}

/// What came of pointing at something on the page.
public enum GuideState: Sendable, Equatable {
    case waiting
    /// The owner did it. `leaving`: and the page is on its way out.
    case clicked(leaving: Bool)
    case off
}

/// The browser, as the page lane sees it. `SkybreakBrowser` has the real one, the tests a made-up one.
public protocol PageBrowser: Sendable {
    func read(textChars: Int) async throws -> PageSnapshot
    /// Another tab than the one in front.
    func read(tab: Int, textChars: Int) async throws -> PageSnapshot
    /// A local signal, or nil when this browser only supports polling.
    func pageChanged(since page: PageSnapshot, waitMs: Int) async -> Bool?
    func perform(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect
    /// Waits, within a limit, until a new page has loaded and is quiet.
    func settle() async
    /// The same for one tab, also when another one is in front by now.
    func settle(tab: Int) async
    /// The next look without a tab is at whatever is in front now.
    func followFront() async

    // Tabs as a set. Each is one call to the browser.
    func tabList() async throws -> TabList
    func closeTabs(_ ids: [Int]) async throws -> ClosedTabs
    func openTabs(_ tabs: [ClosedTab], front: Bool) async throws -> [Int]
    func changeTabs(_ ids: [Int], _ change: TabChange) async throws -> [Int]
    func readTabs(_ ids: [Int], maxChars: Int) async throws -> [TabText]
    func unsavedTabs(_ ids: [Int]) async throws -> TypedText

    // Through Chrome's debugger connection.
    /// A click the page can't tell from a hand's.
    func realClick(_ id: String, on page: PageSnapshot) async throws -> PageEffect
    /// With `readOnly`, it is stopped before it changes anything, and says so.
    func evaluate(_ code: String, on page: PageSnapshot, readOnly: Bool) async throws -> PageScript
    /// One stretch of a watch. When its task is cancelled, the browser ends it at once.
    func watch(_ stretch: WatchStretch, on page: PageSnapshot) async throws -> WatchAnswer

    /// How a page is built: tags, classes and a few words. Nil for the one in front.
    func outline(tab: Int?, maxChars: Int) async throws -> String

    /// Finds where pasted things go, and puts the cursor there.
    func pasteSpot(on page: PageSnapshot) async throws -> PasteSpot
    /// Pastes what is on the clipboard, and counts what arrived. `ends`: its first and last row.
    func paste(ends: [String], on page: PageSnapshot) async throws -> Pasted
    /// Chooses everything on the page and copies it to the clipboard.
    func copyAll(on page: PageSnapshot) async throws
    /// All rows of a table or a list in an app, also those that aren't in view.
    func rows(in id: String, on page: PageSnapshot, most: Int) async throws -> [[String]]

    // What is only asked for now and then.
    /// The step again, after the owner said yes to losing what is typed.
    func performLosing(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect
    /// The same for closing.
    func closeTabsLosing(_ ids: [Int]) async throws -> ClosedTabs
    /// A picture of one tab, and nothing else on the screen. Nil for the one in front.
    func picture(tab: Int?) async throws -> TabPicture
    /// Points at something, or with nothing given goes on waiting for the owner's click. Each call waits half a second at most.
    func guide(_ id: String?, text: String, number: Int, on page: PageSnapshot) async throws -> GuideState
    func guideOff(on page: PageSnapshot) async
    func upload(_ file: UploadFile, into id: String, on page: PageSnapshot) async throws -> PageEffect
}

/// What a browser can't do, it says. Then something else is tried.
extension PageBrowser {
    public func read(tab: Int, textChars: Int) async throws -> PageSnapshot { try await read(textChars: textChars) }
    public func pageChanged(since page: PageSnapshot, waitMs: Int) async -> Bool? { nil }
    public func settle(tab: Int) async { await settle() }
    public func followFront() async {}
    public func closeTabs(_ ids: [Int]) async throws -> ClosedTabs { throw PageBrowserError.unavailable }
    public func openTabs(_ tabs: [ClosedTab], front: Bool) async throws -> [Int] { throw PageBrowserError.unavailable }
    public func changeTabs(_ ids: [Int], _ change: TabChange) async throws -> [Int] { throw PageBrowserError.unavailable }
    public func readTabs(_ ids: [Int], maxChars: Int) async throws -> [TabText] { throw PageBrowserError.unavailable }
    public func unsavedTabs(_ ids: [Int]) async throws -> TypedText { TypedText() }
    public func realClick(_ id: String, on page: PageSnapshot) async throws -> PageEffect { try await perform(.click(id: id), on: page) }
    public func evaluate(_ code: String, on page: PageSnapshot, readOnly: Bool) async throws -> PageScript { throw PageBrowserError.unavailable }
    public func watch(_ stretch: WatchStretch, on page: PageSnapshot) async throws -> WatchAnswer { throw PageBrowserError.unavailable }
    public func outline(tab: Int?, maxChars: Int) async throws -> String { throw PageBrowserError.unavailable }
    public func pasteSpot(on page: PageSnapshot) async throws -> PasteSpot { throw PageBrowserError.unavailable }
    public func paste(ends: [String], on page: PageSnapshot) async throws -> Pasted { throw PageBrowserError.unavailable }
    public func copyAll(on page: PageSnapshot) async throws { throw PageBrowserError.unavailable }
    public func rows(in id: String, on page: PageSnapshot, most: Int) async throws -> [[String]] { throw PageBrowserError.refused("rows() is for apps. In a page, use collect or inPage") }
    public func performLosing(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect { try await perform(action, on: page) }
    public func closeTabsLosing(_ ids: [Int]) async throws -> ClosedTabs { try await closeTabs(ids) }
    public func picture(tab: Int?) async throws -> TabPicture { throw PageBrowserError.unavailable }
    /// Of the tab in front.
    public func picture() async throws -> TabPicture { try await picture(tab: nil) }
    public func guide(_ id: String?, text: String, number: Int, on page: PageSnapshot) async throws -> GuideState { throw PageBrowserError.unavailable }
    public func guideOff(on page: PageSnapshot) async {}
    public func upload(_ file: UploadFile, into id: String, on page: PageSnapshot) async throws -> PageEffect { throw PageBrowserError.unavailable }
}

public struct PageScript: Sendable, Equatable {
    /// It would change something. Nothing has happened yet.
    public var changes: Bool
    public var value: String?
    public var error: String?
    /// It ran, and the page left before it could say what came of it.
    public var left: Bool

    public init(changes: Bool = false, value: String? = nil, error: String? = nil, left: Bool = false) {
        self.changes = changes
        self.value = value
        self.error = error
        self.left = left
    }
}

public enum PageLaneResult: Sendable, Equatable {
    /// `answer` is what the model said, `steps` what was done.
    case worked(answer: String?, steps: [String])
    /// The deeper model goes on from here.
    case handOver(RouteReason, steps: [String], page: PageSnapshot?)
    /// It ends here, with one plain line for the owner.
    case ended(String, steps: [String])
    /// The owner didn't allow a step.
    case refused(steps: [String])
    /// The words were for somebody else. Nothing was done.
    case notForMe
    case stopped
}

public struct PageLaneLimits: Sendable {
    public var readMs: Double = 500
    /// The first read of a tab also loads the reader into it.
    public var firstReadMs: Double = 1_500
    public var actMs: Double = 6_000
    /// So many answers in a row that led nowhere, and something else has to do it.
    public var failures = 2
    /// A script inside the page that changes something, and may have to wait for the page in between.
    public var scriptMs: Double = 30_000
    /// One stretch of a watch. New words and a question wait no longer than this.
    public var watchMs = 500
    /// How long a watch goes on when the model names no time, and the most it can name.
    public var watchSeconds: Double = 60
    public var mostWatchSeconds: Double = 300
    /// Local observations between model calls when the next step depends on a change.
    public var pollMs: Double = 250
    public var recheckMs: Double = 10_000
    /// A watch that only finds what it did already, or can't get what it needs, says so after this.
    public var stuckMs: Double = 10_000
    /// A long list, page after page. It shows how far it is, and can be stopped at any time.
    public var choreSeconds: Double = 1_800
    /// How long a model may be silent in the middle of its answer. A long answer that keeps coming is never cut off.
    public var silenceMs: Double = 8_000
    /// Looks at the page in one stretch. A job that gets somewhere starts another one, see `Headway`.
    public var rounds = 6
    public var mostLooks = 80
    /// How long a step that worked before is looked for, before the model takes over.
    public var againMs: Double = 1_500
    /// A step was done and the page says it is loading: this long before a model is asked about half a page.
    public var fillsMs: Double = 1_000
    /// "I see no results", said about a page that is still loading, and about one that doesn't say so. This long before that is believed.
    public var loadingMs: Double = 8_000
    public var emptyMs: Double = 2_000
    /// How long "show me how" waits for the owner's click, and how many things it shows for one request.
    public var guideSeconds: Double = 120
    public var mostShown = 25
    /// Before the one more try after a busy or lost model.
    public var tryAgainMs: Double = 700
    /// So many tries once something was done, each after a longer pause. Before that somebody is waiting for a word, so only one.
    public var modelTries = 4
    /// Without a word from the model for this long, the island says that it is thinking.
    public var thinkingMs: Double = 1_200
    public init() {}
}

/// Does one request in the browser: reads the page as text, lets the quick model name the steps or write a script, and does
/// each step as soon as its line is complete. No screenshot. Cancelling its task stops the model and everything after it.
public struct PageLane: Sendable {
    private let hands: BrowserHands
    private var model: (any QuickModel)?
    private var limits: PageLaneLimits
    private let timer: RequestTimer?
    private let inbox: TaskInbox
    private let chores: ChoreMemory
    /// What worked before, so that the second time needs no model.
    private let kept: KeptSteps?
    private let undo: UndoBook?
    /// What the owner wants kept in mind at a place: its site, its title, its app.
    private let notes: @Sendable ([String]) async -> [String]
    private let show: @Sendable (String) async -> Void
    private let reads: @Sendable (String) async -> Void
    /// Only the kind, for the report and for what the owner is told.
    private let trouble: (@Sendable (ModelTrouble, String) async -> Void)?

    /// `inbox`: what the owner says while it works. `closed`: the tabs closed last.
    public init(
        browser: any PageBrowser, model: (any QuickModel)?, risk: PageRisk = PageRisk(), limits: PageLaneLimits = PageLaneLimits(),
        timer: RequestTimer? = nil, inbox: TaskInbox = TaskInbox(), closed: ClosedTabMemory = ClosedTabMemory(), runner: (any ScriptRunner)? = nil,
        chores: ChoreMemory = ChoreMemory(), clipboard: (any Clipboard)? = nil, files: UploadFiles = UploadFiles(), kept: KeptSteps? = nil, undo: UndoBook? = nil,
        notes: @escaping @Sendable ([String]) async -> [String] = { _ in [] }, trouble: (@Sendable (ModelTrouble, String) async -> Void)? = nil, asksFirst: @escaping @Sendable () async -> Bool = { true }, ask: @escaping BrowserHands.Ask,
        show: @escaping @Sendable (String) async -> Void = { _ in }, reads: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        hands = BrowserHands(browser: browser, said: "", risk: risk, limits: limits, timer: timer, closed: closed, inbox: inbox, runner: runner, chores: chores, clipboard: clipboard, files: files, undo: undo,
                             asksFirst: asksFirst, ask: ask, show: show, reads: reads)
        self.model = model
        self.limits = limits
        self.timer = timer
        self.inbox = inbox
        self.chores = chores
        self.kept = kept
        self.undo = undo
        self.notes = notes
        self.show = show
        self.reads = reads
        self.trouble = trouble
    }

    /// One set of hands for the job, including the tab, sources, held text and duplicate protection.
    public func using(_ model: any QuickModel, deeper: Bool = false) -> PageLane {
        var lane = self
        lane.model = model
        if deeper { lane.limits.rounds = 30; lane.limits.failures = 4 }
        return lane
    }

    public func agentBrowser(apps: Bool) -> ScriptBrowser { ScriptBrowser(hands, apps: apps) }

    /// The last address it opened.
    public func opened() async -> String? { await hands.opened }

    /// Only the exact commands. Nil when this isn't one, or when it isn't certain what is meant.
    /// `pointed`: where the pointer was when the owner began to speak, for "click this".
    public func runExact(_ request: String, said: String? = nil, pointed: PointedAt? = nil) async -> PageLaneResult? {
        await hands.hear(said ?? request)
        if case .clickHere(let button)? = HandCommand.parse(request) {
            // The browser clicks what it knows by name, with the same rules as any click. The rest is done with the pointer.
            guard button == .click, let pointed, let page = try? await hands.look(textChars: 0, first: true), let element = page.element(under: pointed) else {
                return Task.isCancelled ? .stopped : nil
            }
            return await exact([.click(id: element.id)], on: page)
        }
        if let command = TabCommand.parse(request) {
            if command == .reopen {
                if case .did(_, let label) = await hands.take(.reopenTabs, on: Self.nowhere) { return .worked(answer: nil, steps: [label]) }
                return Task.isCancelled ? .stopped : .worked(answer: command.nothingToDo, steps: [])
            }
            guard let list = try? await hands.tabs() else { return Task.isCancelled ? .stopped : nil }
            guard let step = command.step(for: list) else { return command.isCertain ? .worked(answer: command.nothingToDo, steps: []) : nil }
            return await exact([step], on: nil)
        }
        if let address = PageCommand.address(in: request) { return await exact([.open(url: address)], on: nil) }
        if let query = PageCommand.webQuery(request) { return await exact([.search(query)], on: nil) }
        guard let command = PageCommand.parse(request) else { return nil }
        if case .steps(let steps) = command, case .small(.zoom)? = steps.first, let front = (try? await hands.tabs())?.open.first(where: \.active), PageSites.drawsItself(front.url) {
            // A drawing or a map has a zoom of its own, and the keys reach that one.
            return nil
        }
        if case .steps(let steps) = command { return await exact(steps, on: nil) }
        do {
            if case .tab = command {
                guard let steps = command.steps(on: Self.nowhere, tabs: try await hands.tabs().open) else { return nil }
                return await exact(steps, on: nil)
            }
            if case .search(let text, _) = command, let front = (try? await hands.tabs())?.open.first(where: \.active), ActionParser.webAddress(front.url) == nil,
               PageCommand.place(in: text) == nil {
                // A new tab. There is nothing on it to search with.
                return await exact([.search(text)], on: nil)
            }
            let page = try await hands.look(textChars: 0, first: true)
            guard let steps = command.steps(on: page, tabs: []) else { return nil }
            return await exact(steps, on: page)
        } catch {
            return Task.isCancelled ? .stopped : nil
        }
    }

    /// "Undo that". Nil when the last request changed nothing here.
    public func undoLast() async -> PageLaneResult? {
        guard let undo else { return nil }
        return await hands.putBack(undo)
    }

    static let nowhere = PageSnapshot(tabID: -1, docID: "", url: "", title: "", elements: [])

    private func exact(_ steps: [PageAction], on page: PageSnapshot?) async -> PageLaneResult? {
        var done: [String] = []
        var page = page
        for step in steps {
            switch await hands.take(step, on: page ?? Self.nowhere) {
            case .did(let effect, let label):
                done.append(label)
                // The cursor is in that field now, so Enter searches.
                if case .type(let id, _) = step { page = page?.withCursor(in: id) }
                if case .click = step, effect.changed == false {
                    return .ended("I clicked it, but nothing changed.", steps: done)
                }
            case .stale: return nil
            case .refusedByPage(let why):
                if case .click = step { return nil }
                // Nothing plays here. Then something else is meant.
                if case .small(let small) = step, small.isPlayer { return nil }
                return .ended(why, steps: done)
            case .notAllowed: return .refused(steps: done)
            case .unsure(let label): return .ended(Self.unsureLine(label), steps: done)
            case .sensitive: return .ended(Self.sensitiveLine, steps: done)
            case .pageAsks: return .ended(Self.pageAsksLine, steps: done)
            case .nobodyClicked: return .ended(Self.waitedLine, steps: done)
            case .unavailable: return done.isEmpty ? nil : .ended("The browser stopped answering.", steps: done)
            // Changed while it asked. The new words decide.
            case .newWords: return nil
            case .stopped: return .stopped
            }
        }
        return .worked(answer: nil, steps: done)
    }

    static let sensitiveLine = "I don't read or use bank and password sites."
    static let pageAsksLine = "The page is asking whether to leave. Answer that in the browser, then ask me again."
    static let waitedLine = "I stopped waiting for your click. Ask again and I'll show you."

    // MARK: With the quick model

    /// `talk` and `id`: what was asked before, and which of it this is.
    /// `done`: what another model did for it already.
    /// `said`: the owner's own words, when `request` is a model's version of them.
    /// `unclear`: they may have been for somebody else, and the model may say so.
    /// `pointed`: where the pointer was when they began to speak, for "this" and "that".
    public func run(_ request: String, said: String? = nil, talk: Conversation = Conversation(), id: Int = .max, done: [String] = [], unclear: Bool = false,
                    pointed: PointedAt? = nil) async -> PageLaneResult {
        let task = TaskRequest(request, said: said)
        var before: [String] = []
        if done.isEmpty, !Chore.isMultiStep(task.text), !EndOfJob.isOngoing(task.text), let kept, !inbox.hasNews, kept.mayFit(task.text) {
            await hands.hear(task.said)
            switch await again(task.text, kept) {
            case .over(let result):
                inbox.onNews(nil)
                return Task.isCancelled ? .stopped : result
            case .goOn(let steps): before = steps
            }
        }
        guard let model else { return .handOver(.noQuickModel, steps: before, page: nil) }
        let result = await rounds(task, talk: talk, id: id, done: done, before: before, unclear: unclear, pointed: pointed, model: model)
        inbox.onNews(nil)
        await model.finished()
        return Task.isCancelled ? .stopped : result
    }

    /// The page and the question for the first look, before it is certain that these are all the words. It does nothing, and
    /// `run` asks the same question again. `EarlyAnswer` then has the answer already. Nil when a first look needs more than the page.
    public func ahead(_ request: String, talk: Conversation, id: Int, unclear: Bool, pointed: PointedAt? = nil) async -> (prompt: QuickPrompt, page: PageSnapshot)? {
        let task = TaskRequest(request)
        let all = PageRisk.words(request)
        guard !all.contains("tabs"), !all.contains("tab"), !Chore.sounds(request), chores.line(for: request) == nil,
              let page = try? await hands.look(textChars: Self.textChars(for: task), first: true), !page.docID.isEmpty, !page.needsPicture, !Task.isCancelled else { return nil }
        return (Self.prompt(task, looks: 0, page: page, tabs: [], history: [], talk: talk, id: id, owed: nil, saidDone: false, unclear: unclear,
                            pointed: Self.pointedID(pointed, for: task, on: page), notes: await notesHere(page)), page)
    }

    private func notesHere(_ page: PageSnapshot) async -> [String] {
        page.docID.isEmpty ? [] : await notes([URL(string: page.url)?.host ?? "", page.title, page.app?.name ?? ""])
    }

    /// Only when the words point at something.
    private static func pointedID(_ pointed: PointedAt?, for task: TaskRequest, on page: PageSnapshot) -> String? {
        guard let pointed, PointedAt.isMeant(in: task.said) else { return nil }
        return page.element(under: pointed)?.id
    }

    /// A question needs more of the text.
    private static func textChars(for task: TaskRequest) -> Int {
        if Chore.transfersText(task.text) { return 12_000 }
        let first = PageRisk.words(task.fresh ?? task.text).first ?? ""
        return task.text.contains("?") || ["what", "how", "who", "when", "where", "which", "read", "find", "is", "does", "tell"].contains(first) ? 10_000 : 4_000
    }

    private static func prompt(_ task: TaskRequest, looks: Int, page: PageSnapshot, tabs: [PageTab], history: [String], talk: Conversation, id: Int,
                               owed: String?, saidDone: Bool, unclear: Bool, pointed: String?, notes: [String], progress: String = "") -> QuickPrompt {
        var look = QuickLook(request: task.text, added: looks > 0 ? task.fresh : nil, page: page, tabs: tabs, history: history, talk: talk, id: id)
        look.owed = owed
        look.saidDone = saidDone
        look.unclear = unclear
        look.pointed = pointed
        look.notes = notes
        look.progress = progress
        return QuickPrompt(
            system: QuickPromptBuilder.system,
            user: QuickPromptBuilder.user(request: task.text, page: page, tabs: tabs, history: history, earlier: talk.before(id), owed: owed, saidDone: saidDone, unclear: unclear, pointed: pointed, notes: notes, progress: progress),
            continues: looks > 0, look: look)
    }

    // MARK: What worked before

    private enum Again {
        case over(PageLaneResult)
        /// With what was done already. The model takes it from there.
        case goOn([String])
    }

    /// The same steps as the last time, each one looked for on the page as it is now, and judged by the same rules.
    private func again(_ request: String, _ kept: KeptSteps) async -> Again {
        guard let start = try? await hands.look(textChars: 0, first: true) else { return Task.isCancelled ? .over(.stopped) : .goOn([]) }
        var steps: [String] = []
        ways: for plan in kept.plans(for: request, on: start.home) {
            if let script = plan.script {
                let ran = await hands.run(script)
                steps += ran.steps
                switch ran.end {
                case .finished:
                    guard ran.value == nil, !ran.steps.isEmpty else { break }
                    return inbox.close() ? .over(.worked(answer: ran.answer, steps: steps)) : .goOn(steps)
                case .failed: break
                case .newWords: return .goOn(steps)
                case .notAllowed: return .over(.refused(steps: steps))
                case .stopped: return .over(.stopped)
                case .unsure(let label): return .over(.ended(Self.unsureLine(label), steps: steps))
                case .sensitive: return .over(.ended(Self.sensitiveLine, steps: steps))
                }
                kept.forget(plan)
                if steps.isEmpty { continue ways }
                return .goOn(steps)
            }
            for (index, step) in plan.steps.enumerated() {
                if Task.isCancelled { return .over(.stopped) }
                if inbox.hasNews { return .goOn(steps) }
                guard let (page, action) = await find(step, plan.words, kept, from: index == 0 ? start : nil) else {
                    if Task.isCancelled { return .over(.stopped) }
                    // Another start of the same request. That way is still good from where it began.
                    if index == 0 { continue ways }
                    kept.forget(plan)
                    return .goOn(steps)
                }
                switch await hands.take(action, on: page) {
                case .did(let effect, let label):
                    guard effect.changed != false || !Self.mustChange(action) else {
                        kept.forget(plan)
                        return .goOn(steps)
                    }
                    steps.append(label)
                case .stale, .refusedByPage, .unavailable:
                    kept.forget(plan)
                    return .goOn(steps)
                case .newWords: return .goOn(steps)
                case .notAllowed: return .over(.refused(steps: steps))
                case .stopped: return .over(.stopped)
                case .unsure(let label): return .over(.ended(Self.unsureLine(label), steps: steps))
                case .sensitive: return .over(.ended(Self.sensitiveLine, steps: steps))
                case .pageAsks: return .over(.ended(Self.pageAsksLine, steps: steps))
                case .nobodyClicked: return .over(.ended(Self.waitedLine, steps: steps))
                }
            }
            return inbox.close() ? .over(.worked(answer: nil, steps: steps)) : .goOn(steps)
        }
        return .goOn(steps)
    }

    public static func unsureLine(_ label: String) -> String { "I'm not sure that worked: \(label). Have a look before trying again." }

    /// A page may still be putting its things in place, so it gets a moment.
    private func find(_ step: KeptSteps.Step, _ words: [String], _ kept: KeptSteps, from start: PageSnapshot?) async -> (PageSnapshot, PageAction)? {
        if let start { return kept.action(for: step, words, on: start).map { (start, $0) } }
        let end = MonotonicClock.nowMs() + limits.againMs
        while !Task.isCancelled {
            if let page = try? await hands.look(textChars: 0, first: false), let action = kept.action(for: step, words, on: page) { return (page, action) }
            if inbox.hasNews || MonotonicClock.nowMs() >= end { return nil }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        return nil
    }

    private func rounds(_ asked: TaskRequest, talk: Conversation, id: Int, done: [String], before: [String], unclear: Bool, pointed: PointedAt?,
                        model: any QuickModel) async -> PageLaneResult {
        var task = asked
        /// It wrote "done" with something still owed, and was asked once more.
        var askedAgain = false
        var remindedAt: Int?
        /// Its words were no end yet, and it was asked to go on. `heldBack`: those words, in case they were right after all.
        var sentBack = false, heldBack: String?
        /// The last click changed nothing that the page noticed. The next look shows whether it only took a moment.
        var noEffect: PageSnapshot?
        var answers: [String] = []
        var looks = 0
        var left = limits.rounds
        var history = done + before
        var steps = before
        var failures = 0
        /// The steps so far, to be kept when nothing went wrong and no model had to say anything.
        var made: [KeptSteps.Made] = []
        var script: KeptSteps.Script?
        var isTidy = done.isEmpty && before.isEmpty
        var lastPage: PageSnapshot?
        /// How many things were pointed at.
        var shown = 0
        var tries = 0
        var headway = Headway(most: limits.mostLooks)
        /// Pages that go on saying they load, and how often "there is nothing" was checked.
        var endless: Set<String> = []
        var checked = 0
        var waitFrom: PageSnapshot?
        var prepared: PreparedClick?
        var waitingMs = 0.0
        var resumedAt = 0
        var followUp = ""
        var ongoing = EndOfJob.isOngoing(task.text)
        await hands.hear(task.said)

        while true {
            if looks >= limits.mostLooks { break }
            if left <= 0, headway.goesOn() { left = limits.rounds }
            guard left > 0 || inbox.hasNews else { break }
            if Task.isCancelled { return .stopped }
            // Between two steps is where new words get in.
            let news = inbox.take()
            if !news.isEmpty {
                isTidy = false
                if news.contains(where: \.changesRequest) { await hands.changedRequest() }
                remindedAt = nil
                task.take(news)
                ongoing = EndOfJob.isOngoing(task.text)
                waitFrom = nil
                prepared = nil
                followUp = ""
                await hands.hear(task.said)
                askedAgain = false
                left = limits.rounds
                failures = 0
            }
            left -= 1
            let all = PageRisk.words(task.text)
            // Several tabs are not a matter of the page in front, so nothing waits for it.
            let transfer = Chore.transfersText(task.text)
            let onlyTabs = looks == 0 && all.contains("tabs") && !transfer
            let chore = looks == 0 && !onlyTabs && Chore.sounds(task.text)
            async let built = chore ? hands.outline() : nil
            async let list = all.contains("tab") || all.contains("tabs") || chore || transfer ? (try? await hands.tabs()) : nil
            var page = Self.nowhere
            var unreadable = false
            var unchangedAfterWait = false
            if !onlyTabs {
                do {
                    if let previous = waitFrom {
                        waitFrom = nil
                        let remaining = limits.mostWatchSeconds * 1_000 - waitingMs
                        guard remaining > 0 else { return .ended(Self.waitLimit, steps: steps) }
                        let began = MonotonicClock.nowMs()
                        let interactive = EndOfJob.isInteractive(task.text)
                        page = try await waitForChange(from: previous, textChars: Self.textChars(for: task), remaining: remaining, interactive: interactive)
                        let spent = MonotonicClock.nowMs() - began
                        timer?.took(.pageWaitMs, ms: spent)
                        waitingMs += spent
                        if Task.isCancelled { return .stopped }
                        if inbox.hasNews { continue }
                        unchangedAfterWait = page.samePrompt(as: previous, ignoringClock: interactive)
                        if unchangedAfterWait && waitingMs >= limits.mostWatchSeconds * 1_000 { return .ended(Self.waitLimit, steps: steps) }
                        // Identical turns can recur without a new URL or a new button.
                        // Renew only after both an action and a change while waiting.
                        if !unchangedAfterWait, steps.count > resumedAt {
                            resumedAt = steps.count
                            left = max(left, limits.rounds - 1)
                        }
                        followUp = (unchangedAfterWait ? "The page is unchanged. " : "The page changed. ")
                            + "Check the requested condition now. Continue if ready, otherwise use wait again. Don't repeat completed steps.\n"
                    } else {
                        if looks > 0 { await reads("Reading the page") }
                        page = try await hands.look(textChars: Self.textChars(for: task), first: looks == 0)
                    }
                    if page.busy, looks > 0, !endless.contains(page.docID) {
                        page = await filled(page, textChars: Self.textChars(for: task))
                        if page.busy { endless.insert(page.docID) }
                    }
                } catch PageBrowserError.pageAsks {
                    return .ended(Self.pageAsksLine, steps: steps)
                } catch PageBrowserError.sensitiveSite {
                    // The weather has nothing to do with the bank in front. That stays unread, and the rest goes on without it.
                    if !TabTalk.isAboutTabs(task.text), !LookUp.isAboutTheWorld(task.text) { return .ended(Self.sensitiveLine, steps: steps) }
                } catch {
                    if Task.isCancelled { return .stopped }
                    unreadable = true
                }
            }
            // A new tab and Chrome's own pages can't be read, but there is a lot that needs no page.
            var known = await list
            if unreadable, known == nil { known = try? await hands.tabs() }
            if looks == 0, let line = chores.line(for: task.text) ?? chores.line(for: task.said) { history.append(line) }
            if let built = await built { history.append(QuickPromptBuilder.outlineLine + built) }
            if Task.isCancelled { return .stopped }
            if unreadable, known == nil { return .handOver(.unreadablePage, steps: steps, page: lastPage) }
            let tabs = known?.open ?? []
            if !page.docID.isEmpty {
                lastPage = page
                if let before = noEffect, !page.looksLike(before) {
                    noEffect = nil
                    inbox.paid()
                }
                // A big copy or a paste works on a page that draws itself too.
                if page.needsPicture, !(ongoing && page.hasTextChoices), !LookUp.isAboutTheWorld(task.text), !TabTalk.isAboutTabs(task.text), ongoing || !Chore.sounds(task.text) && !Chore.goesOn(task.text),
                   !(PaintedWriting.takesWords(page.url) && PaintedWriting.sounds(task.text)) { return .handOver(.needsPicture, steps: steps, page: page) }
            }

            // Once something was done or added, it was for the app.
            let planned = prepared?.ready(on: page, request: task.text)
            prepared = nil
            if ongoing && page.seq > 0 && page.app == nil && planned == nil {
                // Arm before asking. Only a dirty bit is kept while the model thinks.
                _ = await hands.browser.pageChanged(since: page, waitMs: 0)
                if Task.isCancelled { return .stopped }
                if inbox.hasNews { continue }
            }
            let maybe = unclear && looks == 0 && news.isEmpty
            let prompt = Self.prompt(task, looks: looks, page: page, tabs: tabs, history: history, talk: talk, id: id, owed: inbox.owed, saidDone: askedAgain, unclear: maybe,
                                     pointed: looks == 0 ? Self.pointedID(pointed, for: task, on: page) : nil, notes: await notesHere(page),
                                     progress: await hands.progress.reminder + followUp)
            followUp = ""
            looks += 1
            task.seen()
            var parser = ActionParser()
            let answersBefore = answers.count
            let stepsBefore = made.count
            var answer: String?
            /// What a script told the person. That is said, whatever comes after it.
            var told: String?
            var didSomething = false
            var pageIsOld = false
            // Enter and Space go wherever the cursor is, and an earlier step may have moved it.
            var cursorMoved = false
            var lookAgain = false
            var finished = false
            var wantsWait = false
            var hiccup: String?
            var noted = false
            /// The owner said something: steps that were planned but not done are dropped.
            var newWords = false
            /// The last thing it did was go to another app, and it hasn't seen that one yet.
            var onlyWent = false
            var again = false
            // A long thought is work too. Gone, and over with, before the first step shows.
            var thinks: Task<Void, Never>? = Task { [reads, limits] in
                try? await Task.sleep(nanoseconds: UInt64(limits.thinkingMs * 1_000_000))
                if !Task.isCancelled { await reads("Thinking") }
            }
            defer { thinks?.cancel() }

            let events: AsyncStream<Heard>
            if let planned {
                events = AsyncStream { $0.yield(.prepared(planned)); $0.finish() }
            } else {
                events = listen(to: model, prompt: prompt)
            }
            reading: for await event in events {
                let lines: [ActionParser.Line]
                if let waiting = thinks {
                    waiting.cancel()
                    await waiting.value
                    thinks = nil
                }
                switch event {
                case .prepared(let move): lines = [.action(move), .action(.done)]
                case .text(let piece): lines = parser.feed(piece)
                case .end: lines = parser.finish()
                case .news:
                    newWords = true
                    break reading
                case .late, .failed:
                    if Task.isCancelled { return .stopped }
                    if case .failed(let trouble) = event {
                        await self.trouble?(trouble, model.name)
                        // Too busy, or the line broke: that is often over in a moment. What was done stays done.
                        if trouble.passes, tries < (steps.isEmpty ? 1 : limits.modelTries), !inbox.hasNews {
                            tries += 1
                            await show("Trying again")
                            let end = MonotonicClock.nowMs() + Double(Headway.pauseMs(try: tries - 1, first: Int(limits.tryAgainMs)))
                            while MonotonicClock.nowMs() < end, !Task.isCancelled, !inbox.hasNews { try? await Task.sleep(for: .milliseconds(50)) }
                            left += 1
                            again = true
                            break reading
                        }
                    } else { await self.trouble?(.lost, model.name) }
                    return .handOver(.quickModelFailed, steps: steps, page: lastPage)
                }
                for line in lines {
                    if Task.isCancelled { return .stopped }
                    if inbox.hasNews { newWords = true; break reading }
                    if case .when(let cue, let id) = line {
                        if ongoing, !didSomething, !inbox.holdsFinal {
                            prepared = PreparedClick(cue, id: id, on: page, request: task.text)
                        }
                        wantsWait = true
                        break reading
                    }
                    if case .wait = line {
                        wantsWait = true
                        break reading
                    }
                    guard case .action(let action) = line else {
                        hiccup = "a line you wrote was not a complete step"
                        lookAgain = true
                        break reading
                    }
                    // A question can change under the same buttons while the model
                    // is answering. Drop that answer before any input is sent.
                    if ongoing, !didSomething, page.seq > 0, page.app == nil,
                       await hands.browser.pageChanged(since: page, waitMs: 0) == true {
                        guard let latest = try? await hands.look(textChars: Self.textChars(for: task), first: false),
                              latest.samePrompt(as: page, ignoringClock: EndOfJob.isInteractive(task.text)) else {
                            followUp = "The prompt changed before you could act. Use the new state. No step from the previous answer ran.\n"
                            again = true
                            break reading
                        }
                        page = latest
                        if inbox.hasNews { newWords = true; break reading }
                    }
                    switch action {
                    case .done:
                        finished = true
                        break reading
                    case .say(let text):
                        answer = [answer, pageWords(text, max: 600)].compactMap { $0 }.joined(separator: " ")
                        continue
                    case .notForMe where maybe && steps.isEmpty && answer == nil: return .notForMe
                    case .tooHard, .notForMe:
                        return .handOver(.tooHard, steps: steps, page: lastPage)
                    case .run(let code):
                        let site = page.home
                        let ran = await hands.run(code)
                        // One script that did it all can be used again. Together with other steps it can't.
                        if script != nil || !made.isEmpty || ran.value != nil || ran.answer != nil || ran.end != .finished { isTidy = false }
                        script = KeptSteps.Script(site: site, code: code)
                        steps += ran.steps
                        history += ran.steps
                        if !ran.steps.isEmpty {
                            didSomething = true
                            pageIsOld = true
                            cursorMoved = true
                            noEffect = nil
                            inbox.paid()
                        }
                        if let words = ran.answer {
                            told = [told, words].compactMap { $0 }.joined(separator: " ")
                            if !answers.contains(where: { $0.contains(words) }) { answers.append(words) }
                            history.append("You told the person: \(words)")
                        }
                        switch ran.end {
                        case .finished:
                            guard let value = ran.value else { continue }
                            history.append(QuickPromptBuilder.scriptValue + value)
                            // A script that only looked is progress too.
                            didSomething = true
                            lookAgain = true
                            break reading
                        case .failed(let why):
                            history.append("Your script stopped: \(why)")
                            hiccup = why
                            noted = true
                            lookAgain = true
                            break reading
                        case .newWords:
                            if let line = chores.line(for: nil), !ran.steps.isEmpty { history.append(line) }
                            newWords = true
                            break reading
                        case .notAllowed: return .refused(steps: steps)
                        case .sensitive: return .ended(Self.sensitiveLine, steps: steps)
                        case .unsure(let label): return .ended(Self.unsureLine(label), steps: steps)
                        case .stopped: return .stopped
                        }
                    default: break
                    }
                    if let id = action.elementID {
                        // The ids are from a page that is gone. Look again instead of guessing.
                        if pageIsOld { lookAgain = true; break reading }
                        guard page.element(id) != nil else { hiccup = "\(id) is not on the page"; lookAgain = true; break reading }
                    }
                    if cursorMoved, case .press(let key) = action, key == "Enter" || key == "Space" { lookAgain = true; break reading }
                    switch await hands.take(action, on: page, pinned: planned != nil) {
                    case .did(let effect, let label):
                        didSomething = true
                        steps.append(label)
                        if effect.changed == false, Self.mustChange(action) {
                            noEffect = page
                            history.append(label + ": nothing on the page changed")
                            hiccup = "nothing changed"
                            noted = true
                            lookAgain = true
                            break reading
                        }
                        history.append(label)
                        noEffect = nil
                        if case .click(let id) = action, page.element(id)?.signIn == true {
                            // A trusted click confirms dispatch, not authentication.
                            isTidy = false
                            inbox.paid()
                            followUp = "Sign-in was clicked once. Verify the result before continuing. If still blocked, ask the person to finish in Chrome. Do not submit again.\n"
                            lookAgain = true
                            left = max(left, 1)
                            break reading
                        }
                        if case .inApp(.go) = action { onlyWent = steps.count == 1 } else { onlyWent = false }
                        made.append(KeptSteps.Made(action: action, page: page))
                        if Self.counts(action, for: inbox.owed) { inbox.paid() }
                        if await hands.foundAgain { pageIsOld = true }
                        if effect.newPage || BrowserHands.leavesPage(action) {
                            pageIsOld = true
                            cursorMoved = true
                        }
                        switch action {
                        case .type(let id, let text): page = page.withCursor(in: id, typed: text)
                        case .show:
                            // The owner did it, so the page is another one now, and there is more to show.
                            shown += 1
                            pageIsOld = true
                            cursorMoved = true
                            if shown < limits.mostShown { left = max(left, limits.rounds) }
                        case .doubleClick, .rightClick, .drag, .upload, .inApp: cursorMoved = true
                        case .click(let id) where page.element(id)?.isTextField == true: page = page.withCursor(in: id)
                        case .click, .select: cursorMoved = true
                        case .press(let key) where !["Up", "Down", "PageUp", "PageDown"].contains(key): cursorMoved = true
                        default: break
                        }
                        if case .type = action, !effect.newPage { cursorMoved = false }
                    case .stale:
                        hiccup = "the page changed before I could act"
                        lookAgain = true
                        break reading
                    case .refusedByPage(let why):
                        history.append("\(Self.label(action, on: page)) did not work: \(why)")
                        hiccup = why
                        noted = true
                        lookAgain = true
                        break reading
                    case .newWords:
                        newWords = true
                        break reading
                    case .unsure(let label):
                        return .ended(Self.unsureLine(label), steps: steps)
                    case .notAllowed: return .refused(steps: steps)
                    case .sensitive: return .ended(Self.sensitiveLine, steps: steps)
                    case .pageAsks: return .ended(Self.pageAsksLine, steps: steps)
                    case .nobodyClicked: return .ended(Self.waitedLine, steps: steps)
                    case .unavailable: return .handOver(.unreadablePage, steps: steps, page: lastPage)
                    case .stopped: return .stopped
                    }
                }
            }
            if Task.isCancelled { return .stopped }
            if newWords || inbox.hasNews { isTidy = false; continue }
            if again { continue }
            tries = 0
            if didSomething { headway.look(Self.place(page, after: steps.last)) }
            let spoke = [told, answer].compactMap { $0 }.joined(separator: " ")
            if wantsWait || !lookAgain && (EndOfJob.isWaiting(spoke, for: task.text) || unchangedAfterWait && finished && !didSomething && spoke.isEmpty) {
                guard !page.docID.isEmpty, !page.needsPicture || page.hasTextChoices && !unchangedAfterWait else { return .handOver(.needsPicture, steps: steps, page: lastPage) }
                if looks >= limits.mostLooks { return .ended(Self.waitLimit, steps: steps) }
                // Discard the rest of the old plan. A wait is neither an action nor a failure.
                answers.removeLast(answers.count - answersBefore)
                waitFrom = page
                ongoing = true
                isTidy = false
                failures = 0
                left = didSomething ? max(left, 1) : left + 1
                continue
            }
            if !lookAgain, finished || (!spoke.isEmpty && !didSomething) {
                // A script can run a watch and check the result itself. A direct
                // move can't have been checked in the answer that chose it.
                if ongoing, made.count > stepsBefore, !TurnTaking.isQuestion(spoke), !EndOfJob.givesUp(spoke) {
                    isTidy = false
                    followUp = "Check the result of the last step against the full request. Continue from here or use wait if it isn't time yet.\n"
                    continue
                }
                // "I see no results" about a page that is still being filled is no answer. It is looked at until there is something else to see.
                if checked < 3, !steps.isEmpty || page.busy, !page.docID.isEmpty, EndOfJob.foundNothing(spoke) {
                    checked += 1
                    let came = await hasMore(than: page, textChars: Self.textChars(for: task))
                    if Task.isCancelled { return .stopped }
                    if came || inbox.hasNews {
                        answers.removeLast(answers.count - answersBefore)
                        isTidy = false
                        left = max(left, 1)
                        history.append("You wanted to say: \(pageWords(spoke, max: 300)). That wasn't said, because the page was still loading. It shows more now, so look again")
                        continue
                    }
                }
                // A slow sign-in can still show the old form. Give it a chance
                // to leave, but never turn an unchanged form into success.
                let progress = await hands.progress
                if !didSomething, progress.signInDocument == page.docID, page.elements.contains(where: { $0.signIn == true }),
                   !TurnTaking.isQuestion(spoke), !EndOfJob.givesUp(spoke) {
                    let changed = await hasMore(than: page, textChars: Self.textChars(for: task))
                    if Task.isCancelled { return .stopped }
                    if changed || inbox.hasNews {
                        left = max(left, 1)
                        continue
                    }
                    return .ended("Chrome still shows the sign-in form. Please finish signing in there.", steps: steps)
                }
                // Don't accept a premature "done", even when it is accompanied by a success claim.
                // Preserve real questions and explanations. A repeated claim with no progress goes to the next model.
                if !inbox.hasNews, answers.isEmpty || progress.held != nil, !TurnTaking.isQuestion(spoke), !EndOfJob.givesUp(spoke), !EndOfJob.foundNothing(spoke),
                   let missing = progress.unfinished(task.text, answered: !spoke.isEmpty) {
                    guard remindedAt != steps.count else { return .handOver(.tooHard, steps: steps, page: lastPage) }
                    remindedAt = steps.count
                    isTidy = false
                    history.append("Problem: " + missing + ". If blocked, say why or ask for the missing detail")
                    continue
                }
                // "Done" without having done or said anything is not done.
                if answer == nil, answers.isEmpty { answer = heldBack }
                // It may be so already: "open it", and it is open. Then that is worth a word, and no reason for somebody else to try.
                if done.isEmpty, steps.isEmpty, answer == nil, answers.isEmpty, !sentBack, inbox.owed == nil, !inbox.hasNews {
                    sentBack = true
                    left = max(left, 1)
                    history.append("Problem: " + (TabTalk.shows(task.text) ? TabTalk.mustShow : "you did nothing and said nothing. Do it now. If it is so already, say that in one short sentence"))
                    continue
                }
                if done.isEmpty, steps.isEmpty, answer == nil, answers.isEmpty { return .handOver(.tooHard, steps: steps, page: lastPage) }
                if answer == nil, answers.isEmpty, shown == 0, Chore.asks(task.text), !inbox.hasNews {
                    failures += 1
                    if failures >= limits.failures { return .handOver(.tooHard, steps: steps, page: lastPage) }
                    left = max(left, 1)
                    history.append("Problem: this was a question, and you haven't answered it yet. Find out, then use say")
                    continue
                }
                // "Queue up a song": it opened Music, and nothing is in the queue. It can't know that it is done before it has seen that app.
                if onlyWent, inbox.owed == nil, !inbox.hasNews, OpenRequest.parse(task.text) == nil, OpenRequest.visit(task.text) == nil {
                    isTidy = false
                    left = max(left, 1)
                    history.append("Problem: you only went to that app. Here it is now. Do in it what was asked, or say what is in the way")
                    continue
                }
                if inbox.owed == nil, !inbox.hasNews, let why = Self.isNoEnd(spoke, to: task.text, steps: steps, shown: shown, sentBack: sentBack) {
                    // Said twice, and nothing came of it. Then somebody else has to do it.
                    guard !sentBack else { return .handOver(.tooHard, steps: steps, page: lastPage) }
                    sentBack = true
                    if let answer {
                        if !EndOfJob.isPromise(answer) { heldBack = answer }
                        history.append("You wanted to say: \(answer). That wasn't said yet")
                    }
                    isTidy = false
                    left = max(left, 1)
                    history.append("Problem: " + why)
                    continue
                }
                if let owed = inbox.owed {
                    if !inbox.owesAStep, spoke.isEmpty ? TurnTaking.onlyHoldsBack(owed) : TurnTaking.answersDo(owed) {
                        inbox.paid()
                    } else if !askedAgain {
                        askedAgain = true
                        left = max(left, 1)
                        continue
                    } else if !spoke.isEmpty, !inbox.hasNews {
                        // It can't, and this is why.
                        return .ended(spoke, steps: steps)
                    } else if !inbox.hasNews {
                        return .handOver(.tooHard, steps: steps, page: lastPage)
                    }
                } else if noEffect != nil, spoke.isEmpty, !inbox.hasNews {
                    return .ended("I clicked it, but nothing changed.", steps: steps)
                }
                if let answer, !answers.contains(where: { $0.contains(answer) }) { answers.append(answer) }
                // Something said at the last moment is still part of it.
                guard inbox.close() else { continue }
                if isTidy, !ongoing, answers.isEmpty, !transfer, Chore.lastStep(task.text) == nil { kept?.learn(task.text, made, script: script) }
                return .worked(answer: answers.isEmpty ? nil : answers.joined(separator: " "), steps: steps)
            }
            if let answer { history.append("You wanted to say: \(answer). That wasn't said yet") }
            if let hiccup {
                isTidy = false
                failures += 1
                if !noted { history.append("Problem: \(hiccup)") }
            } else if didSomething {
                failures = 0
                sentBack = false
            } else {
                failures += 1
            }
            if failures >= limits.failures { return .handOver(.twoFailures, steps: steps, page: lastPage) }
        }
        return .handOver(.tooHard, steps: steps, page: lastPage)
    }

    private static let waitLimit = "I stopped waiting before I could confirm the result."

    /// No second model, timer task or detached action. Return the snapshot that
    /// triggered the wake-up, even if the change was brief.
    private func waitForChange(from seen: PageSnapshot, textChars: Int, remaining: Double, interactive: Bool) async throws -> PageSnapshot {
        await reads("Waiting for a change")
        let end = MonotonicClock.nowMs() + min(limits.recheckMs, remaining)
        var now = seen
        repeat {
            let began = MonotonicClock.nowMs()
            let delay = max(1, min(limits.pollMs, end - began))
            let signal = await hands.browser.pageChanged(since: now, waitMs: Int(delay.rounded(.up)))
            // Coalesce bursts. Older extensions and native apps keep polling.
            let sleep = (signal == nil ? delay : min(delay, 16)) - (MonotonicClock.nowMs() - began)
            if sleep > 0 { try await Task.sleep(for: .milliseconds(sleep)) }
            try Task.checkCancellation()
            if inbox.hasNews { break }
            now = try await hands.look(textChars: textChars, first: false)
            if !now.samePrompt(as: seen, ignoringClock: interactive) { break }
        } while !inbox.hasNews && MonotonicClock.nowMs() < end
        return now
    }

    /// The page once it no longer says that it is loading, or as far as it is by then.
    private func filled(_ page: PageSnapshot, textChars: Int) async -> PageSnapshot {
        var page = page
        let end = MonotonicClock.nowMs() + limits.fillsMs
        while page.busy, MonotonicClock.nowMs() < end, !Task.isCancelled, !inbox.hasNews {
            try? await Task.sleep(for: .milliseconds(100))
            guard let now = try? await hands.look(textChars: textChars, first: false) else { break }
            page = now
        }
        return page
    }

    /// Whether the page shows something else than when the model saw it. It waits longer while the page says that it is loading.
    private func hasMore(than seen: PageSnapshot, textChars: Int) async -> Bool {
        let start = MonotonicClock.nowMs()
        var loads = seen.busy
        while !Task.isCancelled, !inbox.hasNews, MonotonicClock.nowMs() - start < (loads ? limits.loadingMs : limits.emptyMs) {
            if let now = try? await hands.look(textChars: textChars, first: false) {
                loads = now.busy
                if !loads, !now.looksLike(seen) { return true }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    /// Why words can't be the end of this. Nil when they can.
    private static func isNoEnd(_ spoke: String, to request: String, steps: [String], shown: Int, sentBack: Bool) -> String? {
        if EndOfJob.isPromise(spoke) {
            return "you said what you are going to do, and nothing does it. Do it now, in steps. If it is done already, write only done. If it can't be done, say what is in the way"
        }
        if !sentBack, steps.isEmpty, shown == 0, !TurnTaking.isQuestion(spoke), EndOfJob.givesUp(spoke) {
            return "you gave up before you tried anything. If it can be looked up, write search \"...\" and read the results. If it is the person's own, go to the app or the tab that has it. "
                + "Only if you really tried and it can't be done, say what is in the way"
        }
        if !sentBack, steps.isEmpty, shown == 0, !spoke.isEmpty, !TurnTaking.isQuestion(spoke), TabTalk.shows(request) { return TabTalk.mustShow }
        if !sentBack, steps.isEmpty, shown == 0, !spoke.isEmpty, !TurnTaking.isQuestion(spoke), EndOfJob.wantsToSee(request) {
            return "the person wants to see it, and it isn't on the screen yet. Open the one you chose, or bring it into view with hover, and say your answer again. If there is nothing to show, only say it again"
        }
        return nil
    }

    /// For `Headway`: this page as it is, and what was done on it.
    private static func place(_ page: PageSnapshot, after step: String?) -> Int {
        var hasher = Hasher()
        hasher.combine(page.url)
        hasher.combine(page.title)
        hasher.combine(page.text)
        for element in page.elements { hasher.combine(element.name); hasher.combine(element.value) }
        hasher.combine(step)
        return hasher.finalize()
    }

    /// Steps that have to show something. Scrolling at the end of a page, say, changes nothing, and that is fine.
    private static func mustChange(_ action: PageAction) -> Bool {
        switch action {
        case .click, .type, .select, .back, .forward: return true
        case .press(let key): return key == "Enter"
        default: return false
        }
    }

    /// Scrolling on the way to the cart button is not adding it to the cart.
    private static func counts(_ action: PageAction, for owed: String?) -> Bool {
        switch action {
        case .scroll, .hover: return PageRisk.words(owed ?? "").contains { ["scroll", "down", "up", "top", "bottom", "further", "hover", "point"].contains($0) }
        default: return true
        }
    }

    /// What is shown on the island and told to the model. Never the typed text.
    static func label(_ action: PageAction, on page: PageSnapshot) -> String {
        func name(_ id: String) -> String {
            guard let element = page.element(id) else { return "that" }
            let name = pageWords(element.name, max: 40)
            return name.isEmpty ? "a \(element.role)" : "\u{201C}\(name)\u{201D}"
        }
        switch action {
        case .click(let id): return "Click \(name(id))"
        case .doubleClick(let id): return "Double click \(name(id))"
        case .rightClick(let id): return "Right click \(name(id))"
        case .drag(let id, let onto): return "Drag \(name(id)) to \(name(onto))"
        case .upload(let id, let file): return "Upload \u{201C}\(pageWords(file, max: 60))\u{201D} to \(name(id))"
        case .show(let id, _): return "Show \(name(id))"
        case .small(let step): return step.label
        case .inApp(let step): return step.label
        case .type(let id, _): return "Type in \(name(id))"
        case .select(let id, let option): return "Choose \u{201C}\(pageWords(option, max: 40))\u{201D} in \(name(id))"
        case .hover(let id): return "Point at \(name(id))"
        case .scroll(_, let dy): return dy > 0 ? "Scroll down" : dy < 0 ? "Scroll up" : "Scroll"
        case .press(let key): return "Press \(key)"
        case .open(let url): return "Open \(pageWords(PageRisk.site(URL(string: url)?.host?.lowercased() ?? "").full, max: 60))"
        case .search: return "Search the web"
        case .back: return "Go back"
        case .forward: return "Go forward"
        case .switchTab: return "Switch tab"
        case .closeTab: return "Close tab"
        case .closeTabs(let ids): return "Close \(ids.count) tabs"
        case .openTabs(let addresses): return "Open \(addresses.count) tabs"
        case .changeTabs(let ids, let change): return change.label(ids.count)
        case .reopenTabs: return "Bring back tabs"
        case .run: return "Run a script"
        case .say: return "Answer"
        case .done: return "Done"
        case .tooHard: return "Hand over"
        case .notForMe: return "Not for me"
        }
    }

    // MARK: Listening to the model

    private enum Heard: Sendable {
        case prepared(PageAction)
        case text(String), end, late, failed(ModelTrouble), news
    }

    private func listen(to model: any QuickModel, prompt: QuickPrompt) -> AsyncStream<Heard> {
        let firstLimit = model.firstWordLimitMs
        let silence = limits.silenceMs
        let timer = self.timer
        let inbox = self.inbox
        return AsyncStream { out in
            let hearing = inbox.onNews { out.yield(.news) }
            if inbox.hasNews { out.yield(.news) }
            let gotText = Flag(), lastWord = Moment()
            let reader = Task {
                do {
                    // The silence timer cannot stop a stream that never stops sending whitespace.
                    var bytes = 0
                    let started = MonotonicClock.nowMs()
                    for try await piece in model.reply(to: prompt) {
                        if Task.isCancelled { break }
                        guard !piece.isEmpty else { continue }
                        bytes += piece.utf8.count
                        if bytes > 128_000 {
                            out.yield(.failed(.unreadable))
                            out.finish()
                            return
                        }
                        // Keep spaces in scripts, but a stream of blanks must not reset either deadline.
                        if piece.utf8.contains(where: { $0 > 32 }) {
                            lastWord.now()
                            if gotText.raise() {
                                timer?.mark(.firstModelText)
                                timer?.took(.pageFirstTextMs, ms: MonotonicClock.nowMs() - started)
                            }
                            timer?.mark(.lastModelText)
                        }
                        out.yield(.text(piece))
                    }
                    out.yield(gotText.isUp ? .end : .failed(.unreadable))
                } catch {
                    out.yield(.failed(ModelTrouble.of(error)))
                }
                out.finish()
            }
            let clock = Task {
                try? await Task.sleep(nanoseconds: UInt64(firstLimit * 1_000_000))
                if Task.isCancelled { return }
                if !gotText.isUp { out.yield(.late); out.finish(); return }
                while !Task.isCancelled {
                    let left = silence - lastWord.agoMs
                    if left <= 0 { out.yield(.late); out.finish(); return }
                    try? await Task.sleep(nanoseconds: UInt64(max(left, 5) * 1_000_000))
                }
            }
            out.onTermination = { _ in
                inbox.quiet(hearing)
                reader.cancel()
                clock.cancel()
            }
        }
    }

    private final class Moment: @unchecked Sendable {
        private let lock = NSLock()
        private var at = MonotonicClock.nowMs()
        func now() { lock.withLock { at = MonotonicClock.nowMs() } }
        var agoMs: Double { lock.withLock { MonotonicClock.nowMs() - at } }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var up = false
        var isUp: Bool { lock.withLock { up } }
        /// True the first time only.
        func raise() -> Bool { lock.withLock { defer { up = true }; return !up } }
    }
}
