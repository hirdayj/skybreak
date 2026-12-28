import CloudglideCore
import Foundation

/// What the last request changed, and how it was before. "Undo that" puts it back, step by step, the last one first.
/// Only what can really be put back is in here: a field, a choice, a tick, a tab. What was sent, paid or deleted can't be,
/// and then it says so.
public actor UndoBook {
    struct Thing: Sendable, Equatable {
        var id: String
        var role: String
        var name: String
        var context: String?
    }
    enum Change: Sendable, Equatable {
        /// `had` is what was in it, `put` what it has now.
        case field(Thing, had: String, put: String)
        case choice(Thing, had: String, put: String)
        case tick(Thing, had: Bool)
        /// Another tab came to the front.
        case front(was: Int)
        case opened(Int)
        case closed
        case tabs([Int], TabChange)
        case moved(SmallStep.Place)
        /// It went out or is gone, and can't be put back.
        case final
        /// It changed something, and what it was before isn't known. The app itself may still have an Undo.
        case other
    }
    struct Step: Sendable, Equatable {
        var label: String
        var change: Change
        /// The page or window it was in.
        var tab: Int
        var doc: String
    }

    static let most = 300
    private var request = 0
    private var steps: [Step] = []

    public init() {}

    /// A new request. Only the last one that changed something can be undone.
    public func begin(_ id: Int) { request = id }
    private var filledBy = 0

    func add(_ step: Step) {
        if filledBy != request { steps = []; filledBy = request }
        if steps.count < Self.most { steps.append(step) }
    }
    /// It gives them away, so that a second "undo that" doesn't do it again.
    func take() -> [Step] { defer { steps = [] }; return steps }
    var knows: Bool { steps.contains { $0.change != .other } }
    public func forget() { steps = [] }

    /// "Undo that", in the words people use. "Undo the bold" is something else.
    public static func isAsked(_ request: String) -> Bool {
        let words = PageRisk.words(request).filter { !["please", "no", "oh", "wait", "hey", "skybreak", "just", "everything", "all"].contains($0) }.joined(separator: " ")
        return ["undo", "undo that", "undo it", "undo this", "undo what you did", "undo your changes", "undo what you just did", "take that back", "take it back", "put it back", "put that back", "put it back how it was",
                "put it back the way it was", "change it back", "change that back", "revert that", "revert it", "deshaz eso", "deshazlo", "deshacer", "déjalo como estaba", "rückgängig", "mach das rückgängig", "mach es rückgängig",
                "annule ça", "annule cela", "annulla", "desfaz isso"].contains(words)
    }

    /// What a step changes, seen before it is done. Nil when there is nothing to put back, such as scrolling.
    static func change(_ action: PageAction, on page: PageSnapshot, sends: Bool) -> Change? {
        func thing(_ id: String) -> (Thing, PageElement)? {
            page.element(id).map { (Thing(id: id, role: $0.role, name: $0.name, context: $0.context), $0) }
        }
        switch action {
        case .type(let id, let text):
            guard let (thing, element) = thing(id), !element.role.isEmpty else { return .other }
            let had = element.value ?? ""
            // A long text is only known by its start.
            return had.count >= 200 || element.multiline == true && !had.isEmpty ? .other : .field(thing, had: had, put: text)
        case .select(let id, let option):
            guard let (thing, element) = thing(id), let had = element.value, !had.isEmpty else { return .other }
            return .choice(thing, had: had, put: option)
        case .click(let id):
            if sends { return .final }
            guard let (thing, element) = thing(id), ["checkbox", "switch"].contains(element.role) else { return .other }
            return .tick(thing, had: element.selected ?? false)
        case .small(.moveTab(let place)): return place == .left ? .moved(.right) : place == .right ? .moved(.left) : .final
        case .press(let key) where ["Up", "Down", "PageUp", "PageDown", "Tab", "Escape"].contains(key): return nil
        case .press, .inApp(.keys), .inApp(.menu), .doubleClick, .drag, .upload, .small(.keys): return sends ? .final : .other
        default: return nil
        }
    }

    static func opposite(_ change: TabChange) -> TabChange? {
        switch change {
        case .pin: return .unpin
        case .unpin: return .pin
        case .mute: return .unmute
        case .unmute: return .mute
        case .group: return .ungroup
        default: return nil
        }
    }
}

extension BrowserHands {
    /// Puts back what `book` knows. Each thing is looked for and read first: what somebody changed since then stays as it is.
    public func putBack(_ book: UndoBook) async -> PageLaneResult? {
        // Nothing here that can go back, and nothing that went out: then the app's own Undo is the better one.
        guard await book.knows else { return nil }
        let steps = await book.take()
        puttingBack = true
        defer { puttingBack = false }
        var done: [String] = [], left: [String] = []
        for step in steps.reversed() {
            if Task.isCancelled { return .stopped }
            switch await putBack(step) {
            case .did(_, let label): done.append(label)
            case .stopped: return .stopped
            case .notAllowed: return .refused(steps: done)
            case .sensitive: return .ended(PageLane.sensitiveLine, steps: done)
            default: left.append(step.label)
            }
        }
        guard !left.isEmpty else { return .worked(answer: nil, steps: done) }
        let what = left.reversed().prefix(3).joined(separator: ", ") + (left.count > 3 ? " and \(left.count - 3) more" : "")
        return done.isEmpty ? .ended("I can't take that back: \(what).", steps: []) : .worked(answer: "I put back what I could. This stays as it is: \(what).", steps: done)
    }

    private func putBack(_ step: UndoBook.Step) async -> Taken {
        func same(_ thing: UndoBook.Thing, on page: PageSnapshot) -> PageElement? {
            func fits(_ element: PageElement) -> Bool { element.role == thing.role && element.name == thing.name }
            if page.docID == step.doc, let element = page.element(thing.id), fits(element) { return element }
            let all = page.elements.filter { fits($0) && $0.context == thing.context }
            return all.count == 1 ? all[0] : nil
        }
        func its(_ thing: UndoBook.Thing) async -> (PageSnapshot, PageElement)? {
            if var page = try? await look(textChars: 0, first: true) {
                if page.tabID != step.tab, step.tab != -1 {
                    guard case .did = await take(.switchTab(step.tab), on: page), let there = try? await look(textChars: 0, first: true) else { return nil }
                    page = there
                }
                return same(thing, on: page).map { (page, $0) }
            }
            return nil
        }
        func plain(_ text: String?) -> String { (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
        switch step.change {
        case .field(let thing, let had, let put):
            guard let (page, now) = await its(thing), plain(now.value) == plain(put) || put.count >= 200 && plain(put).hasPrefix(plain(now.value)) else { return .stale }
            return await take(.type(id: now.id, text: had), on: page)
        case .choice(let thing, let had, let put):
            guard let (page, now) = await its(thing), plain(now.value) == plain(put) else { return .stale }
            return await take(.select(id: now.id, option: had), on: page)
        case .tick(let thing, let had):
            guard let (page, now) = await its(thing), (now.selected ?? false) != had else { return .stale }
            return await take(.click(id: now.id), on: page)
        case .front(let was): return await take(.switchTab(was), on: PageLane.nowhere)
        case .opened(let id):
            hear("close the tab you opened")
            return await take(.closeTab(id), on: PageLane.nowhere)
        case .closed: return await take(.reopenTabs, on: PageLane.nowhere)
        case .tabs(let ids, let change): return await take(.changeTabs(ids, change), on: PageLane.nowhere)
        case .moved(let place): return await take(.small(.moveTab(place)), on: PageLane.nowhere)
        case .final, .other: return .stale
        }
    }
}
