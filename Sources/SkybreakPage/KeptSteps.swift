import Foundation

/// Steps that worked, for a site and a kind of request, so that the second time needs no model.
///
/// "Search for blue mugs" becomes "search for ...", and "blue mugs" is a blank that the next request fills. Nothing a page or
/// the owner said is kept: words and names of buttons are stored as numbers made with a salt, which are only good for
/// comparing. A script that worked is only remembered until Skybreak quits, because it can hold words.
/// The idea is from Freefall's routines (MIT, see THIRD_PARTY.md). The code is not.
public final class KeptSteps: @unchecked Sendable {
    struct Step: Codable, Sendable, Equatable {
        enum Kind: String, Codable, Sendable { case click, doubleClick, hover, type, select, press, scroll, search, open }
        var kind: Kind
        /// The site it was on.
        var place: String
        var role: String?
        var name: String?
        /// The row or card, when several things share a name.
        var row: String?
        /// Whether it was ticked or open. A second click would undo it.
        var state: String?
        /// Which blank it types, searches for or chooses.
        var blank: Int?
        /// A key, a direction, an option or a front page's address.
        var detail: String?
    }
    struct Routine: Codable, Sendable, Equatable {
        var site: String
        /// The request, word by word. "*0" is the first blank.
        var pattern: [String]
        var steps: [Step]
    }
    /// One way to do a request again.
    struct Plan: Sendable, Equatable {
        var routine: Routine?
        var steps: [Step] = []
        var words: [String] = []
        var script: String?
    }
    /// A step that worked, and what it was done to.
    struct Made: Sendable {
        var action: PageAction
        var page: PageSnapshot
    }

    private struct Book: Codable {
        var salt: UInt64
        var routines: [Routine]
    }
    private struct Loose {
        var site: String
        var request: [String]
        var script: String
    }

    private static func empty() -> Book { Book(salt: UInt64.random(in: 1...UInt64(Int64.max)), routines: []) }

    static let most = 200, mostLikeIt = 3, mostSteps = 12
    private let lock = NSLock()
    private var book: Book
    private var loose: [Loose] = []
    private let save: @Sendable (Data?) -> Void

    /// `known`: what `save` was given the last time.
    public init(known: Data? = nil, save: @escaping @Sendable (Data?) -> Void = { _ in }) {
        book = known.flatMap { try? JSONDecoder().decode(Book.self, from: $0) } ?? Self.empty()
        self.save = save
    }

    public var count: Int { lock.withLock { book.routines.count + loose.count } }

    /// "Forget all".
    public func clear() {
        lock.withLock {
            book = Self.empty()
            loose = []
        }
        save(nil)
    }

    private func write() {
        let data = lock.withLock { try? JSONEncoder().encode(book) }
        save(data)
    }

    // MARK: Learning

    /// A script, and the site it began on. Empty when it was only about tabs.
    struct Script: Sendable {
        var site: String
        var code: String
    }

