import AppKit
import CloudglideCore
import SkybreakPage

/// What the island remembers while it is on screen: the running request, its plan and steps, and the last answer.
@MainActor final class IslandState: ObservableObject {
    @Published private(set) var steps: [String] = []
    /// The running request in a few words, and what the agent says it is made of.
    @Published private(set) var title = ""
    @Published private(set) var plan: JobPlan?
    /// Asked for on top of it, while there is no plan that could say so.
    @Published private(set) var extras: [String] = []
    /// The owner just changed it, so what is new on the card lights up. Not what the agent words differently by itself.
    @Published private(set) var corrected = false
    private var correction: Task<Void, Never>?
    /// All of it as it is now, for whoever writes the plan (`PlanKeeper`).
    private(set) var request = ""
    /// The request changed in the middle.
    var onChange: @MainActor () -> Void = {}
    /// Counts the requests, so that nothing of one is taken for the next.
    private(set) var job = 0
    @Published private(set) var answer: String?
    /// Short answers to the question on the island, to click on.
    @Published private(set) var choices: [String] = []
    private var nextChoices: [String] = []
    private var answerJob = 0
    /// The last one that worked and was more than one thing.
    @Published private(set) var ended: (job: Int, title: String, steps: Int)?
    private var last: (job: Int, title: String, steps: Int)?
    /// One that is too long for the island. It stays until it is closed. `LongAnswerWindow` shows it.
    @Published private(set) var long: String?
    /// The owner is reading it right now, so Esc means that window.
    var longIsInFront: @MainActor () -> Bool = { false }
    /// When it started what it is doing now.
    @Published private(set) var since = Date()
    private var saidAt = Date.distantPast
    private var answerTimeout: Task<Void, Never>?
    /// Something was asked for after it, so the next answer takes its place.
    private var isOver = false
    /// It still works after the answer. Not in its first moment: then that is only the end of what the answer came from.
    var wentOn: Bool { since > saidAt || settled }
    @Published private var settled = false
    private var settling: Task<Void, Never>?
    /// The request takes long enough to say more about it: the island opens, with what was asked for on top and what it does below.
    @Published private(set) var takesLong = false
    /// It has been at this very thing for a while.
    @Published private(set) var stays = false
    private var waits: Task<Void, Never>?, sticks: Task<Void, Never>?

    /// The last thing it did, also after the steps are gone.
    private(set) var lastDone: String?

    func begin() {
        if let done = steps.last {
            lastDone = done
            last = total
            steps = []
        }
        if plan != nil { plan = nil }
        if !extras.isEmpty { extras = [] }
        waits?.cancel()
        waits = nil
        sticks?.cancel()
        sticks = nil
        if takesLong { takesLong = false }
        if stays { stays = false }
    }

