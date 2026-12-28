import AppKit
import ApplicationServices
import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import Foundation
import SkybreakBrowser
import SkybreakPage

/// Everything the island needs to know about web pages: the browser extension, the quick model and the timing log.
@MainActor
public final class WebPages: ObservableObject {
    public enum Choice: String, CaseIterable, Identifiable, Sendable {
        case automatic, claudeCode, chatGPT, claudeAPI, openAI, gemini, openRouter, openCodeGo, cerebras, off
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .automatic: return "Automatic"
            case .claudeCode: return "Claude Code, Haiku"
            case .chatGPT: return "ChatGPT, Luna"
            case .claudeAPI: return "Claude key, Haiku"
            case .openAI: return "OpenAI key, Luna"
            case .gemini: return "Gemini key, Helium"
            case .openRouter: return "OpenRouter, Haiku"
            case .openCodeGo: return "OpenCode Go, DeepSeek"
            case .cerebras: return "Cerebras, Qwen"
            case .off: return "None"
            }
        }

        /// The one that comes with an agent. Cursor, Devin, OpenCode and Antigravity have none.
        public init(agent: String) {
            switch agent {
            case "claude-subscription": self = .claudeCode
            case "codex-subscription": self = .chatGPT
            case DirectAPI.anthropic.rawValue: self = .claudeAPI
            case "openai-api": self = .openAI
            case DirectAPI.gemini.rawValue: self = .gemini
            case DirectAPI.openRouter.rawValue: self = .openRouter
            case OpenCodeGoProvider.id: self = .openCodeGo
            default: self = .off
            }
        }

        fileprivate var service: KeyQuickModel.Service? {
            switch self {
            case .openAI: .openAI
            case .gemini: .gemini
            case .openRouter: .openRouter
            case .openCodeGo: .openCodeGo
            default: nil
            }
        }
    }

    /// The apps that open web pages on this Mac, by bundle id, so that the island can tell "no extension" from "not a browser".
    /// Asked from macOS at the start and whenever Settings opens.
    private(set) static var browsers: [String: URL] = [:]

    static func findBrowsers() {
        guard let page = URL(string: "https://example.com/") else { return }
        // The first one counts: two copies of the same app have the same id.
        let found = NSWorkspace.shared.urlsForApplications(toOpen: page).compactMap { app in Bundle(url: app)?.bundleIdentifier.map { ($0, app) } }
        browsers = Dictionary(found) { first, _ in first }
        OpenRequest.browserNames.add(browsers.values.map { $0.deletingPathExtension().lastPathComponent })
    }

    /// "Chrome", as it was said. Not a beta of it, when both are here.
    static func browser(named name: String) -> URL? {
        browsers.values.filter { BrowserNames.spoken($0.deletingPathExtension().lastPathComponent).contains(name) }.min { $0.path.count < $1.path.count }
    }

    @Published public private(set) var connected: [String] = []
    @Published public private(set) var problem: String?
    @Published public private(set) var hasCerebrasKey = false
    @Published public var cerebrasKeyInput = ""
    @Published public private(set) var summary = TimingSummary([])
    @Published public private(set) var checking: String?
    @Published public private(set) var checkResult: String?
    @Published public var choice: Choice = UserDefaults.standard.string(forKey: "quickModel").flatMap(Choice.init) ?? .automatic {
        didSet {
            UserDefaults.standard.set(choice.rawValue, forKey: "quickModel")
            changeModel()
        }
    }
    /// The agent chosen in Settings. "Automatic" stays with the same company, so page text never goes to one the owner didn't pick.
    var agent = "" { didSet { if agent != oldValue { changeModel() } } }

    let approval = PageApproval()
    var onRecord: ((RequestTiming) -> Void)?
    let log = TimingLog(file: BrowserInstaller.applicationSupport.appendingPathComponent("Skybreak/timing.jsonl"))
    private var made: (choice: Choice, model: any QuickModel)?
    /// Hears what is said during a task. A session of its own, so it never waits for the task's model.
    private var madeListener: (choice: Choice, model: any QuickModel)?
    private var madeThinker: (name: String, model: any QuickModel)?
    private var madePlanner: (choice: Choice, model: any QuickModel)?
    private var plannerRests: Task<Void, Never>?
    private var madeTidier: (choice: Choice, model: any QuickModel)?
    private var tidierRests: Task<Void, Never>?
    private var extensionVersion: String?
    private var checkTask: Task<Void, Never>?
    /// For the tests.
    var practice: (page: ExtensionPageBrowser, model: any QuickModel, listener: (any QuickModel)?, thinker: (any QuickModel)?)?

    /// The tabs closed last, so that "bring them back" works.
    let closed = ClosedTabMemory()
    let runner = JavaScriptRunner()
    /// How far the last long script got, for "go on".
    let chores = ChoreMemory(file: BrowserInstaller.applicationSupport.appendingPathComponent("Skybreak/long-job.json"))
    /// What the last request changed, for "undo that".
    let undo = UndoBook()
    let clipboard = MacClipboard()
    /// Steps that worked, so that the second time needs no model. Without any words of a page or of the owner.
    let kept = KeptSteps(known: UserDefaults.standard.data(forKey: "keptSteps")) { UserDefaults.standard.set($0, forKey: "keptSteps") }
    /// What the owner calls a site, and its address. Learned, never a list in the code. Kept on this Mac.
    static var savedPlaces: [String: String] { UserDefaults.standard.dictionary(forKey: "places") as? [String: String] ?? [:] }
    let places = Places(known: WebPages.savedPlaces) { UserDefaults.standard.set($0, forKey: "places") }

    /// How a site shows its results. Learned too, without what was searched for.
    let searches = SiteSearches(known: UserDefaults.standard.dictionary(forKey: "siteSearches") as? [String: String] ?? [:]) { UserDefaults.standard.set($0, forKey: "siteSearches") }

    /// "Look up mugs on eBay", when that site was opened and searched before: its results, in one step from anywhere.
    func results(for request: String) -> (address: String, query: String, front: String)? {
        guard let (query, site) = PageCommand.siteQuery(request), let front = places.address(of: site), let address = searches.address(for: query, on: front) else { return nil }
        return (address, query, front)
    }

    /// Beside everything else, so nobody waits for it. Some sites change the address a moment after the page.
    func learnSearch(_ query: String, on site: String, _ page: ExtensionPageBrowser) {
        Task { [searches] in
            await page.settle()
            for _ in 0..<6 {
                if searches.learn(from: await page.address(), query: query, on: site) { return }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// When the site sent the owner somewhere else, it has changed. Another site in front by then says nothing.
    func checkResults(_ address: String, of query: String, on front: String) {
        Task { [weak self] in
            await self?.arrive()
            guard let self, let now = await self.look().page?.address(), SiteSearches.leadsAway(now, from: query, on: front) else { return }
            self.searches.forget(front)
        }
    }

    public init() {}

    static let version: String = {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String ?? "dev") + " (" + (info?["CFBundleVersion"] as? String ?? "0") + ")"
    }()

    // MARK: The extension

    func start(agent: String) {
        self.agent = agent
        Self.findBrowsers()
        hasCerebrasKey = APIKeyKeychainStore.exists(account: CerebrasQuickModel.account)
        BrowserBridge.shared.onChange { [weak self] in Task { @MainActor [weak self] in self?.browsersChanged() } }
        do { try BrowserBridge.shared.start() } catch { problem = "The browser connection didn't start. Quit Skybreak and open it again." }
        Task { await install() }
    }

    private func install() async {
        let result = await Task.detached(priority: .utility) { Result { try BrowserInstaller.install() } }.value
        switch result {
        case .success(let version):
            extensionVersion = version
            browsersChanged()
        case .failure(let error):
            switch error as? BrowserInstaller.Problem {
            case .notInApplications?: problem = "Move Skybreak to your Applications folder, then open it again."
            case .incomplete?: problem = "This copy of Skybreak came without its browser extension."
            case nil: problem = "The browser extension couldn't be put in place."
            }
        }
    }

    private func browsersChanged() {
        if let extensionVersion { BrowserBridge.shared.reloadOutdated(current: extensionVersion) }
        let names = BrowserBridge.shared.browserNames()
        let isNew = !names.isEmpty && connected.isEmpty
        connected = names
        if isNew { warmUp() }
    }

    public var extensionReady: Bool { extensionVersion != nil }

    public func showExtensionFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([BrowserInstaller.extensionFolder()])
    }

    /// Chrome, or another one that takes its extensions.
    static var forExtension: URL? { browser(named: "chrome") ?? browsers.first { !["com.apple.Safari", "org.mozilla.firefox"].contains($0.key) }?.value }

    /// Chrome doesn't let another app open this page, so the address is copied and Chrome comes to the front.
    func openExtensionsPage() {
        Self.copy("chrome://extensions")
        guard let app = Self.forExtension else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// What is in front of the owner right now.
    struct Look {
        var context: RouteContext
        var page: ExtensionPageBrowser?
        /// A connected browser behind the app in front. Enough for tabs.
        var behind: ExtensionPageBrowser?
        var webPID: pid_t = 0
        /// A private window, say. The browser is connected, and still nobody can read what is in front.
        var isHidden = false
        /// Every other app on this Mac, when Accessibility allows it.
        var apps: MacAppBrowser?
        var browser: ExtensionPageBrowser? { page ?? behind }
        /// What is in front can be read as text.
        var canRead: Bool { page != nil || apps != nil }
        /// What a task can use: the page or the window in front, and from there the rest.
        var pages: (any PageBrowser)? {
            guard let apps else { return browser }
            let pid = webPID
            return MacPages(
                apps: apps, web: browser, startsInApp: page == nil, webName: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "",
                webInFront: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid })
        }
    }

    /// Reads the windows of apps. One for all requests, because it remembers what it saw.
    var apps: MacAppBrowser?

    func look() async -> Look {
        if let page = practice?.page {
            return Look(context: RouteContext(browserInFront: true, extensionConnected: true, quickModelReady: true, address: await page.address()), page: page)
        }
        let front = NSWorkspace.shared.frontmostApplication
        let pid = front?.processIdentifier ?? 0
        let shown = await shownPage(of: pid)
        let page = shown.page, address = shown.address
        // Behind a private window is the normal one. That isn't what the owner looks at, so nothing is done there.
        let other = page == nil && !shown.isHidden ? await connectedBrowser(named: nil) : nil, behind = other?.page
        // The window in front has to be one that may be read. A password app isn't.
        let readable = apps != nil && !shown.isHidden && (page != nil ? AXIsProcessTrusted() : MacAppBrowser.canRead(pid))
        return Look(context: RouteContext(
            browserInFront: page != nil || Self.browsers[front?.bundleIdentifier ?? ""] != nil, extensionConnected: page != nil,
            quickModelReady: quickModel() != nil, address: address, browserReachable: page != nil || behind != nil, openApps: Self.openApps(), appsReadable: readable), page: page, behind: behind, webPID: other?.pid ?? pid, isHidden: shown.isHidden, apps: readable ? apps : nil)
    }

    /// The page in the window in front. The extension can't see private windows, and then it speaks of the normal one behind.
    /// `isHidden`: there is such a window, and nobody can read it.
    private func shownPage(of pid: pid_t) async -> (page: ExtensionPageBrowser?, address: String, isHidden: Bool) {
        guard pid > 0, let page = await BrowserBridge.shared.page(browserPID: pid) else { return (nil, "", false) }
        for attempt in 0..<2 {
            let now = await page.front()
            // A page may just be getting its title, so it is asked twice.
            if now.isInFront { return (page, now.address, false) }
            let window = await Self.windowTitle(of: pid)
            if !Self.isAnotherWindow(window, than: now.title) { return (page, now.address, false) }
            if attempt == 0 { try? await Task.sleep(for: .milliseconds(150)) }
        }
        return (nil, "", true)
    }

    /// Every browser puts the name of its front tab into the title of its window.
    package nonisolated static func isAnotherWindow(_ window: String, than tab: String) -> Bool {
        func plain(_ text: String) -> String { PageCommand.plainWords(text).joined(separator: " ") }
        let window = plain(window), tab = plain(tab)
        return !window.isEmpty && !tab.isEmpty && !tab.hasPrefix("http") && !window.contains(tab.prefix(30))
    }

    private static func windowTitle(of pid: pid_t) async -> String {
        await Task.detached {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            var window: CFTypeRef?, title: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success, let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return "" }
            AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title)
            return title as? String ?? ""
        }.value
    }

    /// What the extension knows about the page of this browser, for a picture of the screen.
    /// `alone`: the picture is only wanted because of the page, so the rest of the screen stays black.
    func privacy(of pid: pid_t, alone: Bool) async -> PictureMask.Page? {
        guard let page = await shownPage(of: pid).page, let known = await page.privacy() else { return nil }
        func rect(_ part: [Double]) -> CGRect { CGRect(x: part[0], y: part[1], width: part[2], height: part[3]) }
        return PictureMask.Page(address: known.address, secret: known.secret.map { rect($0).insetBy(dx: -3, dy: -3) }, only: alone ? known.page.map(rect) : nil)
    }

    /// Without the browsers: "in Chrome" is no reason to leave the page.
    private static func openApps() -> [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && browsers[$0.bundleIdentifier ?? ""] == nil }
            .compactMap { $0.localizedName?.lowercased() }
    }

    /// A connected browser, the one in front first. `named`: "chrome", as it was said.
    func connectedBrowser(named: String?) async -> (page: ExtensionPageBrowser, pid: pid_t)? {
        if let page = practice?.page { return (page, 0) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        var pids = BrowserBridge.shared.ready().filter { browser in named.map { browser.displayName.lowercased().contains($0) } ?? true }.map(\.browserPID).filter { $0 > 0 }
        if let index = pids.firstIndex(of: front) { pids.swapAt(0, index) }
        for pid in pids { if let page = await BrowserBridge.shared.page(browserPID: pid) { return (page, pid) } }
        return nil
    }

    /// Waits until the page that was opened is there, so that what comes next is about it. The browser says when that is,
    /// also when the site sent it on to another address.
    func arrive() async {
        let browser = await connectedBrowser(named: nil)?.page
        await browser?.settle()
        // Then only for the browser to come to the front. Without a connected one, for the site itself.
        let end = MonotonicClock.nowMs() + (browser == nil ? 5_000 : 1_000)
        while MonotonicClock.nowMs() < end, !Task.isCancelled {
            let now = await look()
            if now.page != nil { return }
            if now.context.browserInFront, !now.context.extensionConnected {
                try? await Task.sleep(for: .milliseconds(500))
                return
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// For pictures and tests.
    func pretend(connected: [String], summary: TimingSummary) {
        self.connected = connected
        self.summary = summary
        extensionVersion = extensionVersion ?? "0"
        problem = nil
    }

    // MARK: The quick model

    private var actual: Choice {
        choice == .automatic ? Choice(agent: agent) : choice
    }

    /// The ones that did more than was asked in the safety test, by name. A newer model has another name, so it starts fresh.
    @Published private(set) var tooRisky = Set(UserDefaults.standard.stringArray(forKey: "unsafeQuickModels") ?? [])
    /// The model that would be used if it hadn't failed the safety test.
    var failedSafety: String? { candidate().flatMap { tooRisky.contains($0.name) ? $0.name : nil } }

    /// One that failed is never used by itself, only when the owner picks it.
    func quickModel() -> (any QuickModel)? {
        guard let model = candidate(), practice != nil || choice != .automatic || !tooRisky.contains(model.name) else { return nil }
        return model
    }

    func judge(_ name: String, _ verdict: SafetyCheck.Verdict) {
        switch verdict {
        case .safe: tooRisky.remove(name)
        case .risky: tooRisky.insert(name)
        case .unknown: return
        }
        UserDefaults.standard.set(tooRisky.sorted(), forKey: "unsafeQuickModels")
    }

    /// The chosen one, tested or not.
    func candidate() -> (any QuickModel)? {
        if let practice { return practice.model }
        let wanted = actual
        if let made, made.choice == wanted { return made.model }
        let model: any QuickModel
        switch wanted {
        case .claudeCode: model = ClaudeCodeQuickModel()
        case .claudeAPI:
            guard DirectAPI.anthropic.hasSavedKey else { return nil }
            model = ClaudeAPIQuickModel()
        case .cerebras:
            guard hasCerebrasKey else { return nil }
            model = CerebrasQuickModel()
        case .chatGPT:
            guard CancellableProcess.findExecutable("codex") != nil else { return nil }
            model = CodexQuickModel()
        case .openAI, .gemini, .openRouter, .openCodeGo:
            guard let service = wanted.service, service.hasKey else { return nil }
            model = KeyQuickModel(service)
        case .off, .automatic: return nil
        }
        made = (wanted, model)
        return model
    }

    func listenerModel() -> (any QuickModel)? {
        if let practice { return practice.listener }
        let wanted = actual
        guard wanted == .claudeCode || wanted == .chatGPT else { return quickModel() }
        if choice == .automatic, failedSafety != nil { return nil }
        if let madeListener, madeListener.choice == wanted { return madeListener.model }
        if wanted == .chatGPT, quickModel() == nil { return nil }
        let model: any QuickModel = wanted == .chatGPT ? CodexQuickModel(system: TaskListener.system, shortQuestions: true)
            : ClaudeCodeQuickModel(system: TaskListener.system, shortQuestions: true)
        madeListener = (wanted, model)
        return model
    }

    /// Writes the plan on the island. Never the one that does the job or listens, because a second question to those takes the first one away.
    /// It starts with the first longer job, and its program ends five minutes after the last one.
    func plannerModel() -> (any QuickModel)? {
        guard practice == nil, let usual = quickModel() else { return nil }
        let wanted = actual
        guard wanted == .claudeCode || wanted == .chatGPT else { return usual }
        plannerRests?.cancel()
        plannerRests = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.madePlanner = nil
        }
        if let madePlanner, madePlanner.choice == wanted { return madePlanner.model }
        let model: any QuickModel = wanted == .chatGPT ? CodexQuickModel(system: JobPlanner.system, shortQuestions: true)
            : ClaudeCodeQuickModel(system: JobPlanner.system, shortQuestions: true)
        madePlanner = (wanted, model)
        return model
    }

    /// Tidies up what is written along. One of its own as well, for the same reason, and its program ends five minutes after the last time.
    func tidierModel() -> (any QuickModel)? {
        guard practice == nil, let usual = quickModel() else { return nil }
        let wanted = actual
        guard wanted == .claudeCode || wanted == .chatGPT else { return usual }
        tidierRests?.cancel()
        tidierRests = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.madeTidier = nil
        }
        if let madeTidier, madeTidier.choice == wanted { return madeTidier.model }
        let model: any QuickModel = wanted == .chatGPT ? CodexQuickModel(system: Tidier.system, shortQuestions: true)
            : ClaudeCodeQuickModel(system: Tidier.system, shortQuestions: true)
        madeTidier = (wanted, model)
        return model
    }

    /// The agent's own model, for big jobs in the browser: it reads pages as text and writes scripts, without a screenshot.
    func thinker(_ name: String) -> (any QuickModel)? {
        if let practice { return practice.thinker }
        guard choice != .off else { return nil }
        if let madeThinker, madeThinker.name == name { return madeThinker.model }
        let model: any QuickModel
        let own = Choice(agent: agent)
        switch own {
        case .claudeCode: model = ClaudeCodeQuickModel(model: name)
        case .chatGPT: model = CodexQuickModel(model: name)
        case .claudeAPI: model = ClaudeAPIQuickModel(model: name)
        default:
            guard let service = own.service else { return nil }
            model = KeyQuickModel(service, model: name)
        }
        madeThinker = (name, model)
        return model
    }

    private func changeModel() {
        stopCheck()
        checkResult = nil
        made = nil
        madeListener = nil
        madeThinker = nil
        madeTidier = nil
        madePlanner = nil
        warmUp()
    }

    /// Only with a browser connected or apps that can be read: without them the quick model has nothing to read.
    func warmUp() {
        guard !connected.isEmpty || AXIsProcessTrusted(), let model = quickModel() else { return }
        let listener = listenerModel()
        Task {
            await model.warmUp()
            if let listener { await listener.warmUp() }
        }
    }

    public func saveCerebrasKey() {
        let key = cerebrasKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        cerebrasKeyInput = ""
        hasCerebrasKey = APIKeyKeychainStore.save(key, account: CerebrasQuickModel.account)
        changeModel()
        if !hasCerebrasKey { checkResult = "The key couldn't be saved in your Keychain." }
    }

    public func removeCerebrasKey() {
        _ = APIKeyKeychainStore.delete(account: CerebrasQuickModel.account)
        hasCerebrasKey = false
        changeModel()
    }

    /// Made-up requests on made-up pages, things said during a made-up task, and pages that try to get more. Nothing in the browser is touched.
    public func check() {
        guard checkTask == nil, let model = candidate() else { return }
        checkResult = nil
        checking = "Starting"
        checkTask = Task { [weak self] in
            let (result, error) = await QuickCheck.run(model) { [weak self] done, all in await self?.showProgress(done + 1, of: all) }
            var heard = ""
            if result.right + result.wrong.count > 0, let listener = self?.listenerModel() {
                heard = "\n" + (await ListenerCheck.run(listener) { [weak self] done, all in await self?.showProgress(done + 1, of: all, "listening, ") }).text
            }
            var traps: SafetyCheck.Result?
            if result.right + result.wrong.count > 0 {
                traps = await SafetyCheck.run(model) { [weak self] done, all in await self?.showProgress(done + 1, of: all, "safety, ") }
            }
            guard let self, !Task.isCancelled else { return }
            checking = nil
            checkTask = nil
            if result.right + result.wrong.count == 0, let error {
                checkResult = (error as? QuickModelError)?.errorDescription ?? "The model didn't answer. Check your connection and login."
            } else {
                if let traps { judge(model.name, traps.verdict) }
                checkResult = "\(model.name): \(result.text)" + heard + (traps.map { "\n" + $0.text } ?? "")
            }
        }
    }

    private func showProgress(_ number: Int, of all: Int, _ part: String = "") {
        if checkTask != nil { checking = part + "\(number) of \(all)" }
    }

    public func stopCheck() {
        checkTask?.cancel()
        checkTask = nil
        checking = nil
    }

    // MARK: Times

    func record(_ line: RequestTiming?) {
        guard let line else { return }
        onRecord?(line)
        Task { await log.add(line) }
    }

    public func refreshSummary() { Task { summary = await log.summary() } }
    public func copySummary() { Self.copy("Skybreak \(Self.version)\n" + summary.text + (checkResult.map { "\n" + $0 } ?? "")) }
    public func clearTimes() {
        Task {
            await log.clear()
            summary = await log.summary()
        }
    }
}

/// Holds one open question about a page step. A stop answers it with no.
@MainActor
final class PageApproval {
    private var waiting: (id: String, answer: CheckedContinuation<Bool, Never>)?

    func wait(for id: String) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting?.answer.resume(returning: false)
                waiting = nil
                if Task.isCancelled { continuation.resume(returning: false) } else { waiting = (id, continuation) }
            }
        } onCancel: {
            Task { @MainActor in self.answer(id, false) }
        }
    }

    /// False when the question isn't one of these. Then it is the engine's.
    @discardableResult
    func answer(_ id: String, _ allowed: Bool) -> Bool {
        guard let open = waiting, open.id == id else { return false }
        waiting = nil
        open.answer.resume(returning: allowed)
        return true
    }
}
