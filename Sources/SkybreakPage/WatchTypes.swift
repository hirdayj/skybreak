import CloudglideCore
import Foundation

/// A short stretch of a watch: a small function looks at the page again and again, as fast as the page allows, and says what
/// to do now. The app asks for one stretch after the other, so a stop or new words end it within a moment. See docs/watch.md.
public struct WatchStretch: Sendable, Equatable {
    public var code: String
    /// The site it stays on.
    public var host: String
    /// What it remembers from the stretch before, as JSON.
    public var memory: String?
    /// The thing it did last, so that it isn't done twice.
    public var sign: String?
    /// What may be clicked or pressed without asking the app again.
    public var allowed: [String]
    public var times: Int?
    public var forMs: Int
    /// Nothing has happened for a while, so it may look less often.
    public var slow: Bool

    public init(code: String, host: String, memory: String? = nil, sign: String? = nil, allowed: [String] = [], times: Int? = nil, forMs: Int = 500, slow: Bool = false) {
        self.code = code
        self.host = host
        self.memory = memory
        self.sign = sign
        self.allowed = allowed
        self.times = times
        self.forMs = forMs
        self.slow = slow
    }
}

/// How a stretch ended. All of it can hold a page's words.
public struct WatchAnswer: Codable, Sendable, Equatable {
    /// What it would click or press, read from the page by our own code. The app decides, and nothing has been done yet.
    public struct Wish: Codable, Sendable, Equatable {
        public var id: String
        /// "click", "press", "keys" or "open" (an address on the same site, in `name`).
        public var kind: String
        public var key: String?
        public var role: String?
        public var name: String?
        public var context: String?
        public var submits: Bool?
        public var form: String?
        public var multiline: Bool?
        public var field: Bool?

        public init(id: String, kind: String, key: String? = nil, role: String? = nil, name: String? = nil, context: String? = nil, submits: Bool? = nil, form: String? = nil, multiline: Bool? = nil, field: Bool? = nil) {
            self.id = id
            self.kind = kind
            self.key = key
            self.role = role
            self.name = name
            self.context = context
            self.submits = submits
            self.form = form
            self.multiline = multiline
            self.field = field
        }
    }

    public var acted: Int
    /// How often it gave back what was done already.
    public var same: Int?
    public var memory: String?
    public var sign: String?
    public var done: Bool?
    public var value: String?
    public var ask: Wish?
    /// It did as much as it was allowed to.
    public var enough: Bool?
    /// The page went on to another site.
    public var moved: Bool?
    public var error: String?
    /// Something didn't work so far. It may still.
    public var trouble: String?
    /// Rows it took along, as a JSON list.
    public var taken: String?
    /// "page 4 of 31"
    public var progress: String?

    public init(acted: Int = 0, same: Int? = nil, memory: String? = nil, sign: String? = nil, done: Bool? = nil, value: String? = nil, ask: Wish? = nil,
                enough: Bool? = nil, moved: Bool? = nil, error: String? = nil, trouble: String? = nil, taken: String? = nil, progress: String? = nil) {
        self.acted = acted
        self.same = same
        self.memory = memory
        self.sign = sign
        self.done = done
        self.value = value
        self.ask = ask
        self.enough = enough
        self.moved = moved
        self.error = error
        self.trouble = trouble
        self.taken = taken
        self.progress = progress
    }
}

extension PageRisk {
    /// What a watch would do. The same rules as for a step, with what only a watch meets: an area without a button, a
    /// drawing, and keys that go to the page itself.
    func assess(_ wish: WatchAnswer.Wish, on page: PageSnapshot, request: String) -> SafetyAssessment {
        let thing = PageElement(id: "watched", role: wish.role ?? "", name: wish.name ?? "", focused: wish.kind == "click" ? nil : true, multiline: wish.multiline,
                                context: wish.context, submits: wish.submits, form: wish.form)
        let known = wish.role?.isEmpty == false
        // What is written in a form still counts, but the cursor is where the page says it is now.
        let seen = PageSnapshot(tabID: page.tabID, docID: page.docID, url: page.url, title: page.title, elements: page.elements.map { element in
            var element = element
            if wish.kind != "click" { element.focused = nil }
            return element
        } + (known ? [thing] : []))
        switch wish.kind {
        case "click":
            switch wish.role {
            case "drawing": return SafetyAssessment(tier: .consequential, reason: "This part of the page is one picture, so I can't tell what a click there does.")
            case "area", "", nil:
                // Not a button. A few words can still be a made-up one.
                let words = Self.words(wish.name ?? "")
                guard !words.isEmpty, words.count <= 8 else { return SafetyAssessment(tier: .reversible, reason: "Clicks on the page.") }
                let named = PageElement(id: "watched", role: "tab", name: wish.name ?? "", context: wish.context)
                return assess(.click(id: "watched"), on: PageSnapshot(tabID: page.tabID, docID: page.docID, url: page.url, title: page.title, elements: [named]), request: request)
            default: return assess(.click(id: "watched"), on: seen, request: request)
            }
        case "open":
            // An address does what it says, like a button: "/items/3/delete" does something, "/items/3" shows it.
            guard let parts = URLComponents(string: wish.name ?? "") else { return SafetyAssessment(tier: .forbidden, reason: "That is not a web address.") }
            let last = parts.path.split(separator: "/").last.map(String.init) ?? "", does = (parts.queryItems ?? []).filter { ["action", "do", "cmd", "op", "mode"].contains($0.name.lowercased()) }.compactMap(\.value)
            guard !Self.words(([last] + does).joined(separator: " ")).isEmpty else { return SafetyAssessment(tier: .reversible, reason: "Opens a page.") }
            let named = PageElement(id: "watched", role: "link", name: ([last] + does).joined(separator: " ").replacingOccurrences(of: "-", with: " "))
            return assess(.click(id: "watched"), on: PageSnapshot(tabID: page.tabID, docID: page.docID, url: page.url, title: page.title, elements: [named]), request: request)
        case "press": return assess(.press(key: wish.key == "space" ? "Space" : "Enter"), on: seen, request: request)
        case "keys" where thing.isTextField: return SafetyAssessment(tier: .reversible, reason: "Types in a field.")
        default: return SafetyAssessment(tier: .consequential, reason: "These keys go to the page itself, where a single letter can do something.")
        }
    }
}
