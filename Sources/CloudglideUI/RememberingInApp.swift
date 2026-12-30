import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import Combine
import Foundation
import SkybreakBrowser
import SkybreakPage

/// History, notes in the owner's own words, what was used today, and the report. The rules are in SkybreakPage: `JobBook`,
/// `PlaceNote` and `UseToday`.
@MainActor
final class RememberingState {
    let jobs: JobBook
    let freezes = FreezeReport()
    var use: UseToday
    var limit: Int?
    var keep: Set<AnyCancellable> = []
    /// What went wrong with a model, newest last. Only the kind, never words.
    var troubles: [(at: Date, trouble: ModelTrouble, model: String)] = []
    static let useKey = "useToday", limitKey = "useLimit"

    init(folder: URL = BrowserInstaller.applicationSupport.appendingPathComponent("Skybreak", isDirectory: true)) {
        jobs = JobBook(file: folder.appendingPathComponent("history.json"))
        use = UserDefaults.standard.data(forKey: Self.useKey).flatMap { try? JSONDecoder().decode(UseToday.self, from: $0) } ?? UseToday()
        limit = (UserDefaults.standard.object(forKey: Self.limitKey) as? Int).flatMap { $0 > 0 ? $0 : nil }
    }

    func note(_ trouble: ModelTrouble, model: String) { troubles = troubles.suffix(9) + [(Date(), trouble, model)] }
}

