import AppKit
import CloudglideCore
import CloudglideMacOS
import SkybreakPage

/// One time of "write this down", from the first word until "that's it" or a quiet moment. The rules are in `LiveWriting`.
@MainActor
final class WritingSession {
    var words: LiveWriting
    let place: WritingPlace
    /// Presses the keys, one change after the other.
    private let press: @MainActor (LiveWriting.Edit) async throws -> Void
    private var line: Task<Void, Never>?
    private let hand = OwnersHand()
    var quiet: Task<Void, Never>?
    /// The sentence with "write this down" in it.
    var isFirst = true
    /// Tidies up what is written, one question at a time.
    var tidier: Tidier?
    var asking: Task<Void, Never>?
    private var isOver = false
    /// Every change that isn't written yet.
    private var waiting: [Task<Void, Never>] = []
    private var left = 0
    var isPressing: Bool { left > 0 }
    let look: LiveWriting.Look

    init(_ look: LiveWriting.Look, _ place: WritingPlace, speaking: [String], press: @escaping @MainActor (LiveWriting.Edit) async throws -> Void) {
        (self.look, self.place, self.press) = (look, place, press)
        words = LiveWriting(look: look, lines: place.lines, marks: !place.isDocument, before: place.before, speaking: speaking)
    }

    /// `lost`: the app went away, or the place did. Nothing more is written then.
    func write(_ edit: LiveWriting.Edit, lost: @escaping @MainActor () -> Void) {
        guard !edit.isNothing else { return }
        let before = line, press = press
        left += 1
        let task = Task {
            defer {
                left -= 1
                if left == 0 { waiting = [] }
            }
            await before?.value
            guard !Task.isCancelled, !isOver else { return }
            do { try await press(edit) } catch { if !Task.isCancelled { lost() } }
        }
        waiting.append(task)
        line = task
    }
    func begin(_ act: @escaping @MainActor () async -> Void) { line = Task { await act() } }
    func written() async { await line?.value }

    /// A key or a click of the owner moves the cursor, so it stops there. A click at once. After a key the word it is at is finished first,
    /// or half a sentence would be gone when it was just being written again.
    func waitsForOwner(_ act: @escaping @MainActor () -> Void) {
        hand.waits(for: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            if event.type != .keyDown, event.window == nil { self?.waiting.forEach { $0.cancel() } }
            act()
        }
    }

    /// Nothing more is written, and what is being written gets finished.
    func end() {
        isOver = true
        hand.stop()
        quiet?.cancel()
        asking?.cancel()
    }
}

/// Writing along while the owner talks. The words stand there at once, and at each pause a quick model tidies them up in the background.
/// It never sends what it wrote.
extension CloudglideViewModel {
    /// After so many seconds without a word it is done.
    static let writesUntilQuiet = 4.0

    /// True when these words are for the text, and for nothing else. `whole`: a pause came after them.
    func writesAlong(_ text: String, whole: Bool) async -> Bool {
        if let session = hearing.writing { return goesOn(session, text, whole: whole) }
        guard !working, pendingConfirmation == nil, !needsConsent, pendingVisionInstruction == nil, let start = LiveWriting.start(text, whole: whole, speaking: spokenLanguages) else { return false }
        let sentence = speechID
        // The last text has to be whole before the next one begins behind it.
        if let last = hearing.tidying {
            stopTidying(finishes: true)
            await last.written()
        }
        let there = await writingPlace()
        // The pause came meanwhile, and what is read then counts.
        if Task.isCancelled { return true }
        if let session = hearing.writing { return goesOn(session, text, whole: whole) }
        guard let place = there, sentence == speechID, !working, !asleep || hearing.lastAwake == sentence else { return false }
        stopTidying()
        let session = WritingSession(start.look, place, speaking: spokenLanguages) { [weak self] edit in
            guard let self else { return }
            if let made = hearing.practiceWriting { return try await made.write(edit) }
            try await inputController.write(edit, in: place)
        }
        hearing.writing = session
        if let model = hearing.practiceWriting == nil ? web.tidierModel() : hearing.practiceTidier {
            session.tidier = Tidier(model: model)
            Task { await model.warmUp() }
        }
        // Nothing that was said until here is a request.
        dropHeldWords()
        partialTranscript = ""
        state = .acting(label: Self.writingLabel)
        if hearing.practiceWriting == nil {
            session.waitsForOwner { [weak self] in self?.endWriting(now: true) }
            session.begin { [weak self] in try? await self?.inputController.beginList(start.look, in: place) }
        }
        return goesOn(session, text, whole: whole)
    }
    private static let writingLabel = "Writing along"

