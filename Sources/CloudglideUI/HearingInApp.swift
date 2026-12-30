import AppKit
import CloudglideCore
import CloudglideMacOS
import Foundation
import SkybreakPage

/// What is known around the words that are being said right now. The rules are in SkybreakPage: `MeantForMe`, `SentenceEnd`,
/// `EarlyAnswer` and `HeardNames`.
@MainActor
final class HearingState {
    /// Asked at the first short pause. See `getReady`.
    let early = EarlyAnswer()
    var earlyJob: Task<Void, Never>?
    /// Each costs a question to the model, so there are at most two in one sentence.
    var earlyStarts = 0
    static let mostEarlyStarts = 2

    var times: HearingTimes?
    /// Where the pointer was when they began to speak.
    var pointed: PointedAt?
    /// The page as it was then.
    var page: PageSnapshot?
    var names = HeardNames()
    /// Another app uses the microphone. Most likely a call.
    var inCall = false
    /// Counts sentences, so that nothing looked up for one reaches the next.
    var number = 0
    /// When the last sentence began, and what was asked last: the words as they run or wait, and when their last sound was.
    var began = 0.0
    var asked: (request: String, end: Double)?
    var holding: Task<Void, Never>?
    /// Only a breath after the last request.
    var isRightAfter: Bool { asked.map { began > $0.end && began - $0.end <= TurnTaking.breathMs } ?? false }

    /// Since when the voice key is down, when that press switched the microphone on.
    var keyDown: Double?
    /// The voice key was let go: these are all the words, and nothing more is waited for.
    var keyUp = false

    /// Writing along, see LiveWritingInApp.swift.
    var writing: WritingSession?
    /// The last words are being tidied up. Whatever comes next doesn't wait for it.
    var tidying: WritingSession?
    var practiceTidier: (any QuickModel)?
    var practiceWriting: (place: WritingPlace?, write: @MainActor (LiveWriting.Edit) async throws -> Void)?

    // The wake word, see WakeWordInApp.swift.
    /// When its name was said, and when it woke.
    var calledAt: Double?
    var wokeAt = 0.0
    /// What was taken for talk with somebody else, and when.
    var ignored: (text: String, at: Double)?
    /// The apps on this Mac.
    var apps = AppNames()
    /// When "open Slack and ..." ended with a pause, and Slack was opened.
    var leftOpen: Double?
    /// When it went to rest by itself, until the owner knows.
    var restedAt: Double?
    var quietJob: Task<Void, Never>?
    /// The last sentence that was heard awake. Its words count, also when they are read after it went to rest.
    var lastAwake: Int?
    /// The microphone is off for the wake word too.
    var noMic = false

    func dropEarly() {
        earlyJob?.cancel()
        earlyJob = nil
        early.drop()
    }
}

extension CloudglideViewModel {
    /// The first sound of a sentence. Nothing here is waited for.
    func lookAround() {
        hearing.dropEarly()
        hearing.number &+= 1
        let number = hearing.number
        let goesOn = !heldWords.isEmpty || !unreadClips.isEmpty
        guard web.practice == nil else { return }
        if !goesOn {
            hearing.earlyStarts = 0
            hearing.page = nil
            hearing.pointed = CGEvent(source: nil).map {
                PointedAt(x: $0.location.x, y: $0.location.y, app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "")
            }
        }
        Task { [weak self] in
            let busy = await Task.detached(priority: .userInitiated) { MicrophoneUse.byAnotherApp() }.value
            guard let self, hearing.number == number else { return }
            hearing.inCall = busy
        }
        // During a task the page belongs to the task.
        guard !goesOn, !working, sharing, permissions.accessibility else { return }
        Task { [weak self] in await self?.readAround(number) }
    }