    /// Starts to count. Nothing waits for it: whatever is done sooner stays one short line.
    private func works() {
        if stays { stays = false }
        sticks?.cancel()
        sticks = Self.wait { [weak self] in self?.stays = true }
        if waits == nil, !takesLong { waits = Self.wait { [weak self] in self?.takesLong = true } }
    }
    private static func wait(_ then: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: .seconds(Doing.after)) } catch { return }
            then()
        }
    }

    private var total: (job: Int, title: String, steps: Int) { (job, plan.map { $0.title.isEmpty ? title : $0.title } ?? title, max(plan?.steps.count ?? 0, steps.count)) }

    /// A new request.
    func asks(_ request: String) {
        begin()
        // Nothing of the last request may stand for this one.
        lastDone = nil
        since = Date()
        job += 1
        last = nil
        nextChoices = []
        correction?.cancel()
        corrected = false
        title = Self.short(request)
        self.request = Conversation.withoutGoingOn(request)
    }
    static func short(_ request: String) -> String { JobPlan.tidy(Conversation.withoutGoingOn(request), 160) }

    /// The owner corrected it. The words show at once, the plan follows.
    func changed(to request: String) {
        corrects()
        title = Self.short(request)
        self.request = Conversation.withoutGoingOn(request)
        if let old = plan, let new = JobPlan(title: title, steps: old.steps, now: old.now) { plan = new }
        onChange()
    }

    /// The owner wants something on top of it.
    func added(_ more: String) {
        let more = JobPlan.tidy(more, 60)
        guard !more.isEmpty else { return }
        corrects()
        if plan != nil { plan?.add(more) } else { extras.append(more) }
        request += ". Also: " + more
        onChange()
    }

    /// Until the plan is written again. That can take a while.
    func corrects(for seconds: Double = 30) {
        corrected = true
        correction?.cancel()
        correction = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.corrected = false
        }
    }

    func heard(_ news: CardNews) {
        switch news {
        case .plan(let new):
            plan = plan?.replaced(by: new) ?? new
            if !extras.isEmpty { extras = [] }
            // Said and seen. From here on it is the agent's own wording again.
            if corrected { corrects(for: 1) }
        case .at(let part): plan?.reach(part)
        case .choices(let words): nextChoices = words
        }
    }

    /// It worked. What it was stays under the answer.
    func finishedWell() {
        let made = steps.isEmpty ? last : total
        last = nil
        guard let made, made.job == job, made.steps >= 2 else { return }
        ended = made
    }
    /// The line under an answer: what it came from. Not under a question, because then it isn't done.
    var answerIsFrom: String? {
        guard let ended, ended.job == answerJob, let answer, !TurnTaking.isQuestion(answer) else { return nil }
        return "\(ended.title), \(ended.steps) steps"
    }
    /// The same without an answer.
    var justEnded: (title: String, steps: Int)? { ended.flatMap { $0.job == job ? ($0.title, $0.steps) : nil } }

    /// The last click on the S, and whether it listened then.
    var clicked: (at: Double, listened: Bool)?

    /// How it works inside is no news. The request stays until there is something real to say.
    static func isFiller(_ label: String) -> Bool {
        ["", "Understanding", "Thinking", "Looking closer", "Working", "Observing", "Checking", "Checking the page", "Reading the page", "Reading the window", tryingAgain].contains(label)
    }
    static let tryingAgain = "Trying again"

    /// It didn't work, so it isn't one of the things that are done.
    func lastStepFailed() { if !steps.isEmpty { steps.removeLast() } }

    func saw(_ state: AssistantState) {
        switch state {
        case .thinking, .acting, .verifying:
            since = Date()
            if steps.isEmpty { lastDone = nil }
            works()
        default: break
        }
        switch state {
        case .acting(let label):
            if !Self.isFiller(label), steps.last != label { steps.append(label) }
        case .thinking, .verifying, .awaitingConfirmation: break
        default: begin()
        }
    }

    /// A question stays longer than it takes to read, because it wants an answer.
    static let questionStays = 120.0

    /// Shows it until it has been read. One that hasn't been read yet stays above it. False when it is too long.
    func say(_ text: String) -> Bool {
        var text = AnswerText.short(text)
        guard !text.isEmpty else { return true }
        if let last = answer, last != text, !isOver, Date().timeIntervalSince(saidAt) < SpatialInk.readingDuration(for: last) * 0.7,
           !AnswerText.isLong(last + "\n" + text) { text = last + "\n" + text }
        guard !AnswerText.isLong(text) else { dismissAnswer(); return false }
        // Two answers in one: the choices are for the last one, and only when it is still that question.
        choices = nextChoices
        nextChoices = []
        answerJob = job
        answer = text
        saidAt = Date()
        isOver = false
        settling?.cancel()
        settled = false
        settling = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            self?.settled = true
        }
        let reads = SpatialInk.readingDuration(for: text)
        goes(after: TurnTaking.isQuestion(text) ? max(reads, Self.questionStays) : reads)
        return true
    }

    private func goes(after seconds: Double) {
        answerTimeout?.cancel()
        answerTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.dismissAnswer()
        }
    }

    /// Something new was asked for. A question that got its answer goes in a moment, anything else once it is read.
    func goOn(answered: Bool) {
        guard let answer else { return }
        isOver = true
        let left = SpatialInk.readingDuration(for: answer) - Date().timeIntervalSince(saidAt)
        goes(after: answered ? Self.moment : max(Self.moment, left))
    }
    static let moment = 2.5

    func keep(_ text: String) {
        dismissAnswer()
        long = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func closeLong() { if long != nil { long = nil } }

    func dismissAnswer() {
        answerTimeout?.cancel()
        answerTimeout = nil
        if answer != nil { answer = nil }
        if !choices.isEmpty { choices = [] }
    }
}

/// One line of the card.
struct CardRow: Equatable, Identifiable {
    enum Mark { case done, now, next, waits, more }
    /// Its place in the job, so that a line stays itself while the others move.
    let id: Int
    let text: String
    let mark: Mark
}

/// What the island shows and how big it is. The island and the layer behind it both read this, so they always agree.
/// Small things are a bar with the S in it. Everything else is one card, always as wide, with the S, the title and the lines in the same places.
struct IslandShape {
    enum Kind { case rest, hover, listening, working, asking, missing, answer, typing }

    let kind: Kind
    let width: CGFloat
    let height: CGFloat
    /// The parts of the job, and below a line what waits for its turn.
    var rows: [CardRow] = []
    var waits: [CardRow] = []
    /// Below an answer: what it is doing meanwhile.
    var under: UnderAnswer?