extension CloudglideViewModel {
    func startRemembering() {
        room.doAgain = { [weak self] job in
            guard let self else { return }
            guard !working else { return showAmbientToast("Something is still running. Stop it first.") }
            send(job.request)
        }
        room.forget = { [weak self] job in
            let request = job.request
            Task {
                await self?.remembering.jobs.forget(job.id)
                try? await self?.memoryStore.forgetHistory { pageWords($0, max: 400) == request }
                await self?.showJobs()
            }
        }
        room.forgetAll = { [weak self] in self?.forgetJobs() }
        room.notePlace = { PlaceNote.place(ofKey: $0.key).map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        room.setLimit = { [weak self] name in
            guard let self else { return }
            remembering.limit = UseToday.limit(named: name)
            UserDefaults.standard.set(remembering.limit ?? 0, forKey: RememberingState.limitKey)
            showUse()
        }
        room.copyReport = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                WebPages.copy(await self.report())
            }
        }
        showUse()
        Task { await showJobs() }
        if web.practice == nil { remembering.freezes.start() }
        // Not while the app is still coming up, and not over something else.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, web.practice == nil, !working, let line = web.chores.cutOff() else { return }
            showAmbientToast(line)
        }
    }

    func hadTrouble(_ trouble: ModelTrouble, model: String) {
        troubleNow = trouble
        remembering.note(trouble, model: model)
    }

    // MARK: History

    /// Every request ends in `conversation`, whichever lane did it. So this is the one place where it is written down.
    func keepEnded(since old: Conversation) {
        guard web.practice == nil else { return }
        let ended = conversation.ended(since: old)
        guard !ended.isEmpty else { return }
        Task {
            for job in ended { await remembering.jobs.add(job) }
            await showJobs()
        }
    }

    private func showJobs() async {
        room.jobs = await remembering.jobs.all().map { SettingsRoom.Job(id: $0.id, request: $0.request, steps: $0.steps, result: $0.result, at: $0.at) }
    }

    /// Everything about what was asked and done: the list, the talk on screen, the steps it learned, and what the agent was told of it.
    func forgetJobs() {
        activity = []
        if !working { conversation = Conversation() }
        web.kept.clear()
        web.chores.forget()
        dropKept()
        Task {
            await engine.forgetTalk()
            await web.undo.forget()
            await remembering.jobs.forgetAll()
            do { try await memoryStore.forgetHistory() } catch { showAmbientToast("I couldn't delete it: \(error.localizedDescription)", trouble: true) }
            await showJobs()
        }
    }

    // MARK: Notes

    /// "Remember that ...". Kept as it was said, by plain code. True when it was one.
    func remembers(_ text: String) async -> Bool {
        guard ownWords == text, let note = PlaceNote.parse(text) else { return false }
        let before = try? await memoryStore.listNotes(scope: .global).first { $0.key == note.key }?.content
        guard let saved = try? await memoryStore.upsertNote(scope: .global, key: note.key, content: note.text) else { return false }
        let what = note.place == nil ? "Remembered: " : "Remembered for \(room.notePlace?(saved) ?? ""): "
        showAmbientToast(what + note.text.prefix(120), undo: { [weak self] in self?.undoRemembering(saved, before: before ?? nil) })
        await refreshMemory()
        return true
    }

    /// What the owner wants kept in mind here. `names`: the site, the title, the app.
    func notes(at names: [String]) -> [String] {
        memories.filter { note in
            if case .task = note.scope { return false }
            return PlaceNote.counts(key: note.key, at: names)
        }.map { PlaceNote.place(ofKey: $0.key) != nil || $0.content.localizedCaseInsensitiveContains($0.key) || PlaceNote(text: $0.content).key == $0.key ? $0.content : "\($0.key): \($0.content)" }
            + [Spoken.answerLine(spokenLanguages)].compactMap { $0 }
    }

    // MARK: Daily limit

    func countUse(_ line: RequestTiming) {
        guard web.practice == nil else { return }
        remembering.use.count(line.lane)
        UserDefaults.standard.set(try? JSONEncoder().encode(remembering.use), forKey: RememberingState.useKey)
        showUse()
    }

    private func showUse() {
        remembering.use.turn()
        room.use = SettingsRoom.Use(line: remembering.use.line, limits: UseToday.choices, limit: UseToday.name(remembering.limit))
    }

    /// The owner's own limit for a day. Exact commands go on working, because they need no model.
    var isOverLimit: Bool {
        remembering.use.turn()
        return web.practice == nil && remembering.use.isOver(remembering.limit)
    }

    // MARK: Report

    /// For somebody who helps. No words that were said, no pages, no keys, no names of files.
    func report() async -> String {
        func on(_ on: Bool) -> String { on ? "on" : "off" }
        var out = [updates.versionLine, "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        out.append("Permissions: microphone \(permissions.microphone), screen recording \(on(permissions.screenRecording)), accessibility \(on(permissions.accessibility))")
        out.append("Agent: \(selectedProviderID), \(selectedModel). Fast model: \(web.quickModel()?.name ?? "none")")
        out.append("Working agents: " + (providerHealths.filter(\.available).map(\.providerID).joined(separator: ", ").nonEmptyLine ?? "none"))
        out.append("Browsers: " + (web.connected.joined(separator: ", ").nonEmptyLine ?? "none connected"))
        out.append("Asks first: \(on(!actsWithoutAsking)). Screen shared: \(on(sharing)). Use: \(remembering.use.line)")
        let lines = await web.log.all().suffix(12)
        if !lines.isEmpty {
            out.append("Last requests:")
            out += lines.map { line in
                let ms = RequestTiming.Mark.allCases.compactMap { mark in line.ms[mark.rawValue].map { "\(mark.rawValue) \(Int($0))" } }.joined(separator: ", ")
                return "  \(line.at.formatted(.iso8601)) \(line.lane.rawValue), \(line.reason.rawValue), \(line.model), \(line.steps) steps, \(line.outcome.rawValue)\(line.asked ? ", asked" : "") [\(ms)]\(line.breakdown)"
            }
        }
        if !remembering.troubles.isEmpty { out += ["Model trouble:"] + remembering.troubles.map { "  \($0.at.formatted(.iso8601)) \($0.model): \($0.trouble.rawValue)" } }
        if let start = CodexQuickModel.start { out.append("ChatGPT's program " + start) }
        if let said = CodexQuickModel.lastTrouble { out.append("ChatGPT's program said: " + said) }
        out.append(await Task.detached(priority: .utility) { CrashReport.newest() }.value ?? "No crash in the last two weeks")
        out.append(remembering.freezes.newest() ?? "It never stood still in the last two weeks")
        return out.joined(separator: "\n")
    }
}

private extension String { var nonEmptyLine: String? { isEmpty ? nil : self } }