    private func goesOn(_ session: WritingSession, _ text: String, whole: Bool) -> Bool {
        let lost: @MainActor () -> Void = { [weak self] in self?.endWriting(now: true) }
        session.quiet?.cancel()
        var body = text
        if session.isFirst {
            // Read again, it was no "write this down" after all.
            guard let start = LiveWriting.start(text, whole: whole, speaking: spokenLanguages) else {
                guard whole else { return true }
                session.write(session.words.drop(), lost: lost)
                endWriting()
                return false
            }
            body = start.body
        } else {
            // "Sky, open Gmail", or a command as a sentence of its own.
            let forSky = (hearing.calledAt ?? 0) >= hearing.began && hearing.calledAt != nil, isCommand = LiveWriting.isCommand(text)
            if forSky || isCommand {
                guard whole else { return true }
                session.write(session.words.drop(), lost: lost)
                endWriting()
                return false
            }
            switch LiveWriting.said(text) {
            case .words: break
            case .enough:
                guard whole else { return true }
                session.write(session.words.drop(), lost: lost)
                endWriting()
                return true
            case .takeBack:
                guard whole else { return true }
                session.write(session.words.takeBack(), lost: lost)
                waitsForMore(session)
                return true
            }
        }
        guard whole else {
            if let edit = session.words.hear(body) { session.write(edit, lost: lost) }
            return true
        }
        let (rest, ends) = LiveWriting.withoutEnd(body)
        session.write(session.words.finish(rest), lost: lost)
        session.isFirst = false
        // The key was let go: that is all there is.
        if ends || hearing.keyUp { endWriting() } else { tidyUp(session); waitsForMore(session) }
        return true
    }

    private func waitsForMore(_ session: WritingSession) {
        // Somebody who talks for ten minutes isn't quiet.
        if isListening { restWhenQuiet() }
        session.quiet = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.writesUntilQuiet))
            guard !Task.isCancelled, let self, hearing.writing === session, !hearingSpeech else { return }
            endWriting()
        }
    }

    /// What was just said, while they go on talking. Another pause meanwhile waits for this answer, and is in the next question.
    private func tidyUp(_ session: WritingSession) {
        guard let tidier = session.tidier, session.asking == nil, let rough = session.words.rough() else { return }
        session.asking = Task { [weak self] in
            let lines = await tidier.ask(rough)
            guard !Task.isCancelled, let self else { return }
            session.asking = nil
            let isLast = hearing.tidying === session
            // In the middle of a sentence only a little is written again. The rest waits for the next pause.
            var goesOn = false
            if let lines, let edit = session.words.tidy(lines, for: rough, most: hearingSpeech && !isLast ? 160 : 4_000) {
                session.write(edit) { [weak self] in self?.endWriting(now: true) }
                goesOn = session.words.rough() != nil
            }
            if goesOn { tidyUp(session) } else if isLast { tidied() }
        }
    }
    private static let tidyingLabel = "Tidying up"

    /// `now`: whatever isn't written yet stays away, and nothing is tidied up any more.
    func endWriting(now: Bool = false) {
        if now { stopTidying() }
        guard let session = hearing.writing else { return }
        hearing.writing = nil
        partialTranscript = ""
        session.quiet?.cancel()
        if !now, session.tidier != nil {
            hearing.tidying = session
            tidyUp(session)
            if session.asking != nil {
                if case .acting = state, !working { state = .acting(label: Self.tidyingLabel) }
                return
            }
            hearing.tidying = nil
        }
        closeWriting(session, now: now)
    }

    /// The last answer is there, or none came.
    private func tidied() {
        guard let session = hearing.tidying else { return }
        Task { [weak self] in
            await session.written()
            guard let self, hearing.tidying === session else { return }
            hearing.tidying = nil
            closeWriting(session, now: true)
        }
    }

    /// Something else begins, or the owner uses the keys. The words stay as they are.
    /// `finishes`: what was said and isn't written yet still gets there. No answer of the model does.
    func stopTidying(finishes: Bool = false) {
        guard let session = hearing.tidying else { return }
        hearing.tidying = nil
        session.asking?.cancel()
        closeWriting(session, now: !finishes)
    }

    private func closeWriting(_ session: WritingSession, now: Bool) {
        if now { session.end() } else {
            Task {
                await session.written()
                session.end()
            }
        }
        guard case .acting = state, !working, hearing.writing == nil else { return }
        state = isListening ? .listening(partialTranscript: "") : .idle
        if !session.words.isEmpty { showDone("Wrote it down") }
    }

    private func writingPlace() async -> WritingPlace? {
        if let made = hearing.practiceWriting { return made.place }
        guard web.practice == nil, permissions.accessibility else { return nil }
        let look = await web.look().context
        let address = look.browserInFront ? look.address : nil
        return await Task.detached(priority: .userInitiated) { WritingPlace.now(address: address) }.value
    }

    /// For the tests: a made-up place, and what arrives there.
    package func practiseWriting(in place: WritingPlace?, tidier: (any QuickModel)? = nil, write: @escaping @MainActor (LiveWriting.Edit) async throws -> Void) {
        hearing.practiceWriting = (place, write)
        hearing.practiceTidier = tidier
    }
    package var tidiesNow: Bool { hearing.tidying != nil }
    package var writesNow: Bool { hearing.writing != nil }
    /// Words as the voice model reads them, while they are said and at the pause.
    package func hearToWrite(_ text: String, whole: Bool, waits: Bool = true) async -> Bool {
        if !hearingSpeech { beganTalking() }
        if whole { hearingSpeech = false }
        let took = await writesAlong(text, whole: whole)
        if waits { await (hearing.writing ?? hearing.tidying)?.written() }
        return took
    }
}