    /// Only what can be done again in the same way. `script`: the whole request was one script.
    func learn(_ request: String, _ made: [Made], script: Script? = nil) {
        let words = Self.tokens(request)
        guard !words.isEmpty, words.count <= 30, !words.contains(where: { Self.relative.contains($0.word) && !(script != nil && Self.whole.contains($0.word)) }) else { return }
        if let script {
            let said = words.map(\.word)
            guard made.isEmpty, Self.isGeneral(script.code, said: said) else { return }
            lock.withLock {
                loose.removeAll { $0.site == script.site && $0.request == said }
                loose.append(Loose(site: script.site, request: said, script: script.code))
                if loose.count > 50 { loose.removeFirst() }
            }
            return
        }
        guard let first = made.first, made.count <= Self.mostSteps else { return }
        var blanks: [Range<Int>] = []
        var steps: [Step] = []
        for one in made {
            guard let step = keep(one, of: request, words, &blanks) else { return }
            steps.append(step)
        }
        // Two blanks side by side can't be told apart the next time.
        let sorted = blanks.sorted { $0.lowerBound < $1.lowerBound }
        guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.upperBound < $1.lowerBound }) else { return }
        var pattern: [String] = []
        for index in words.indices {
            if let blank = blanks.firstIndex(where: { $0.contains(index) }) {
                if blanks[blank].lowerBound == index { pattern.append("*\(blank)") }
            } else { pattern.append(number(words[index].word)) }
        }
        guard pattern.contains(where: { !$0.hasPrefix("*") }) else { return }
        let routine = Routine(site: first.page.home, pattern: pattern, steps: steps)
        lock.withLock {
            func alike(_ other: Routine) -> Bool { other.site == routine.site && other.pattern == routine.pattern }
            // The same from the same start: the new way is the better one.
            book.routines.removeAll { alike($0) && $0.steps.first == routine.steps.first }
            while book.routines.filter(alike).count >= Self.mostLikeIt, let oldest = book.routines.firstIndex(where: alike) { book.routines.remove(at: oldest) }
            book.routines.append(routine)
            if book.routines.count > Self.most { book.routines.removeFirst() }
        }
        write()
    }

    private func keep(_ made: Made, of request: String, _ words: [Token], _ blanks: inout [Range<Int>]) -> Step? {
        let page = made.page
        func step(_ kind: Step.Kind, on id: String? = nil, blank: Int? = nil, detail: String? = nil) -> Step? {
            var out = Step(kind: kind, place: number(page.home), blank: blank, detail: detail)
            guard let id else { return out }
            guard let element = page.element(id), !PageRisk.words(element.name).isEmpty else { return nil }
            out.role = element.role
            out.name = number(element.name)
            if page.elements.filter({ $0.role == element.role && $0.name == element.name }).count > 1 {
                guard let row = element.context, !row.isEmpty else { return nil }
                out.row = number(row)
            }
            if !element.isTextField { out.state = state(of: element) }
            return out
        }
        /// Which words of the request this is. Nil when it is none of them, or not certain.
        func blank(_ text: String) -> Int? {
            let wanted = Self.tokens(text).map(\.word)
            guard !wanted.isEmpty, wanted.count <= words.count else { return nil }
            let hits = (0...(words.count - wanted.count)).filter { start in zip(words[start...], wanted).allSatisfy { $0.word == $1 } }
            guard hits.count == 1 else { return nil }
            let range = hits[0]..<(hits[0] + wanted.count)
            // Exactly as it was said, also between the words.
            guard Self.plain(Self.text(request, words[range])) == Self.plain(text) else { return nil }
            if let same = blanks.firstIndex(of: range) { return same }
            guard !blanks.contains(where: { $0.overlaps(range) }) else { return nil }
            blanks.append(range)
            return blanks.count - 1
        }
        switch made.action {
        case .click(let id): return step(.click, on: id)
        case .doubleClick(let id): return step(.doubleClick, on: id)
        case .hover(let id): return step(.hover, on: id)
        case .type(let id, let text): return blank(text).flatMap { step(.type, on: id, blank: $0) }
        case .search(let text): return blank(text).flatMap { step(.search, blank: $0) }
        case .select(let id, let option): return step(.select, on: id, detail: number(option))
        case .press(let key):
            guard key == "Enter" || key == "Space" else { return step(.press, detail: key) }
            return page.elements.first { $0.focused == true }.flatMap { step(.press, on: $0.id, detail: key) }
        case .scroll(let dx, let dy): return step(.scroll, detail: "\(Int(dx)) \(Int(dy))")
        case .open(let url):
            // A front page only. Anything longer can hold words, or be an address of its own each time.
            guard let parts = URLComponents(string: url), parts.path.count <= 1, (parts.query ?? "").isEmpty, parts.fragment == nil else { return nil }
            return step(.open, detail: url)
        default: return nil
        }
    }

    /// A script finds all of them anew. Single steps would only do the ones from the last time.
    private static let whole: Set<String> = ["all", "every", "each"]

    /// The same script does the same job the next time. One with the number of a tab or a control in it doesn't, one that goes
    /// on with an earlier one doesn't, and what it says itself was true then.
    static func isGeneral(_ script: String, said: [String]) -> Bool {
        guard script.count <= 4_000, script.range(of: #"\b(?:say|goOn|kept|hold|pasteHeld)\s*\("#, options: .regularExpression) == nil, script.range(of: #"\be\d+\b"#, options: .regularExpression) == nil else { return false }
        let rest = script.replacingOccurrences(of: #"\b(?:seconds|times|most)\s*:\s*\d+|\[\d\]"#, with: " ", options: .regularExpression)
        return PageRisk.words(rest).allSatisfy { Int($0) == nil || said.contains($0) }
    }

    // MARK: Doing it again

    /// Before anything is read: whether it is worth looking at all.
    func mayFit(_ request: String) -> Bool {
        let words = Self.tokens(request)
        guard !words.isEmpty, words.count <= 40 else { return false }
        let (routines, scripts) = lock.withLock { (book.routines, loose) }
        let said = words.map(\.word), numbers = said.map(number)
        return scripts.contains { $0.request == said } || routines.contains { fill($0.pattern, with: words, numbers, of: request) != nil }
    }

    func plans(for request: String, on host: String) -> [Plan] {
        let words = Self.tokens(request)
        let said = words.map(\.word), numbers = said.map(number)
        let (routines, scripts) = lock.withLock { (book.routines, loose) }
        let steps = routines.reversed().compactMap { routine -> Plan? in
            guard routine.site == host, let filled = fill(routine.pattern, with: words, numbers, of: request) else { return nil }
            return Plan(routine: routine, steps: routine.steps, words: filled)
        }
        return steps + scripts.filter { ($0.site.isEmpty || $0.site == host) && $0.request == said }.map { Plan(script: $0.script) }
    }

    /// It doesn't fit any more.
    func forget(_ plan: Plan) {
        lock.withLock {
            if let routine = plan.routine { book.routines.removeAll { $0 == routine } }
            if let script = plan.script { loose.removeAll { $0.script == script } }
        }
        if plan.routine != nil { write() }
    }

    /// The step on this page, or nil when the thing isn't there, isn't the only one, or is in another state by now.
    func action(for step: Step, _ words: [String], on page: PageSnapshot) -> PageAction? {
        guard step.place == number(page.home) else { return nil }
        let text = step.blank.flatMap { $0 < words.count ? words[$0] : nil }
        var target: PageElement?
        if let name = step.name {
            let same = page.elements.filter { element in
                guard element.role == step.role, element.disabled != true, number(element.name) == name else { return false }
                guard let row = step.row else { return true }
                return number(element.context ?? "") == row
            }
            guard same.count == 1, step.state == nil || step.state == state(of: same[0]) else { return nil }
            target = same[0]
        }
        switch step.kind {
        case .click: return target.map { .click(id: $0.id) }
        case .doubleClick: return target.map { .doubleClick(id: $0.id) }
        case .hover: return target.map { .hover(id: $0.id) }
        case .type:
            guard let target, let text else { return nil }
            return .type(id: target.id, text: text)
        case .select:
            guard let target, let option = target.options?.first(where: { number($0) == step.detail }) else { return nil }
            return .select(id: target.id, option: option)
        case .search: return text.map { .search($0) }
        case .open: return step.detail.flatMap(ActionParser.webAddress).map { .open(url: $0) }
        case .press:
            guard let key = step.detail else { return nil }
            // The cursor has to be where it was.
            if step.name != nil, target?.focused != true { return nil }
            return .press(key: key)
        case .scroll:
            let way = (step.detail ?? "").split(separator: " ").compactMap { Double($0) }
            return way.count == 2 ? .scroll(dx: way[0], dy: way[1]) : nil
        }
    }

    // MARK: Words

    struct Token: Sendable {
        var word: String
        var range: Range<String.Index>
    }

    static func tokens(_ text: String) -> [Token] {
        var out: [Token] = []
        var start: String.Index?
        func close(_ end: String.Index) {
            guard let from = start else { return }
            start = nil
            let word = PageRisk.words(String(text[from..<end])).joined()
            if !word.isEmpty, !polite.contains(word) { out.append(Token(word: word, range: from..<end)) }
        }
        for index in text.indices {
            if text[index].unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) { start = start ?? index } else { close(index) }
        }
        close(text.endIndex)
        return out
    }

    private static func text(_ request: String, _ words: ArraySlice<Token>) -> String {
        guard let first = words.first, let last = words.last else { return "" }
        return String(request[first.range.lowerBound..<last.range.upperBound])
    }
    private static func plain(_ text: String) -> String { text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// The words for each blank. Nil when the request is another one, or can be read in two ways.
    private func fill(_ pattern: [String], with words: [Token], _ numbers: [String], of request: String) -> [String]? {
        guard pattern.count <= words.count else { return nil }
        var found: [[Int: Range<Int>]] = []
        func go(_ at: Int, _ word: Int, _ blanks: [Int: Range<Int>]) {
            if found.count > 1 { return }
            guard at < pattern.count else {
                if word == words.count { found.append(blanks) }
                return
            }
            guard word < words.count else { return }
            guard pattern[at].hasPrefix("*"), let blank = Int(pattern[at].dropFirst()) else {
                if numbers[word] == pattern[at] { go(at + 1, word + 1, blanks) }
                return
            }
            for end in (word + 1)...words.count {
                var more = blanks
                more[blank] = word..<end
                go(at + 1, end, more)
            }
        }
        go(0, 0, [:])
        guard found.count == 1 else { return nil }
        var out: [String] = []
        for blank in 0..<found[0].count {
            guard let range = found[0][blank], range.count <= 12, !words[range].contains(where: { Self.asksMore.contains($0.word) || Self.relative.contains($0.word) }) else { return nil }
            let text = Self.text(request, words[range])
            // Two sentences are two requests.
            guard text.range(of: #"[.,;:!?]\s|\n"#, options: .regularExpression) == nil else { return nil }
            out.append(text)
        }
        return out
    }

    private func state(of element: PageElement) -> String {
        let isToggle = ["checkbox", "switch", "radio"].contains(element.role)
        return "\(element.selected == true ? 1 : 0)\(element.expanded.map { $0 ? "1" : "0" } ?? "-")" + (isToggle ? number(element.value ?? "") : "")
    }

    /// Sixty-four bits, with a salt. Good for comparing, and for nothing else.
    private func number(_ text: String) -> String {
        let salt = lock.withLock { book.salt }
        var sum: UInt64 = 0xcbf2_9ce4_8422_2325 ^ salt
        for byte in PageRisk.words(text).joined(separator: " ").utf8 { sum = (sum ^ UInt64(byte)) &* 0x100_0000_01b3 }
        // Once more over the salt, so that two texts can't be compared without it.
        for shift in stride(from: UInt64(0), to: 64, by: 8) { sum = (sum ^ ((salt >> shift) & 0xff)) &* 0x100_0000_01b3 }
        return String(sum)
    }

    private static let polite: Set<String> = ["please", "hey", "skybreak", "ok", "okay", "now", "just"]
    /// What these mean changes from one time to the next, or it was said before.
    private static let relative: Set<String> = [
        "first", "second", "third", "last", "newest", "latest", "oldest", "next", "previous", "that", "those", "it", "them", "same", "cheapest", "best", "top", "unread", "today", "tomorrow", "yesterday",
        "another", "other", "others", "more", "again", "random", "new", "recent", "one", "ones", "his", "her", "their", "all", "every", "each", "instead", "not", "dont", "don", "without", "except", "until", "if"
    ]
    /// In a blank, these begin another wish. Then a model has to read it.
    private static let asksMore: Set<String> = [
        "and", "then", "but", "or", "after", "before", "under", "over", "below", "above", "with", "from", "by", "for", "on", "in", "to", "sorted", "only", "my", "this", "these", "here", "because", "so", "less", "than"
    ]
}
