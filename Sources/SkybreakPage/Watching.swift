import CloudglideCore
import Foundation

/// The app's side of a watch: one stretch after the other, with a look at the owner's words in between, and yes or no to
/// everything new it wants to click. See docs/watch.md.
extension BrowserHands {
    /// The address's site as the browser writes it, with its port.
    static func exactHost(_ url: String) -> String {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased() else { return "" }
        return host + (parts.port.map { ":\($0)" } ?? "")
    }

    /// The words between quotes in a script. The rest of it is the language's.
    static func quotes(in code: String) -> String {
        var out: [String] = [], open: Character?, piece = "", escaped = false
        for letter in code {
            if escaped { escaped = false; if open != nil { piece.append(letter) }; continue }
            if letter == "\\" { escaped = true; continue }
            if let quote = open {
                if letter == quote { out.append(piece); piece = ""; open = nil } else { piece.append(letter) }
            } else if letter == "\"" || letter == "'" || letter == "`" { open = letter }
        }
        return out.joined(separator: " ")
    }

    /// Nil when it may go on. Otherwise the script's answer, and `halt` is set.
    func stopped(by taken: Taken?) -> String? {
        switch taken {
        case nil: return nil
        case .stopped?: halt = .stopped
        case .newWords?: halt = .newWords
        default: halt = .notAllowed
        }
        return Self.stopAnswer
    }

    /// What kind of watch it is.
    struct Chain: Sendable {
        enum Kind: Sendable { case watch, collect, each }
        var kind = Kind.watch
        var times: Int?
        var seconds: Double?
        /// A long list comes in several parts, and a yes counts for all of them.
        var id: String?
        /// How many things there are, and the words in them. "Delete Fern" and "Delete Rose" are the same button.
        var count: Int?
        var words: Set<String> = []
        /// The call, as the script made it. So it can go on after a stop.
        var input = ""
    }

    /// Nil when this may be done. A yes counts for the same button on every row, and the question says so.
    private func allow(_ wish: WatchAnswer.Wish, on page: PageSnapshot, label: String, chain: Chain) async -> String? {
        var judged = risk.assess(wish, on: page, request: said)
        if judged.tier == .forbidden { return Self.problem(judged.reason) }
        if chain.kind == .collect, judged.tier == .consequential, wish.kind == "click", wish.submits != true, wish.form == nil, !PageRisk.isSaid(wish.name ?? "") {
            // "Continue" under a list goes to its next page.
            judged = SafetyAssessment(tier: .reversible, reason: "Turns the page.")
        }
        guard judged.tier == .consequential else { return nil }
        let own = PageRisk.words(wish.name ?? "").filter { !chain.words.contains($0) && Int($0) == nil }.joined(separator: " ")
        let same = [wish.kind, wish.key ?? "", wish.role ?? "", own.isEmpty ? wish.name ?? "" : own].joined(separator: "|")
        if agreed.contains(same) { return nil }
        if let no = await mayGoOn() { return stopped(by: no) }
        if await asks(judged, on: page, again: { risk.assess(wish, on: $0, request: said) }) {
            let row = wish.context.map { " It is the one at \u{201C}\(pageWords($0, max: 40))\u{201D}." } ?? ""
            let often = chain.count.map { $0 > 1 ? " Skybreak does this for \($0) things, one after the other." : row }
                ?? (chain.times == 1 ? row : " Skybreak does this again each time it comes up, until it's finished.")
            if let no = stopped(by: await question(label, judged.reason + often, site: page.place, judged: judged)) { return no }
        }
        // A yes to paying or signing is for one time.
        if !judged.pays, !judged.signs { agreed.insert(same) }
        await show(label)
        return nil
    }

