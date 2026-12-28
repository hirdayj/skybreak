import AppKit
import CloudglideCore
import CloudglideMacOS
import Foundation
import SkybreakBrowser
import SkybreakPage

/// The instant lane and the page lane, as `send` in AppViewModel.swift uses them.
extension CloudglideViewModel {
    enum PageOutcome {
        /// Finished, stopped or ended with a line for the owner.
        case over
        /// The deeper model goes on, and gets to know what was done and read.
        case deep(QuickPromptBuilder.HandOver)
    }

    func pageLane(_ look: WebPages.Look, model: (any QuickModel)?, rounds: Int? = nil, token: Int, timer: RequestTimer?) -> PageLane? {
        guard let page = look.pages else { return nil }
        var limits = PageLaneLimits()
        if let rounds { limits.rounds = rounds; limits.failures = 4 }
        return PageLane(
            browser: page, model: model, limits: limits, timer: timer, inbox: inbox ?? TaskInbox(), closed: web.closed, runner: web.runner, chores: web.chores, clipboard: web.clipboard, kept: web.kept, undo: web.undo,
            notes: { [weak self] names in await self?.notes(at: names) ?? [] },
            trouble: { [weak self] trouble, model in await self?.hadTrouble(trouble, model: model) },
            asksFirst: { [weak self] in await self?.asksBeforePageSteps ?? true },
            ask: { [weak self] pending in await self?.askAboutPage(pending, token: token) ?? false },
            show: { [weak self] label in await self?.showPageStep(label, token: token) },
            reads: { [weak self] label in await self?.showReading(label, token: token) })
    }

    /// The connected browser for the agent, with the same rules and the same Allow card. Nil without one.
    func agentBrowser(token: Int, timer: RequestTimer) async -> (any AgentBrowser)? {
        let look = await web.look()
        guard let page = look.pages else { return nil }
        return ScriptBrowser(BrowserHands(
            browser: page, said: ownWords, timer: timer, closed: web.closed, inbox: inbox, runner: web.runner, chores: web.chores, clipboard: web.clipboard, undo: web.undo,
            asksFirst: { [weak self] in await self?.asksBeforePageSteps ?? true },
            ask: { [weak self] pending in await self?.askAboutPage(pending, token: token) ?? false },
            show: { [weak self] label in await self?.showPageStep(label, token: token) },
            reads: { [weak self] label in await self?.showReading(label, token: token) }), apps: look.apps != nil)
    }

    private var asksBeforePageSteps: Bool { !actsWithoutAsking }

    private func showPageStep(_ label: String, token: Int) {
        guard token == generation else { return }
        state = .acting(label: label)
    }

    /// It only looks. The island says so, and the steps before it are done.
    private func showReading(_ label: String, token: Int) {
        guard token == generation, islandIsBusy else { return }
        state = .thinking(label: label)
    }

    /// The same Allow card the engine uses.
    private func askAboutPage(_ pending: PendingConfirmation, token: Int) async -> Bool {
        guard token == generation, !Task.isCancelled else { return false }
        pendingConfirmation = pending
        pendingConfirmationGeneration = token
        confirmationNeedsClarification = false
        state = .awaitingConfirmation(pending)
        if !live && !lastTurnWasVoice { openComposer() }
        let allowed = await web.approval.wait(for: pending.id)
        guard token == generation else { return false }
        pendingConfirmation = nil
        pendingConfirmationGeneration = nil
        // Also after a no: the question may be closed because the owner changed the task.
        state = .thinking(label: allowed ? "Checking the page" : "Understanding")
        return allowed
    }

