import AppKit
import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import Foundation
import SkybreakBrowser
import SkybreakPage

/// What happens with words in the app: held until they are whole, started early when they are certain, sorted by the listener
/// during a task, and queued when they are for later. The rules themselves are in `TurnTaking`, `HeadStart` and `TaskListener`.
extension CloudglideViewModel {
    /// Waits a moment when the words sound unfinished, then hands them on.
    func hold(_ text: String, end: Double) {
        // "Sky ... actually, never mind": back to rest, unless there is something to stop.
        if !working, pendingConfirmation == nil, wakes, isListening, TurnTaking.dropsIt(text) {
            dropHeldWords()
            partialTranscript = ""
            dismissAnswer()
            return rest()
        }
        // "Stop" is a stop, also right after half a sentence.
        if TurnTaking.classify(text) == .stop, working || !heldWords.isEmpty {
            let waiting = heldWords
            dropHeldWords()
            partialTranscript = ""
            if working {
                if !waiting.isEmpty { conversation.neverStarted(TurnTaking.withoutLead(waiting)) }
                stopTaskKeepListening()
            }
            return
        }
        // Nothing to stop. A "no" can still be the answer to a question.
        if TurnTaking.classify(text) == .stop, !conversation.askedSomething {
            if pendingConfirmation == nil { state = isListening ? .listening(partialTranscript: "") : .idle }
            return
        }
        // "Oh yeah, that's good" does nothing, during a task or after it. Unless it answers a question.
        if TaskListener.sure(text) == .nothing, heldWords.isEmpty || TurnTaking.words(text).count > 1, working || !conversation.askedSomething {
            requestTimer?.heard(.nothing, byModel: false, ms: MonotonicClock.nowMs() - end)
            return
        }
        heldJob?.cancel()
        heldJob = nil
        heldWords = TurnTaking.join(heldWords, text)
        // "Open my Google Docs and then ...": that much is certain, whatever comes next.
        while pendingConfirmation == nil, let split = HeadStart.split(heldWords, exactOnly: true, knows: knowsName) {
            start(split.first)
            if HeadStart.isLeftOpen(heldWords) { hearing.leftOpen = MonotonicClock.nowMs() }
            var none: [String] = []
            heldWords = HeadStart.rest(of: split.rest, after: &none)
            if heldWords.isEmpty { return }
        }
        // "Can you open": nothing to do yet, however long the pause is.
        let onlyBegins = TurnTaking.onlyBegins(heldWords)
        // "Close my inactive tabs" is whole, and it asks before it does anything.
        let whole = patience != .patient && TabCommand.parse(heldWords).map { $0 != .closeAll } == true
        // "Close the tab" may go on with "... about shoes".
        // One button here has that name, or they said please: nothing more is coming.
        let ends = patience != .patient && !working && SentenceEnd.isWhole(heldWords, on: hearing.page)
        let extra = patience.extraWaitMs(after: heldWords, speaking: spokenLanguages)
        // The key was let go. That is the end, whatever the words sound like.
        if hearing.keyUp { return onlyBegins ? letGo() : release(end: end) }
        let wait = onlyBegins ? 6_000 : TabCommand.mayGoOn(heldWords) ? max(350, extra) : whole || ends ? 0 : extra
        guard wait > 0 else { release(end: end); return }
        if !working { state = .listening(partialTranscript: heldWords) }
        partialTranscript = heldWords
        heldJob = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled else { return }
            if onlyBegins { self?.letGo() } else { self?.release(end: end) }
        }
    }

    /// Nothing came after the first words, so it was nothing.
    private func letGo() {
        dropHeldWords()
        partialTranscript = ""
        if !working, pendingConfirmation == nil { state = isListening ? .listening(partialTranscript: "") : .idle }
    }

    /// Runs now, or right after what is running.
    func start(_ request: String) {
        guard working else { return send(request, voiceMs: 0, fromVoice: true) }
        guard hasRoom(for: request) else { return }
        upNext.append(request)
        heardBecame(.next, request)
    }

    /// Never dropped without a word.
    func hasRoom(for request: String) -> Bool {
        if upNext.count < Self.mostWaiting { return true }
        showAmbientToast("\(Self.mostWaiting) things are waiting already, so I didn't add \u{201C}\(request.prefix(60))\u{201D}.")
        return false
    }

    /// Typed while something runs. It means the same as when it is said, so the running task isn't thrown away for it.
    package func typed(_ text: String) {
        composerText = ""
        if isExpanded { collapseComposer() }
        if TurnTaking.classify(text) == .stop { return stopTaskKeepListening() }
        sort(text, end: MonotonicClock.nowMs(), typed: true)
    }

    /// Words from the middle of a sentence. `paused`: a short silence, so nothing may follow.
    /// `settled`: a somewhat longer one, about a third of a second.
    func headStart(_ text: String, paused: Bool = false, settled: Bool = false) {
        guard pendingConfirmation == nil, !needsConsent, pendingVisionInstruction == nil, heldWords.isEmpty, unreadClips.isEmpty else { return }
        var known = begun
        var rest = HeadStart.rest(of: text, after: &known)
        guard known.isEmpty else { return }
        while !rest.isEmpty {
            let next: HeadStart.Split
            if let split = HeadStart.split(rest, paused: paused && patience != .patient, knows: knowsName) {
                next = split
            } else if paused, patience == .quick && HeadStart.isExactAndWhole(rest)
                        || patience != .patient && !working && (HeadStart.isSafeAndWhole(rest) || HeadStart.isKnownAndWhole(rest, knows: web.places.knowsWhole, apps: hearing.apps.knowsWhole) || settled && HeadStart.isTabsAndWhole(rest)) {
                next = HeadStart.Split(first: TurnTaking.withoutLead(rest), rest: "")
            } else { return }
            rest = next.rest
            begun.append(next.first)
            start(next.first)
        }
    }

    /// An app on this Mac or a site that was opened before.
    func knowsName(_ name: String) -> Bool { web.places.knowsWhole(name) || hearing.apps.knowsWhole(name) }

    /// The words that are left after what was started early. Notes whether they are the next step of the same sentence, also when a pause was in
    /// between: "open Slack and ...", "message Dana".
    func goingOn(with text: String, of whole: String, early: Bool) -> String {
        let afterPause = hearing.leftOpen.map { hearing.began - $0 < 4_000 } == true
        hearing.leftOpen = early && text.isEmpty && HeadStart.isLeftOpen(whole) ? MonotonicClock.nowMs() : nil
        let other = early || afterPause ? HeadStart.alsoOpens(text, knows: knowsName) : nil
        isNextStep = other != nil || early && HeadStart.isNextStep(text) || afterPause && HeadStart.isNextStep("and " + text)
        return other ?? text
    }

    /// For the tests: a made-up page and model, and words as if they were just heard.
    package func practise(page: ExtensionPageBrowser, model: any QuickModel, listener: (any QuickModel)? = nil, thinker: (any QuickModel)? = nil) {
        web.practice = (page, model, listener, thinker)
        stopWithChrome()
        permissions = PermissionStatus(screenRecording: true, accessibility: true, microphone: "denied")
        sharing = true
        ownerAway = { false }
    }
    package func hearSoFar(_ text: String, paused: Bool = false, settled: Bool = false) {
        guard let text = practised(text, whole: paused) else { return }
        if !hearingSpeech { beganTalking() }
        headStart(text, paused: paused, settled: settled)
    }
    /// The first short pause after these words.
    package func hearPause(_ text: String) {
        guard let text = practised(text, whole: true) else { return }
        // Whoever talks has the microphone on, and the screen shared with it.
        sharing = true
        if !hearingSpeech { beganTalking() }
        getReady(text)
    }
    /// As in the app: what is said while it rests isn't there.
    private func practised(_ text: String, whole: Bool) -> String? {
        guard wakes else { return text }
        let words = called(text, whole: whole, sentence: 0)
        return asleep || words.isEmpty ? nil : words
    }
    package func hear(_ text: String) {
        guard let text = practised(text, whole: true) else { return }
        if !hearingSpeech { beganTalking() }
        hearingSpeech = false
        let early = !begun.isEmpty
        let rest = goingOn(with: HeadStart.rest(of: text, after: &begun), of: text, early: early)
        begun = []
        if !rest.isEmpty { hold(rest, end: MonotonicClock.nowMs()) }
    }
    /// The first sound of a sentence.
    func beganTalking() {
        hearingSpeech = true
        hearing.began = MonotonicClock.nowMs()
        if working { holdWhileTalking() }
    }

    /// Quick means that it begins at the first pause. When more is said after all, nothing is deleted or sent in the middle of that, and
    /// right after the request no button is pressed. Looking, typing and searching go on, and without another word none of this takes any time.
    func holdWhileTalking() {
        guard hearing.holding == nil || inbox !== held, isTalking, !hearing.inCall, let box = inbox else { return }
        hearing.holding?.cancel()
        held?.talking(false)
        held = box
        box.talking(true, holdsFinal: hearing.isRightAfter)
        hearing.holding = Task { [weak self] in
            while let self, isTalking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            guard !Task.isCancelled else { return }
            box.talking(false)
            self?.hearing.holding = nil
        }
    }
    private var isTalking: Bool { hearingSpeech || decodeTask != nil || heldJob != nil || !sorting.isEmpty }

    /// "Review", a breath after "Rename the meeting to Budget". True when that request has it now.
    private func joins(_ text: String, talk: Int, inbox box: TaskInbox?, end: Double) -> Bool {
        guard let last = hearing.asked, TurnTaking.isRest(text) else { return false }
        let whole = TurnTaking.join(last.request, text)
        if let place = upNext.lastIndex(of: last.request) {
            upNext[place] = whole
            saidFor[whole] = (saidFor[last.request] ?? last.request) + " " + text
        } else {
            guard working, talk == conversationID, runningRequest == last.request, let box, box.post(.init(.change(whole), said: text, before: last.request)) else { return false }
            ownWords = TurnTaking.join(ownWords, text)
            conversation.change(talk, to: whole, said: ownWords)
            runningRequest = whole
            saidFor[whole] = ownWords
            island.changed(to: whole)
        }
        hearing.asked = (whole, end)
        return true
    }

    package var hasSomethingKept: Bool { keptForLater != nil }
    package var resting: Bool { !working && upNext.isEmpty && heldJob == nil && sorting.isEmpty }
    package var lastEnding: Conversation.Ending? { conversation.ending(of: conversationID) }
    package var lastRequest: String? { conversation.latest(within: 60_000) }

    private func release(end: Double) {
        let text = heldWords
        let isNext = isNextStep
        dropHeldWords()
        partialTranscript = ""
        guard !text.isEmpty else { return }
        // The second half of one sentence. The first half is being done, so this comes right after it.
        if isNext, working { return startSoon(HeadStart.step(text), said: text, end: end) }
        if correctsOpening(text, end: end) { return }
        let goesOn = TurnTaking.goesOn(text)
        guard working else {
            let open = goesOn ? takeOpen() : nil
            let rest = open?.request
            if let open { saidFor[open.request] = open.said }
            // "Open Amazon and look up headphones": the first part goes now, the second right after it.
            if rest == nil, web.results(for: text) == nil, let parts = HeadStart.parts(text, knows: knowsName) {
                for (index, part) in parts.enumerated() { index == 0 ? send(part, voiceMs: MonotonicClock.nowMs() - end, fromVoice: true) : start(part) }
                return
            }
            let request = rest ?? (isNext ? HeadStart.step(text) : TurnTaking.withoutLead(text))
            hearing.asked = (request, end)
            send(request, voiceMs: MonotonicClock.nowMs() - end, fromVoice: true)
            return
        }
        if goesOn { return }
        // Never waits for a model.
        if TurnTaking.classify(text) == .stop { return stopTaskKeepListening() }
        sort(text, end: end)
    }

    /// Something was said during a task. The listener says what it means for the task. It can't allow anything.
    /// `typed`: certainly meant for this app.
    private func sort(_ text: String, end: Double, typed: Bool = false) {
        sortings += 1
        let number = sortings
        let box = inbox
        // The words stay until the listener knows what they mean, and then it says so.
        if !typed { stillSorting(text) }
        let ticket = box?.beginSorting()
        let talk = conversationID
        let timer = requestTimer
        let listener = TaskListener(model: web.listenerModel())
        let earlier = lastSorting
        let rightAfter = !typed && hearing.isRightAfter
        let job = Task { [weak self] in
            await earlier?.value
            guard var context = self?.listenerContext(for: talk) else { return }
            if rightAfter, !Task.isCancelled, self?.joins(text, talk: talk, inbox: box, end: end) == true {
                timer?.heard(.change, byModel: false, ms: MonotonicClock.nowMs() - end)
                self?.heardBecame(.changed, text)
                if let ticket { box?.endSorting(ticket) }
                self?.sorting[number] = nil
                return
            }
            context.rightAfter = rightAfter
            context.inCall = self?.hearing.inCall == true
            var sorted = await listener.sort(text, during: context)
            if typed, [.nothing, .unclear, .wait].contains(sorted.heard) { sorted = TaskListener.Sorted(heard: .next(text), byModel: false, ms: sorted.ms) }
            guard let self else { return }
            // Stopped in the meantime. Then this was for the task that is gone.
            if Task.isCancelled {
                if sorted.heard != .nothing { conversation.neverStarted(TurnTaking.withoutLead(text)) }
            } else {
                timer?.heard(sorted.heard.kind, byModel: sorted.byModel, ms: MonotonicClock.nowMs() - end)
                act(on: sorted.heard, said: text, talk: talk, waiting: context.waiting, inbox: box, end: end)
            }
            if let ticket { box?.endSorting(ticket) }
            sorting[number] = nil
        }
        sorting[number] = job
        lastSorting = job
    }

    private func listenerContext(for talk: Int) -> ListenerContext {
        ListenerContext(
            request: conversation.request(of: talk) ?? runningRequest, steps: activity.suffix(6).filter { $0.role == "action" }.map(\.text), waiting: upNext,
            app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "")
    }

    private func act(on heard: HeardWords, said: String, talk: Int, waiting: [String], inbox box: TaskInbox?, end: Double) {
        /// Puts it into the running task. When that just ended, it is a request of its own.
        func pass(_ kind: TaskInbox.News.Kind, whole: String, alone: String) {
            guard working, talk == conversationID, let box, box.post(.init(kind, said: said, before: before)) else {
                // What is done already isn't asked for again. These words are a request of their own, and the models know what was before it.
                if conversation.ending(of: talk) == .done { return startSoon(kind == .add(alone) ? alone : TurnTaking.withoutLead(said), said: said, end: end) }
                return startSoon(alone, said: alone == whole ? ownWords + ". " + said : said, end: end)
            }
            ownWords += ". " + said
            conversation.change(talk, to: whole, said: ownWords)
            runningRequest = whole
            saidFor[whole] = ownWords
            hearing.asked = (whole, end)
            // On the card: the new words where the old ones were, or one more thing to do.
            if alone == whole { island.changed(to: whole) } else { island.added(alone) }
            heardBecame(alone == whole ? .changed : .added, said)
            // The open question was about the task as it was. Closed, not answered: the changed step asks again.
            if let pending = pendingConfirmation { respondToConfirmation(approved: false, expectedID: pending.id, expectedGeneration: generation) }
        }
        let before = conversation.request(of: talk) ?? runningRequest
        switch heard {
        case .nothing: heardBecame(nil, said)
        case .stop:
            heardBecame(nil, said)
            if working { stopTaskKeepListening() }
        case .wait:
            // Half a sentence. The rest joins it, or it is let go.
            heldWords = TurnTaking.join(said, heldWords)
            guard heldJob == nil else { return }
            heldJob = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(5_000))
                if !Task.isCancelled { self?.letGo() }
            }
        case .change(let whole): pass(.change(whole), whole: whole, alone: whole)
        case .add(let more): pass(.add(more), whole: before.trimmingCharacters(in: CharacterSet(charactersIn: " .,")) + ". Also: " + more, alone: more)
        case .next(let what): startSoon(what, said: said, end: end)
        case .instead(let what):
            dropWaiting()
            if working {
                stopRunning()
                state = .thinking(label: "Understanding")
            }
            // What is being said right after it is heard first.
            startSoon(what, said: said, end: end)
        case .later(let number, let whole):
            // By its words and not by its place, because the line may have moved on meanwhile.
            guard let old = waiting.dropFirst(number - 1).first, let place = upNext.firstIndex(of: old) else {
                heardBecame(nil, said)
                return showAmbientToast("That one is done already.")
            }
            saidFor[whole] = (saidFor[old] ?? old) + ". " + said
            upNext[place] = whole
            island.corrects(for: 2)
            heardBecame(.changed, said)
        case .skip(let number):
            let gone = number == 0 ? waiting : Array(waiting.dropFirst(number - 1).prefix(1))
            upNext.removeAll { gone.contains($0) }
            heardBecame(.changed, said)
        case .unclear: heardBecame(.ignored, said)
        }
    }

    /// Now, or right after what is running.
    private func startSoon(_ request: String, said: String, end: Double) {
        if saidFor.count > 200 {
            // Only what is over. The words of something that waits decide what is safe for it.
            let open = Set(upNext + (keptForLater?.jobs.map(\.asked) ?? []) + [runningRequest])
            saidFor = saidFor.filter { open.contains($0.key) }
        }
        saidFor[request] = said
        hearing.asked = (request, end)
        guard working else {
            // More is being said. Starting now would throw those words away, so this starts as soon as they are heard.
            heardBecame(nil, said)
            guard hearingSpeech || decodeTask != nil || heldJob != nil else { return send(request, voiceMs: MonotonicClock.nowMs() - end, fromVoice: true) }
            line(up: request)
            lastTurnWasVoice = true
            goOnWithQueue(after: generation)
            return
        }
        guard hasRoom(for: request) else { return heardBecame(nil, said) }
        line(up: request)
        heardBecame(.next, said)
    }

    /// At the end of the line. After a question it may be the answer, so then it goes first.
    private func line(up request: String) {
        guard conversation.waitsForAnswer else { return upNext.append(request) }
        upNext.insert(request, at: 0)
        answerCame = true
    }

    /// What waits may need the finished job, so it waits for the answer too. After a while it is kept below the island instead.
    func waitForAnswer(_ token: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(IslandState.questionStays))
            guard let self, token == generation, !working, !upNext.isEmpty else { return }
            keepForLater("Still to do")
        }
    }

    func dropSorting() {
        for job in sorting.values { job.cancel() }
    }

    /// What came in too late for the task that just ended. It is done next, before anything else that waits.
    func leftovers() {
        guard let box = inbox, !box.close() else { return }
        let late = box.take()
        _ = box.close()
        guard let first = late.first else { return }
        // The task that ended never heard this. Its note must not say that this was done too.
        if let before = first.before { conversation.change(conversationID, to: before) }
        // The part that is done isn't asked for again.
        if conversation.ending(of: conversationID) == .done {
            let request = late.map { item -> String in if case .add(let one) = item.kind { return one } else { return TurnTaking.withoutLead(item.said) } }.joined(separator: ". Then: ")
            saidFor[request] = late.map(\.said).joined(separator: ". ")
            answerCame = conversation.waitsForAnswer
            return upNext.insert(request, at: 0)
        }
        var whole: TaskRequest?
        var more: [String] = []
        for item in late {
            if case .add(let one) = item.kind, whole == nil { more.append(one) } else {
                // The listener wrote a change with everything before it in it.
                var request = whole ?? TaskRequest(first.before ?? "")
                request.take([item])
                whole = request
            }
        }
        let request = whole?.text ?? more.joined(separator: ". Then: ")
        saidFor[request] = whole == nil ? late.map(\.said).joined(separator: ". ") : ownWords
        upNext.insert(request, at: 0)
    }

    /// Starts what waits, once everything being said has been heard.
    func goOnWithQueue(after token: Int, unfinished: Bool = false) {
        turn = Task {
            await startNext(after: token, unfinished: unfinished)
            if token == generation { turn = nil }
        }
    }

    /// "No, in my Chrome tab" right after "Open Discord", while it opens or once it has.
    private func correctsOpening(_ text: String, end: Double) -> Bool {
        func corrected(_ request: String, spoken: String?) -> String? {
            if !hearing.inCall || wasCalled, let spoken, spoken == request,
               let spelled = PageCommand.correctAddress(spoken, with: text) { return spelled }
            return OpenRequest.amend(request, with: text)?.line
        }
        if let waiting = upNext.last, let better = corrected(waiting, spoken: saidFor[waiting] ?? waiting) {
            upNext[upNext.count - 1] = better
            return true
        }
        let spoken = working || conversation.acceptsFollowUp() ? ownWords : nil
        guard let before = working ? runningRequest : conversation.latest(within: 20_000),
              let better = corrected(before, spoken: spoken) else { return false }
        if working { conversation.drop(conversationID) }
        send(better, voiceMs: MonotonicClock.nowMs() - end, fromVoice: true)
        return true
    }

    func dropHeldWords() {
        heldJob?.cancel()
        heldJob = nil
        heldWords = ""
        unreadClips = []
        isNextStep = false
    }

    /// Nothing waiting is forgotten: the next request, or "go on", still knows about it.
    func dropWaiting() {
        for request in upNext { conversation.neverStarted(request, said: saidFor[request]) }
        upNext.removeAll()
    }

    /// More is waiting, or being said right now.
    var moreIsComing: Bool { !upNext.isEmpty || hearingSpeech || decodeTask != nil || heldJob != nil || !sorting.isEmpty }

    func stopTaskKeepListening() {
        dropSorting()
        dropKept()
        stopRunning()
    }

    /// The request, the engine behind it and anything it holds down.
    private func stopRunning() {
        cancelExecutionKeepMic()
        Task {
            await engine.interrupt(reason: "Canceled by voice")
            await inputController.releaseAllHeldInputs()
        }
    }

    /// "Cancel" on the bar Chrome shows is a stop too.
    func stopWithChrome() {
        BrowserConnection.onCancel { [weak self] in await self?.canceledInChrome() }
    }
    private func canceledInChrome() { if working { stopTaskKeepListening() } }

    /// Runs the next waiting request, once anything being said right now has been heard.
    func startNext(after token: Int, unfinished: Bool = false) async {
        leftovers()
        // The listener has 1.5 seconds for each remark.
        let sorted = MonotonicClock.nowMs() + 5_000
        while !sorting.isEmpty, token == generation, !Task.isCancelled, MonotonicClock.nowMs() < sorted { try? await Task.sleep(for: .milliseconds(20)) }
        let deadline = MonotonicClock.nowMs() + 15_000
        while !upNext.isEmpty, token == generation, !Task.isCancelled, MonotonicClock.nowMs() < deadline,
              hearingSpeech || decodeTask != nil || heldJob != nil {
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard token == generation, !Task.isCancelled, !upNext.isEmpty, answerCame || !conversation.waitsForAnswer, !keepsUntilBack() else { return }
        send(upNext.removeFirst(), fromVoice: lastTurnWasVoice, afterUnfinished: unfinished)
    }
}