    static let bar: CGFloat = 44
    static let working: CGFloat = 264
    static let row: CGFloat = 28
    static let card: CGFloat = 414
    /// Where the words begin, and how far down the first line under the title is.
    static let indent: CGFloat = 60
    static let head: CGFloat = 54
    static let foot: CGFloat = 14
    /// From the last step to the first thing that waits.
    static let gap: CGFloat = 16

    /// How far it reaches from its middle.
    var reach: (left: CGFloat, right: CGFloat) { (width / 2, width / 2) }
    var isCard: Bool { width == Self.card }

    @MainActor init(_ vm: CloudglideViewModel, hovering: Bool? = nil) {
        if vm.isExpanded, vm.pendingConfirmation == nil {
            self.init(.typing, Self.card, 30 + (vm.needsConsent ? 62 : 0) + ComposerField.height(vm.composerText))
        } else if let request = vm.pendingConfirmation {
            // Only what is done. The step it asks about is the title.
            let rows = vm.cardRows.filter { $0.mark == .done }.suffix(4)
            self.init(.asking, Self.card, IslandAsking.head(request) + Self.row * CGFloat(rows.count) + IslandAsking.foot)
            self.rows = Array(rows)
        } else if let missing = IslandMissing.Words(vm) {
            self.init(.missing, Self.card, IslandMissing.height(missing))
        } else if let answer = vm.island.answer {
            let under = vm.underAnswer
            self.init(.answer, Self.card, IslandAnswer.height(answer, from: vm.island.answerIsFrom, choices: !vm.island.choices.isEmpty, under: under != nil))
            self.under = under
        } else if vm.showsDone, let ended = vm.island.justEnded {
            self.init(.answer, Self.card, IslandAnswer.height(ended.title, from: "\(ended.steps) steps", choices: false, under: false))
        } else if vm.islandIsBusy || vm.recentActivityLabel != nil {
            let rows = vm.cardRows, waits = vm.waitingRows
            guard !vm.showsDone, rows.count >= 2 || !waits.isEmpty || vm.island.takesLong && !rows.isEmpty else { self.init(.working, Self.working, Self.bar); return }
            self.init(.working, Self.card, Self.head + Self.row * CGFloat(rows.count + waits.count) + (waits.isEmpty || rows.isEmpty ? 0 : Self.gap) + (waits.isEmpty ? Self.foot : Self.foot - 4))
            self.rows = rows
            self.waits = waits
        } else if (hovering ?? vm.hovered) && !vm.isDraggingIsland {
            // Also while it listens. Buttons are only there for somebody who comes for them.
            self.init(.hover, 146, Self.bar)
        } else if vm.isListening || vm.microphoneStarting || vm.isWorkingItOut {
            self.init(.listening, 108, Self.bar)
        } else {
            self.init(.rest, 56, Self.bar)
        }
    }

    private init(_ kind: Kind, _ width: CGFloat, _ height: CGFloat) {
        self.kind = kind
        self.width = width
        self.height = height
    }

    var radius: CGFloat { isCard ? 26 : Self.bar / 2 }
}

extension CloudglideViewModel {
    var islandIsBusy: Bool {
        // It starts with a line that looks like work. During a task it is work.
        if microphoneStarting, !working { return false }
        switch state {
        case .thinking: return !isWorkingItOut
        case .acting, .verifying, .awaitingConfirmation: return true
        default: return false
        }
    }

    /// The key was let go, and what was said isn't a request yet. The words are still beside the island.
    var isWorkingItOut: Bool {
        guard case .thinking = state, !working else { return false }
        return hearing.keyUp || !partialTranscript.isEmpty
    }

    /// Done, being done and to come. With a plan its parts, and without one what was done so far.
    var cardRows: [CardRow] {
        if let plan = island.plan {
            let all = plan.steps.enumerated().map { CardRow(id: $0.offset, text: $0.element, mark: $0.offset < plan.now ? .done : $0.offset == plan.now ? .now : .next) }
            return Array(all.dropFirst(max(0, min(plan.now - 3, all.count - Self.mostRows))).prefix(Self.mostRows))
        }
        let steps = island.steps
        // Something real that isn't a step, such as "Reading 2 tabs". The next step takes its place.
        var reads: [CardRow] = []
        if case .thinking(let label) = state, steps.count >= 2 || island.takesLong, !IslandState.isFiller(label) { reads = [CardRow(id: steps.count, text: label, mark: .now)] }
        // It takes a while and there is no step to show for it. Then it says what it is busy with, instead of nothing at all.
        if reads.isEmpty, island.takesLong, islandIsBusy, pendingConfirmation == nil, let now = doing, steps.isEmpty || island.stays { reads = [CardRow(id: steps.count, text: now, mark: .now)] }
        // Until there is something new to say, it is still busy with the last one.
        let runs = reads.isEmpty && islandIsBusy && pendingConfirmation == nil
        let done = steps.enumerated().suffix(4).map { CardRow(id: $0.offset, text: $0.element, mark: runs && $0.offset == steps.count - 1 ? .now : .done) } + reads
        return done + island.extras.prefix(Self.mostRows - 4).enumerated().map { CardRow(id: 1_000 + $0.offset, text: $0.element, mark: .next) }
    }
    private static let mostRows = 7
    /// How it works inside, in plain words. Nil during a step, because that says it already.
    private var doing: String? {
        switch state {
        case .thinking(let label): Doing.words(label)
        case .verifying: Doing.words("Checking")
        default: nil
        }
    }