    /// Exact commands. True when the request is over. False when it wasn't possible and nothing was done.
    func runInstant(_ text: String, _ look: WebPages.Look, token: Int, timer: RequestTimer) async -> Bool {
        func stopped() -> Bool { token != generation || Task.isCancelled }
        localExecutionActive = true
        defer { if token == generation { localExecutionActive = false } }
        if let answer = DayTime.answer(to: text) {
            await worked(text, steps: [], answer: answer, token: token, timer: timer)
            return true
        }
        // The volume, the battery, the lock. Only in the owner's own words.
        if let command = MacCommand.parse(text), MacCommand.parse(ownWords) == command {
            timer.mark(.actionSent)
            guard let (done, answer) = await MacSettings.perform(command, input: inputController) else { return stopped() }
            if stopped() { return true }
            timer.step()
            timer.mark(.changeSeen)
            await worked(text, steps: [done], answer: answer, token: token, timer: timer)
            return true
        }
        let open = OpenRequest.parse(text)
        if let open, open.place != nil, let over = await runOpen(open, look, text, token: token, timer: timer) { return over }
        // "Look up mugs on eBay", after a search there was seen once. Only with the owner's own words.
        if let results = web.results(for: text), ownWords == text || web.results(for: ownWords)?.address == results.address,
           let over = await openSite(results.address, in: nil, whole: true, text, token: token, timer: timer) {
            web.checkResults(results.address, of: results.query, on: results.front)
            return over
        }
        // "Look up running shoes" from another app is a search on the web. In the browser it uses the page's own search.
        func webSearch(_ words: String) -> String? { PageCommand.webQuery(words) ?? (look.page == nil ? PageCommand.lookUp(words) : nil) }
        if let query = webSearch(text), ownWords == text || webSearch(ownWords) == query,
           let over = await searchWeb(query, text, token: token, timer: timer) { return over }
        // What the last request changed goes back. When it changed nothing here, "undo" is the app's own.
        if UndoBook.isAsked(text), ownWords == text, let lane = pageLane(look, model: nil, token: token, timer: timer), let result = await lane.undoLast() {
            if stopped() { return true }
            _ = await finish(result, of: text, token: token, timer: timer)
            return true
        }
        let address = PageCommand.target(in: text)
        // An address the owner didn't say themselves goes through the page lane's rules, which ask.
        if let address, ownWords != text, PageCommand.target(in: ownWords) != address { return false }
        // "This tab" is the one the owner sees, so only with that browser in front.
        let tabs = TabCommand.parse(text).map { $0 != .closeThis || look.page != nil } ?? (PageCommand.parse(text)?.isTab == true)
        // "Click this": by its name when the browser knows what the pointer was on, or else with the pointer. Only in the owner's own words.
        var hand = HandCommand.parse(text)
        if hand != HandCommand.parse(ownWords) { hand = nil }
        var clicks = false, keys = false
        switch hand {
        case .clickHere?: clicks = true
        case .keys?: keys = true
        default: break
        }
        // "Click Next" in the window of an app is as exact as on a page.
        let inApp = look.page == nil && look.apps != nil && PageCommand.parse(text)?.isClick == true
        if tabs || inApp || (look.page != nil && !keys && (address != nil || clicks || PageCommand.parse(text) != nil)), let lane = pageLane(look, model: nil, token: token, timer: timer) {
            let result = await lane.runExact(text, said: ownWords, pointed: pointed)
            if stopped() { return true }
            if let result {
                _ = await finish(result, of: text, token: token, timer: timer) { [web] in
                    if address != nil { return await web.arrive() }
                    // A search or a click may have opened another page.
                    if !tabs { await look.page?.settle() }
                }
                if case .worked = result, let query = PageCommand.query(in: text), let page = look.page { web.learnSearch(query, on: look.context.address, page) }
                return true
            }
        }
        if let address, let url = URL(string: address) {
            let label = "Opening \(url.host ?? "the page")"
            state = .acting(label: label)
            timer.mark(.actionSent)
            guard (try? await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())) != nil else { return stopped() }
            if stopped() { return true }
            timer.step()
            timer.mark(.changeSeen)
            await worked(text, steps: [label], answer: nil, token: token, timer: timer) { [web] in await web.arrive() }
            return true
        }
        // "Go to Netflix" from another app: an app of that name, or else the site.
        if look.page == nil, open == nil, let visit = OpenRequest.visit(text), look.context.browserReachable {
            if let application = try? await InstalledApplicationIndex.shared.resolve(visit.name),
               application.url.deletingPathExtension().lastPathComponent.lowercased() == visit.name {
                return stopped() ? true : await launch(application, text, token: token, timer: timer)
            }
            if stopped() { return true }
            return await openByName(visit, in: nil, asking: true, text, token: token, timer: timer) ?? stopped()
        }
        // Done by its keys, right after this.
        if case .shortcut? = DesktopRequest.parse(text) { return false }
        if let hand, !hand.needsCare {
            knowPointed(await look.page?.newest)
            if stopped() { return true }
            state = .acting(label: hand.label)
            timer.mark(.actionSent)
            let known = pointed?.element.flatMap { $0.id == nil ? nil : "\($0.role) \($0.name)" }
            guard let done = try? await AccessibleDesktop.perform(hand, at: pointed, known: known, input: inputController) else { return stopped() }
            if stopped() { return true }
            timer.step()
            timer.mark(.changeSeen)
            await worked(text, steps: [done], answer: nil, token: token, timer: timer)
            return true
        }
        var meant = LocalIntent.parse(text)
        // A name with "YouTube" in it is a name like any other, when a browser is connected.
        if let open, open.newWindow, meant != nil { meant = .launch(open.name) }
        if let open, meant == nil || meant == .youtube(""), await web.connectedBrowser(named: nil) != nil { meant = .launch(open.name) }
        if stopped() { return true }
        switch meant {
        case .launch(let name)?:
            if let application = try? await InstalledApplicationIndex.shared.resolve(name) {
                return stopped() ? true : await launch(application, text, token: token, timer: timer)
            }
            if stopped() { return true }
            // No such app here. Then it is a website, or something on the page in front, which the page lane finds.
            guard let open else { return false }
            var asking = false
            // "The pricing", "the big one": more likely here than a site with that name.
            let here = look.page != nil && PageCommand.plainWords(text).contains { ["the", "one"].contains($0) }
            if !here, web.places.address(of: open.name) == nil { asking = await !isOnPage(open.name, look) }
            if stopped() { return true }
            if let over = await openByName(open, in: nil, asking: asking, text, token: token, timer: timer) { return over }
            if stopped() { return true }
            guard case .youtube? = LocalIntent.parse(text) else { return false }
        case .youtube?: break
        default: return false
        }
        guard let intent = LocalIntent.parse(text) else { return false }
        timer.mark(.actionSent)
        guard let reply = (try? await performLocal(intent, fromVoice: lastTurnWasVoice)) ?? nil else { return stopped() }
        if stopped() { return true }
        timer.step()
        timer.mark(.changeSeen)
        await worked(text, steps: [reply], answer: nil, token: token, timer: timer)
        return true
    }

    /// "Open Discord in my Chrome tab". Nil when that place can't be found, and nothing was done.
    private func runOpen(_ open: OpenRequest, _ look: WebPages.Look, _ text: String, token: Int, timer: RequestTimer) async -> Bool? {
        if open.place == .app || open.place == .webApp,
           let application = try? await InstalledApplicationIndex.shared.resolve(open.name, web: open.place == .webApp) {
            guard token == generation, !Task.isCancelled else { return true }
            return await launch(application, text, token: token, timer: timer)
        }
        guard token == generation, !Task.isCancelled else { return true }
        // "Open the pricing link in a new tab" is on this page.
        if open.newTab, web.places.address(of: open.name) == nil, look.page != nil, await isOnPage(open.name, look) { return token != generation || Task.isCancelled }
        if case .browser(let named?) = open.place { return await openByName(open, in: named, asking: true, text, token: token, timer: timer) }
        return await openByName(open, in: nil, asking: true, text, token: token, timer: timer)
    }

    /// "Open pricing" can be a link right here. Then the page lane finds it. When nothing here has that name, it is a site,
    /// and asking for its address is quicker than showing a model the whole page.
    private func isOnPage(_ name: String, _ look: WebPages.Look) async -> Bool {
        guard let page = look.page else { return false }
        guard let now = try? await page.read(textChars: 0) else { return true }
        let wanted = PageCommand.plainWords(name)
        return now.elements.contains { element in
            let has = Set(PageCommand.plainWords(element.name))
            return wanted.contains { $0.count > 2 && has.contains($0) }
        }
    }

    /// A site by what the owner calls it: the tab that is already open, then where they usually go, then what was learned before, then the quick model.
    private func openByName(_ open: OpenRequest, in named: String?, asking: Bool, _ text: String, token: Int, timer: RequestTimer) async -> Bool? {
        let known = web.places.address(of: open.name), browser = await web.connectedBrowser(named: named)
        // Asked together with the list of tabs, so nothing waits for it. The browser answers in a few milliseconds. Without an address the wait
        // can be a little longer, because the model would take seconds. Not for something that may be on the page in front.
        async let looked = known != nil || asking ? browser?.page.usualPlace(of: open.name, atMost: known == nil ? 0.4 : 0.15) : nil
        let list = open.newTab ? nil : try? await browser?.page.tabList()
        let there = list.flatMap { open.openTab(in: $0.open) }
        // An open tab that is more than a front page is the right one, whatever the history says.
        var usual: String?
        if there.map(OpenRequest.isFront) != false { usual = await looked }
        if let (page, pid) = browser, let tab = there, OpenRequest.isRight(tab, usual: usual) {
            guard token == generation, !Task.isCancelled else { return true }
            let label = "Showing \(URL(string: tab.url)?.host ?? open.name)"
            state = .acting(label: label)
            timer.mark(.actionSent)
            let sent = await tell(page, .switchTab(tab.id))
            if sent == .unsure { return await unsure(label, text, token: token, timer: timer) }
            if sent == .done {
                if pid > 0 { NSRunningApplication(processIdentifier: pid)?.activate() }
                guard token == generation, !Task.isCancelled else { return true }
                if web.places.address(of: open.name) == nil { web.places.learn(open.name, tab: tab.url) }
                timer.step()
                timer.mark(.changeSeen)
                await worked(text, steps: [label], answer: nil, token: token, timer: timer)
                return true
            }
        }
        guard token == generation, !Task.isCancelled else { return true }
        var address = usual ?? known
        if address == nil, asking {
            state = .thinking(label: "Finding \(open.name)")
            address = await web.places.find(open.name, with: web.quickModel())
        }
        guard token == generation, !Task.isCancelled else { return true }
        guard let address else { return nil }
        let over = await openSite(address, in: named, whole: open.newTab, window: open.newWindow, text, token: token, timer: timer)
        if over == true { web.places.learn(open.name, address) }
        return over
    }
    private static let nowhere = PageSnapshot(tabID: -1, docID: "", url: "", title: "", elements: [])

    private enum Sent { case done, not, unsure }
    private func tell(_ page: ExtensionPageBrowser, _ action: PageAction) async -> Sent {
        await tell { _ = try await page.perform(action, on: Self.nowhere) }
    }
    private func tell(_ act: () async throws -> Void) async -> Sent {
        do { try await act() } catch PageBrowserError.unsure { return .unsure } catch { return .not }
        return .done
    }
    /// No answer came, so it may have happened. Another way would do it a second time.
    private func unsure(_ label: String, _ text: String, token: Int, timer: RequestTimer) async -> Bool {
        guard token == generation, !Task.isCancelled else { return true }
        _ = await finish(.ended(PageLane.unsureLine(label), steps: []), of: text, token: token, timer: timer)
        return true
    }

    private func launch(_ application: InstalledApplicationIndex.Application, _ text: String, token: Int, timer: RequestTimer) async -> Bool {
        let app = application.url.deletingPathExtension().lastPathComponent
        let judged = SafetyPolicy().assess(action: DesktopAction(kind: .openApp, appName: app), targetApp: app, bundleID: application.bundleID)
        guard judged.tier != .forbidden else {
            web.record(timer.finish(.failed))
            fail("I don't open password apps.")
            return true
        }
        state = .acting(label: "Opening \(app)")
        timer.mark(.actionSent)
        var reply = "\(app) is active"
        do { _ = try await inputController.launchVerifiedApplication(application) } catch {
            guard token == generation, !Task.isCancelled else { return true }
            // Some apps take many seconds to show a window. That is opened, not failed.
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: application.bundleID).isEmpty else { return false }
            reply = "\(app) is opening"
        }
        guard token == generation, !Task.isCancelled else { return true }
        timer.step()
        timer.mark(.changeSeen)
        await worked(text, steps: [reply], answer: nil, token: token, timer: timer)
        return true
    }

    /// The tab that is already open, or a new one.
    /// Searches with the engine the owner chose in the browser. Nil without a connected one.
    private func searchWeb(_ query: String, _ text: String, token: Int, timer: RequestTimer) async -> Bool? {
        guard let (page, pid) = await web.connectedBrowser(named: nil) else { return nil }
        guard token == generation, !Task.isCancelled else { return true }
        let label = "Searching the web"
        state = .acting(label: label)
        timer.mark(.actionSent)
        let sent = await tell(page, .search(query))
        if sent == .unsure { return await unsure(label, text, token: token, timer: timer) }
        guard sent == .done else { return token == generation && !Task.isCancelled ? nil : true }
        if pid > 0 { NSRunningApplication(processIdentifier: pid)?.activate() }
        guard token == generation, !Task.isCancelled else { return true }
        timer.step()
        timer.mark(.changeSeen)
        await worked(text, steps: [label], answer: nil, token: token, timer: timer) { await page.settle() }
        return true
    }

    /// `whole`: this very address, in a tab of its own, or in a `window` of its own. Without it, an open tab of that site is enough.
    private func openSite(_ address: String, in named: String?, whole: Bool = false, window: Bool = false, _ text: String, token: Int, timer: RequestTimer) async -> Bool? {
        guard let url = URL(string: address) else { return nil }
        let label = "Opening \(url.host ?? "the page")"
        state = .acting(label: label)
        timer.mark(.actionSent)
        var opened = false
        if let (page, pid) = await web.connectedBrowser(named: named) {
            let tab = whole ? nil : OpenRequest.tab(for: address, in: (try? await page.tabList())?.open ?? [])
            guard token == generation, !Task.isCancelled else { return true }
            let sent = whole ? await tell { try await page.openFresh(address, window: window) } : await tell(page, tab.map { .switchTab($0.id) } ?? .open(url: address))
            if sent == .unsure { return await unsure(label, text, token: token, timer: timer) }
            opened = sent == .done
            if opened, pid > 0 { NSRunningApplication(processIdentifier: pid)?.activate() }
        }
        guard token == generation, !Task.isCancelled else { return true }
        if !opened {
            let config = NSWorkspace.OpenConfiguration()
            if let named {
                guard let browser = WebPages.browser(named: named) else {
                    web.record(timer.finish(.failed))
                    fail("I can't find \(named.prefix(1).uppercased() + named.dropFirst()) on this Mac.")
                    return true
                }
                opened = (try? await NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: config)) != nil
            } else {
                opened = (try? await NSWorkspace.shared.open(url, configuration: config)) != nil
            }
        }
        guard token == generation, !Task.isCancelled else { return true }
        guard opened else { return nil }
        timer.step()
        timer.mark(.changeSeen)
        await worked(text, steps: [label], answer: nil, token: token, timer: timer) { [web] in await web.arrive() }
        return true
    }

    /// One short request on the page in front, with the quick model. No screenshot.
    /// `model`: the deeper one, for a big job.
    func runPage(_ text: String, _ look: WebPages.Look, model: (any QuickModel)? = nil, done: [String] = [], unclear: Bool = false, token: Int, timer: RequestTimer) async -> PageOutcome {
        // The quick one may have been asked already, at the first pause.
        var quick = model
        if quick == nil, let own = web.quickModel() { quick = ModelWithEarlyAnswer(own, hearing.early) }
        guard let quick, let lane = pageLane(look, model: quick, rounds: model == nil ? nil : 30, token: token, timer: timer) else {
            return .deep(QuickPromptBuilder.HandOver())
        }
        state = .thinking(label: look.page == nil && look.apps != nil ? "Reading the window" : "Reading the page")
        readingPage = token
        defer { if readingPage == token { readingPage = nil } }
        let result = await lane.run(text, said: ownWords, talk: conversation, id: conversationID, done: done, unclear: unclear, pointed: pointed)
        guard token == generation, !Task.isCancelled else { return .over }
        if case .worked = result, let open = OpenRequest.parse(text), let address = await lane.opened() { web.places.learn(open.name, address) }
        return await finish(result, of: conversation.request(of: conversationID) ?? text, token: token, timer: timer)
    }

    private func finish(_ result: PageLaneResult, of text: String, token: Int, timer: RequestTimer, arrive: (() async -> Void)? = nil) async -> PageOutcome {
        switch result {
        case .worked(let answer, let steps):
            await worked(text, steps: steps, answer: answer, token: token, timer: timer, arrive: arrive)
        case .ended(let line, let steps):
            note(text, steps: steps)
            conversation.end(conversationID, .unfinished, steps: steps, reply: line)
            web.record(timer.finish(.failed))
            fail(line)
        case .refused(let steps):
            note(text, steps: steps)
            conversation.end(conversationID, .notAllowed, steps: steps)
            web.record(timer.finish(.asked))
            state = isListening ? .listening(partialTranscript: "") : .idle
        case .notForMe: await wasNotForMe(text, talk: conversationID, token: token, timer: timer)
        case .stopped: break
        case .handOver(let reason, let steps, let page):
            timer.route(Route(.deep, reason), model: selectedModel)
            for step in steps { appendActivity(role: "action", text: step) }
            var found = QuickPromptBuilder.handOver(steps: steps, page: page)
            found.reason = reason
            found.steps = steps
            return .deep(found)
        }
        return .over
    }

    /// Something that would make every task quicker. Said once, and after the task: in the middle of it nobody can do anything about it.
    func saysLater(_ line: String, opens: CloudglideTab) { later = later ?? (line, opens) }

    /// When it is quiet: nothing runs, waits or needs a look by itself.
    func saysNow() {
        guard later != nil else { return }
        let token = generation
        Task { [weak self] in
            // What the task found out comes first.
            try? await Task.sleep(for: .seconds(2))
            guard let self, token == generation, !working, upNext.isEmpty, ambientToast == nil, keptForLater == nil, !needsConsent, !isExpanded, let line = later else { return }
            later = nil
            showAmbientToast(line.words, opens: line.opens)
        }
    }

    private func note(_ request: String, steps: [String]) {
        scrolling.did(steps)
        appendActivity(role: "user", text: request)
        for step in steps { appendActivity(role: "action", text: step) }
    }

    /// Last on purpose: it starts the next waiting request.
    private func worked(_ request: String, steps: [String], answer: String?, token: Int, timer: RequestTimer, arrive: (() async -> Void)? = nil) async {
        note(request, steps: steps)
        conversation.end(conversationID, .done, steps: steps, reply: answer ?? "")
        web.record(timer.finish(.worked))
        localExecutionActive = false
        finishedWell()
        state = isListening ? .listening(partialTranscript: "") : .idle
        if answer?.isEmpty != false { showDone(steps.last) }
        if let answer, !answer.isEmpty {
            appendActivity(role: "assistant", text: answer)
            lastOverlayReply = answer
            dismissToast()
            onCursorChatBubble?(answer)
        }
        // What comes next is about the page that was just opened, so let it open.
        if let arrive, moreIsComing { await arrive() }
        await startNext(after: token)
    }
}