    func watch(_ code: String, what: String, _ chain: Chain) async -> String {
        // Going on where it was stopped: in the same tab.
        let before = resume.flatMap { replay?.isEmpty == true && $0.input == chain.input ? $0 : nil }
        if let before { tab = before.tab }
        if replay != nil { replay = []; resume = nil }
        guard let page = try? await look(textChars: 0, first: true), !page.docID.isEmpty else {
            return Task.isCancelled ? Self.stopAnswer : Self.problem(before == nil ? "this page can't be watched" : "the tab it was in is gone")
        }
        let does = pageWords(what, max: 80), label = does.isEmpty ? (chain.kind == .collect ? "Collect the list" : "Watch the page") : does
        if chain.id == nil || chain.id != chainID { agreed = []; chainID = chain.id }
        if !agreed.contains("words"), carriesText(Self.quotes(in: code), to: page) {
            if let no = await mayGoOn() { return stopped(by: no) ?? Self.stopAnswer }
            if await asksFirst() {
                let many = chain.count.map { " It is done for \($0) things, one after the other." } ?? ""
                if let no = stopped(by: await question(label, "This puts words from another site into \(pageWords(page.host, max: 60)).\(many)", site: page.host)) { return no }
            }
            agreed.insert("words")
        }
        var stretch = WatchStretch(code: code, host: Self.exactHost(page.url), memory: before?.memory.map(Self.goingOn), sign: before?.sign, times: chain.times, forMs: limits.watchMs)
        var acted = before?.acted ?? 0, rows = before?.rows ?? [], size = rows.reduce(0) { $0 + $1.utf8.count }, progress: String?
        let long = chain.kind != .watch
        let start = MonotonicClock.nowMs(), most = long ? limits.choreSeconds : limits.mostWatchSeconds
        let until = start + min(max(chain.seconds ?? (long ? most : limits.watchSeconds), 0.1), most) * 1_000
        var quietSince = start, stuckSince: Double?
        /// What it can go on from.
        func keep() {
            chore?.part = ChoreMemory.Part(name: long ? (chain.kind == .collect ? "collect" : "each") : "watch", input: chain.input, memory: stretch.memory, sign: stretch.sign, acted: acted, rows: rows, tab: page.tabID)
            if let chore { chores.keep(chore, progress: progress ?? (acted > 0 ? "\(acted) steps" : nil)) }
        }
        func ended(_ answer: String, _ found: String? = nil) -> String {
            if let found { scriptSteps.append("\(label), \(found)") } else if long, let progress { scriptSteps.append("\(label), up to \(progress)") } else if acted > 0 { scriptSteps.append(acted == 1 ? label : "\(label), \(acted) times") }
            if !rows.isEmpty { chores.keep(rows: "[" + rows.map { $0.dropFirst().dropLast() }.joined(separator: ",") + "]", from: page.home) }
            return answer
        }
        await show(label)
        timer?.mark(.actionSent)
        while true {
            if Task.isCancelled { return ended(Self.stopAnswer) }
            if inbox?.hasNews == true { halt = .newWords; return ended(Self.stopAnswer) }
            let now = MonotonicClock.nowMs()
            if now >= until {
                // The time was up, as the script said.
                if chain.seconds != nil, !long { return ended(Self.answer(acted)) }
                return ended(Self.problem(long ? "it took too long and stopped at \(progress ?? "the start"). goOn() goes on from there"
                    : "it went on for \(Int(limits.watchSeconds)) seconds without giving back done. It did something \(acted) times"))
            }
            stretch.forMs = max(50, min(limits.watchMs, Int(until - now)))
            stretch.times = chain.times.map { max($0 - acted, 1) }
            stretch.slow = now - quietSince > 20_000
            let answer: WatchAnswer
            do {
                // The page may have gone on a little before the stop reached it. That has to be known, or it would be left out or done twice later.
                answer = try await Self.limited(Double(stretch.forMs) + 5_000, afterStop: 600) { [browser, stretch] in try await browser.watch(stretch, on: page) }
            } catch PageBrowserError.refused(let why) {
                return ended(Self.problem(why))
            } catch PageBrowserError.sensitiveSite {
                halt = .sensitive
                return ended(Self.stopAnswer)
            } catch PageBrowserError.unavailable where acted == 0 {
                return Self.problem("this page can't be watched")
            } catch {
                if Task.isCancelled { return ended(Self.stopAnswer) }
                halt = .unsure(label)
                return ended(Self.stopAnswer)
            }
            acted += answer.acted
            stretch.memory = answer.memory
            stretch.sign = answer.sign
            if let taken = answer.taken, taken.count > 2 {
                rows.append(taken)
                size += taken.utf8.count
            }
            if let now = answer.progress.map({ pageWords($0, max: 60) }), now != progress {
                progress = now
                if !Task.isCancelled { await show("\(label), \(now)") }
            }
            keep()
            if Task.isCancelled { return ended(Self.stopAnswer) }
            guard size < 60_000_000 else { return ended(Self.problem("the list got too long. It stopped at \(progress ?? "some point"), and kept() gives what it had")) }
            if answer.acted > 0 {
                timer?.step()
                timer?.mark(.changeSeen)
                quietSince = MonotonicClock.nowMs()
            }
            if answer.done == true {
                chore?.part = nil
                guard long else {
                    if let value = answer.value { remember(String(value.prefix(20_000)), from: page.home) }
                    return ended(Self.answer(answer.value.flatMap(Self.value) ?? NSNull()))
                }
                var found = answer.value.flatMap(Self.value) as? [String: Any] ?? [:]
                let count = (found["count"] as? NSNumber)?.intValue ?? 0
                if let said = found["note"] as? String {
                    let plain = pageWords(said, max: 300)
                    found["note"] = plain
                    note(plain + ".")
                }
                for list in rows { remember(String(list.prefix(1_000_000)), from: page.home) }
                return ended(Self.rowsAnswer(rows, found), chain.kind == .collect ? Pasteable.count(count) : Pasteable.count(count, "thing"))
            }
            if let wish = answer.ask {
                if let no = await allow(wish, on: page, label: label, chain: chain) { return ended(no) }
                stretch.allowed.append(wish.id)
                // One that is new on every row would only make the list longer.
                if stretch.allowed.count > 200 { stretch.allowed.removeFirst(100) }
                stuckSince = nil
                continue
            }
            if answer.enough == true { return ended(Self.answer(acted)) }
            if answer.moved == true { return ended(Self.problem("the page went on to another site, so it stopped there. It did something \(acted) times")) }
            if let error = answer.error { return ended(Self.problem(pageWords(error, max: 300))) }
            if answer.acted == 0, (answer.same ?? 0) > 0 || answer.trouble != nil {
                let since = stuckSince ?? now
                stuckSince = since
                if MonotonicClock.nowMs() - since >= (answer.trouble == nil ? limits.stuckMs * 0.4 : limits.stuckMs) {
                    return ended(Self.problem(answer.trouble.map { "it didn't work for \(Int(limits.stuckMs / 1_000)) seconds: \(pageWords($0, max: 200))" }
                        ?? "it wants to click the same thing again, but each thing is clicked only once. To click it again and again, give back {click: thing, again: true}. If that was the last click, {click: thing, done: true}. To wait, null"))
                }
            } else { stuckSince = nil }
        }
    }

    /// Time has passed since it was stopped, and the page may be another one.
    static func goingOn(_ memory: String) -> String {
        guard var known = value(memory) as? [String: Any] else { return memory }
        known["resumed"] = true
        guard let data = try? JSONSerialization.data(withJSONObject: known, options: [.sortedKeys]) else { return memory }
        return String(decoding: data, as: UTF8.self)
    }

    /// JSON as a script's own value.
    static func value(_ json: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]) }
}