    /// What was asked for as well and has its own turn.
    var waitingRows: [CardRow] {
        let most = 3, more = upNext.count - most
        return upNext.prefix(more == 1 ? most + 1 : most).enumerated().map { CardRow(id: $0.offset, text: IslandState.short($0.element), mark: .waits) }
            + (more > 1 ? [CardRow(id: most, text: "And \(more) more", mark: .more)] : [])
    }

    /// What it is about, on top of the card.
    var cardTitle: String {
        if let title = island.plan?.title, !title.isEmpty { return title }
        return island.title
    }

    /// A click on the S is the microphone, whatever goes on: it listens, or it goes back to rest. A task that runs goes on, and has its own button to stop it.
    /// The second of two quick ones is the line to type on, and then the microphone is as it was. So the first one never has to wait for a second.
    package func clickS(now: Double = clickedAt(), within: Double = NSEvent.doubleClickInterval * 1_000) {
        let first = island.clicked
        if let first, now - first.at < within {
            island.clicked = nil
            if first.listened != hasTheMic { switchMic() }
            return openComposer()
        }
        island.clicked = (now, hasTheMic)
        guard !hasTheMic, web.practice == nil, !activeVoiceModel.isInstalled else { return switchMic() }
        // The card that says so would lie over the S, and the second of two quick clicks would land on it.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(within)))
            guard let self, island.clicked?.at == now else { return }
            island.clicked = nil
            switchMic()
        }
    }
    /// When the mouse did it, not when we got to it. On a busy Mac two quick clicks could look like two slow ones.
    package static func clickedAt() -> Double {
        let event = NSApp?.currentEvent.flatMap { [.leftMouseUp, .leftMouseDown].contains($0.type) ? $0 : nil }
        return (event?.timestamp ?? ProcessInfo.processInfo.systemUptime) * 1_000
    }
    /// It hears the owner, or is about to.
    var hasTheMic: Bool { isListening || microphoneStarting }
    /// The microphone's own button. While it listens that is a stop: to rest, or off when it isn't always listening.
    func switchMic() { hasTheMic ? micOff() : toggleVoiceListening() }
    var micButton: (symbol: String, title: String) { hasTheMic ? ("stop.fill", wakes ? "Rest" : "Stop listening") : ("mic", "Talk") }

    /// The last thing it did for the running request.
    var lastStep: String? { island.steps.last ?? island.lastDone }

    /// They speak and there are no words yet. The voice model needs a moment for the first ones, and until then this says that it hears them.
    var hearsWithoutWords: Bool { (isListening || hearing.keyUp) && (hearingSpeech || decodeTask != nil) && hearing.writing == nil && shownWords.isEmpty }

    /// What is being said, live, beside the island, and during a task what was just said until it is sorted. Nothing else is ever there.
    var shownWords: String { HeardLine.shown(heardLine, now: isListening || hearing.keyUp ? partialTranscript : "") }

    /// Sideways, so that all of it is on the screen.
    func islandShift(_ shape: IslandShape) -> CGFloat {
        return IslandPlace.shift(left: shape.reach.left, right: shape.reach.right, roomLeft: islandRoom.width, roomRight: islandRoom.height)
    }

    /// An answer belongs in the island. A long one gets a window that stays. Over the line to type on it gets a card.
    public func showsAnswerInIsland(_ text: String) -> Bool {
        answers.send(text)
        if AnswerText.isLong(text) {
            island.keep(text)
            return true
        }
        guard !isExpanded else { return false }
        return island.say(text)
    }

    public func dismissAnswer() { island.dismissAnswer() }

    /// A click on one of the answers. It is the same as saying it.
    func choose(_ words: String) {
        island.dismissAnswer()
        if working { typed(words) } else { send(words, fromVoice: isListening) }
    }

    /// The end of something that worked: the sound, and what it was for the card.
    func finishedWell() {
        SoundFeedback.shared.playComplete()
        island.finishedWell()
    }
}