    private func readAround(_ number: Int) async {
        guard let browser = await web.look().page else {
            guard let at = hearing.pointed, hearing.number == number else { return }
            let point = CGPoint(x: at.x, y: at.y)
            let there = await Task.detached(priority: .userInitiated) { AccessibilityService.elementSummaryAt(cgPoint: point) }.value
            guard hearing.number == number, let there, !there.isEmpty else { return }
            let parts = there.split(separator: " ", maxSplits: 1).map(String.init)
            hearing.pointed?.element = PointedAt.Element(role: parts[0], name: parts.count > 1 ? String(parts[1].prefix(200)) : "")
            return
        }
        // The same length as most requests read, so that the read for the request only brings what changed.
        guard let page = try? await browser.read(textChars: 4_000), hearing.number == number else { return }
        hearing.page = page
        if let at = hearing.pointed, let element = page.element(under: at) { hearing.pointed?.element = PointedAt.Element(id: element.id, role: element.role, name: element.name) }
        let tabs = (try? await browser.tabList())?.open.map(\.title) ?? []
        guard hearing.number == number else { return }
        let known = hearing.names
        let names = await Task.detached(priority: .userInitiated) {
            let titles = tabs.flatMap { title in title.components(separatedBy: " - ").flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "|\u{2013}\u{2014}\u{00B7}:")) } }
            return known.with(page: titles + page.elements.filter { ["link", "button", "tab", "menuitem"].contains($0.role) }.map(\.name))
        }.value
        if hearing.number == number { hearing.names = names }
    }

    /// The apps on this Mac and the sites that were opened before.
    func learnNames() {
        guard hearing.names.own.isEmpty, web.practice == nil else { return }
        let sites = Array(WebPages.savedPlaces.keys)
        Task { [weak self] in
            let (names, installed) = await Task.detached(priority: .utility) {
                let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications",
                               NSHomeDirectory() + "/Applications/Chrome Apps.localized"]
                let apps = folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
                return (HeardNames(own: apps + sites), AppNames(apps))
            }.value
            guard let self, hearing.names.own.isEmpty else { return }
            hearing.names = names
            hearing.apps = installed
        }
    }

    /// "Stop", while it is still being said. Never on a sound alone, and never as an answer to a question.
    func stopsEarly(_ text: String, paused: Bool) -> Bool {
        guard working, pendingConfirmation == nil, Spoken.stopsEarly(text, paused: paused) else { return false }
        dropHeldWords()
        stopTaskKeepListening()
        return true
    }

    /// Whether a part of a sentence may start something. During a call only words that name the app.
    func mayStartEarly(_ text: String) -> Bool { working || !hearing.inCall || wasCalled || MeantForMe.judge(text, exact: false, inCall: true) == .clear }

    /// The first short pause. When these are all the words, the quick model has had a head start by the time that is certain.
    /// It reads the page and asks. Nothing is done with the answer until then, see `EarlyAnswer`.
    func getReady(_ text: String) {
        guard !working, pendingConfirmation == nil, !needsConsent, pendingVisionInstruction == nil, unreadClips.isEmpty, begun.isEmpty, sharing,
              permissions.screenRecording, permissions.accessibility, hearing.earlyStarts < HearingState.mostEarlyStarts, mayStartEarly(text) else { return }
        let whole = TurnTaking.join(heldWords, text)
        // Half a sentence, a remark, or something that needs no model.
        guard Patience.quick.extraWaitMs(after: whole, speaking: spokenLanguages) == 0, !TurnTaking.goesOn(whole), TaskListener.sure(whole) == nil,
              HeadStart.parts(whole, knows: knowsName) == nil, web.results(for: whole) == nil, let model = web.quickModel() else { return }
        // Exactly what `release` and `send` make of these words.
        let request = scrolling.meant(TurnTaking.withoutLead(whole))
        guard OpenRequest.visit(request).map({ web.places.knowsWhole($0.name) }) != true, OpenRequest.parse(request) == nil,
              wasCalled || MeantForMe.judge(request, exact: false, answering: conversation.askedSomething, inCall: hearing.inCall, recent: conversation.acceptsFollowUp()) == .clear else { return }
        var next = conversation
        let id = next.begin(request, said: request)
        let talk = next
        hearing.earlyJob?.cancel()
        let ticket = hearing.early.begin()
        let pointed = hearing.pointed
        hearing.earlyJob = Task { [weak self] in
            guard let self else { return }
            let look = await web.look()
            guard !Task.isCancelled, !working, look.canRead, LaneRouter.route(request, in: look.context).lane == .page,
                  let lane = pageLane(look, token: generation, timer: nil),
                  let ahead = await lane.ahead(request, talk: talk, id: id, unclear: false, pointed: pointed), !Task.isCancelled else { return }
            hearing.page = ahead.page
            hearing.earlyStarts += 1
            hearing.early.ask(ahead.prompt, model, ticket: ticket)
        }
    }

    /// It ignored this within the last minute, and here it is again.
    func saysAgain(_ text: String) -> Bool {
        guard !hearing.inCall, let (before, at) = hearing.ignored, MonotonicClock.nowMs() - at < 60_000 else { return false }
        return MeantForMe.saysAgain(text, after: before)
    }

    /// It was for somebody else. Nothing is done, and nothing is kept of it.
    func wasNotForMe(_ text: String, talk: Int, token: Int, timer: RequestTimer) async {
        conversation.drop(talk)
        if !hearing.inCall { hearing.ignored = (text, MonotonicClock.nowMs()) }
        timer.route(Route(.page, .notForMe))
        web.record(timer.finish(.stopped))
        state = isListening ? .listening(partialTranscript: "") : .idle
        // Beside its words, for a moment. Without it nobody could tell that it was heard, and a line of its own about every sentence between two people would be worse.
        heardBecame(.ignored, text)
        await startNext(after: token)
    }

    /// For the agent that looks at the screen: where the pointer was when they began to speak. By now it may be elsewhere.
    /// Without the thing's name, because that is a page's own text.
    func pointedWords() -> String? {
        guard let at = pointed, PointedAt.isMeant(in: ownWords) else { return nil }
        let screen = CGDisplayBounds(Self.pointerDisplayID ?? CGMainDisplayID())
        guard screen.width > 0, screen.contains(CGPoint(x: at.x, y: at.y)) else { return nil }
        let across = Int((at.x - screen.minX) / screen.width * 100), down = Int((at.y - screen.minY) / screen.height * 100)
        return "When they began to speak, the pointer was \(across)% from the left and \(down)% from the top of the screen. Words like \"this\", \"that\" and \"here\" mean what was there."
    }

    /// What the pointer was on, for whoever does the request.
    func knowPointed(_ page: PageSnapshot?) {
        guard let at = pointed, at.element == nil, let element = page?.element(under: at) else { return }
        pointed?.element = PointedAt.Element(id: element.id, role: element.role, name: element.name)
    }
}
