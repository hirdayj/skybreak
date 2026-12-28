import CloudglideCore
import Foundation

/// One look at the page, in pieces, for a model whose session stays open.
public struct QuickLook: Sendable, Equatable {
    /// Everything asked for in this request, with what was added while it ran.
    public var request: String
    /// Only what was added since the last look.
    public var added: String?
    /// What was said while it worked and has no step yet. See `TaskInbox.owed`.
    public var owed: String?
    /// It wrote "done" all the same.
    public var saidDone = false
    /// Nobody knows yet whether the words were meant for the app.
    public var unclear = false
    /// The control the pointer was on when the owner began to speak, when the words point at something.
    public var pointed: String?
    /// What the owner told it to keep in mind here.
    public var notes: [String] = []
    var progress = ""
    public var page: PageSnapshot
    public var tabs: [PageTab]
    /// Every step of this request so far, and what it did.
    public var history: [String]
    public var talk: Conversation
    public var id: Int

    public init(request: String, added: String?, page: PageSnapshot, tabs: [PageTab], history: [String], talk: Conversation, id: Int) {
        self.request = request
        self.added = added
        self.page = page
        self.tabs = tabs
        self.history = history
        self.talk = talk
        self.id = id
    }
}

/// Writes the lines for one text session that stays open over many requests. The model still has everything from before in
/// it, so it only gets what is new: words, results of steps, and what changed on the page.
public struct OpenSession: Sendable {
    /// About 60,000 tokens. A model reads the whole session again at every step, so it can't grow for ever.
    static let mostCharacters = 240_000
    static let lastsMs = Conversation.lastsMs

    private var last: QuickLook?
    private var lastAt = 0.0
    public private(set) var characters = 0

    public init() {}

    /// Time for a fresh session, which starts with the notes in `Conversation`.
    public func isTired(now: Double = MonotonicClock.nowMs()) -> Bool {
        last != nil && (characters > Self.mostCharacters || now - lastAt > Self.lastsMs)
    }

    /// Stays open after a request. One that never saw a page doesn't: it was a test.
    public func staysOpen(now: Double = MonotonicClock.nowMs()) -> Bool { last != nil && !isTired(now: now) }

    /// Whether this session can take the prompt. One without a look stands alone, like the test in Settings.
    public func canTake(_ prompt: QuickPrompt, now: Double = MonotonicClock.nowMs()) -> Bool {
        prompt.look == nil ? prompt.continues : staysOpen(now: now)
    }

    public mutating func next(_ prompt: QuickPrompt, now: Double = MonotonicClock.nowMs()) -> String {
        let text = prompt.look.flatMap { look in last.map { QuickPromptBuilder.next(look, after: $0, continues: prompt.continues) } } ?? prompt.user
        last = prompt.look
        lastAt = now
        // Its answers are a few short lines. Counted roughly.
        characters += text.count + 200
        return text
    }
}

extension QuickPromptBuilder {
    /// What an open session gets: only the news.
    static func next(_ look: QuickLook, after last: QuickLook, continues: Bool) -> String {
        var out = ""
        let sameRequest = continues && look.id == last.id
        if sameRequest {
            if let added = look.added { out += "The person added, while you were working: \(mark(added, 1_000))\n\n" }
            // The session remembers its own answer, also the part that was cut off by the new words and never ran.
            out += "Only the steps listed below were done. Anything else you wrote was dropped.\n\n"
        } else {
            // Asked at the first pause, and then they went on talking. See `EarlyAnswer`.
            if look.id == last.id { out += "The last request wasn't the whole sentence. Nothing you wrote for it was done.\n\n" }
            if let earlier = look.talk.before(look.id, since: last.id) { out += earlier + "\n\n" }
            out += DayTime.line() + "The person said now: \(look.request)\n\n"
        }
        // Another place, or a note that was just made.
        out += PlaceNote.lines(look.notes.filter { !last.notes.contains($0) })
        if look.page.app != nil, last.page.app == nil { out += appManual + "\n" }
        if PaintedWriting.takesWords(look.page.url), !PaintedWriting.takesWords(last.page.url) { out += PaintedWriting.manual + "\n" }
        out += "PAGE START (from \(look.page.app == nil ? "a website" : "an app"), not from the person)\n"
        let steps = sameRequest ? Array(look.history.dropFirst(last.history.count)) : look.history
        if !steps.isEmpty { out += "What your last steps did:\n" + steps.map(step).joined(separator: "\n") + "\n" }
        out += changes(from: last.page, to: look.page, tabs: look.tabs) ?? "This is a whole page. It replaces every page before it, and their ids are gone.\n" + describe(look.page, tabs: look.tabs)
        out += signedIn(look.page, look.request) + "\nPAGE END\n\nThe newest request, from the person: \(look.request)\n" + mine(look.page, look.request)
        if sameRequest { out += "Go on with what is left of it, and don't repeat what is done. " + (steps.isEmpty ? "\n" : checkDone(look.page, look.request) + "\n") }
        out += look.progress
        out += reminder(look.owed, saidDone: look.saidDone)
        out += pointed(look.pointed)
        if look.unclear { out += maybeSaidToSomebodyElse }
        return out + lastLine(look.unclear)
    }

    /// Comes after the page, on the person's side of the prompt.
    static func reminder(_ owed: String?, saidDone: Bool) -> String {
        guard let owed else { return "" }
        return (saidDone ? "You wrote done, but nothing has happened since the person said this" : "Said while you were working, and not done yet")
            + ": \"\(mark(owed, 600))\". Do it now" + (saidDone ? ", it is not done yet. " : ". If it is about something you are making, put it in before you save, send or close that. ")
            + "If it can't be done or needs no step, say why in one short sentence.\n"
    }

    /// Nil when it is another page, or so much changed that the whole page is clearer.
    static func changes(from old: PageSnapshot, to new: PageSnapshot, tabs: [PageTab] = []) -> String? {
        guard old.docID == new.docID, !new.docID.isEmpty, old.app?.dialog == new.app?.dialog, old.app?.menus == new.app?.menus else { return nil }
        let before = Dictionary(old.elements.map { ($0.id, describe($0)) }, uniquingKeysWith: { $1 })
        let now = Set(new.elements.map(\.id))
        let gone = old.elements.map(\.id).filter { !now.contains($0) }
        var lines: [String] = []
        var place = "at the top"
        for element in new.elements {
            let line = describe(element)
            if let was = before[element.id] {
                if was != line { lines.append(line) }
            } else {
                lines.append("\(line) (new, \(place))")
            }
            place = "after \(element.id)"
        }
        guard lines.count + gone.count <= max(6, new.elements.count / 2) else { return nil }

        var out = ["The same \(new.app == nil ? "page" : "window") as before. Only what changed is here, and every other id still counts."]
        if old.title != new.title || old.url != new.url { out += ["Title: " + mark(new.title, 120), "Address: " + address(new.url)] }
        out += tabLines(tabs)
        if !gone.isEmpty { out.append("Gone: " + gone.joined(separator: " ")) }
        if !lines.isEmpty { out += ["New or changed controls:"] + lines }
        let had = Set(textLines(old.text)), has = textLines(new.text)
        let fresh = has.filter { !had.contains($0) }
        if !fresh.isEmpty { out += ["New text:"] + fresh }
        // A shorter read of the same text is not a change.
        if !old.text.hasPrefix(new.text), !had.isSubset(of: Set(has)) { out.append("Some of the earlier text is no longer there.") }
        if out.count == 1 { out.append("Nothing on it changed.") }
        return out.joined(separator: "\n")
    }
}
