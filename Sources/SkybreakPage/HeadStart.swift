import CloudglideCore
import Foundation

/// "Open my Google Docs and then go to ..." starts opening Google Docs while the rest is still being said.
/// Only steps that do no harm if the sentence turns out differently: opening, finding, scrolling. Never a click or a message.
public enum HeadStart {
    public struct Split: Sendable, Equatable {
        public let first: String
        public let rest: String

        public init(first: String, rest: String) {
            self.first = first
            self.rest = rest
        }
    }

    private static let links: Set<String> = ["and", "then", "also", "after", "afterwards", "next", "y", "luego"]
    /// Said between two requests, but not a request.
    private static let between: Set<String> = links.union(["that", "um", "uh", "so", "now", "please", "okay", "ok", "oh", "yeah", "just", "can", "could", "you", "i", "want", "to"])
    private static let starts: Set<String> = ["open", "go", "visit", "show", "search", "find", "look", "scroll", "switch", "start", "launch", "bring", "abre", "busca"]
    private static let verbs: Set<String> = [
        "open", "go", "click", "press", "select", "scroll", "search", "find", "show", "read", "tell", "send", "write", "type", "reply", "close", "switch", "look",
        "summarize", "download", "make", "create", "check", "abre", "busca", "escribe"
    ]
    /// After "open Amazon and", any of these begins a new request. After "search for", some could belong to the search.
    static let afterOpening: Set<String> = verbs.union([
        "look", "play", "watch", "add", "buy", "order", "get", "put", "fill", "log", "sign", "book", "compare", "remove", "delete", "turn", "set", "start", "launch",
        "visit", "take", "give", "save", "copy", "paste", "pick", "choose", "sort", "filter", "use", "ask", "see", "browse", "navigate", "tell", "message", "email", "pon", "mira"
    ])
    /// Whatever comes after these can be somebody's own words, or is not harmless.
    private static let never: Set<String> = [
        "saying", "says", "say", "write", "type", "tell", "reply", "message", "send", "email", "delete", "remove", "buy", "order", "pay", "post", "publish",
        "submit", "share", "if", "when", "unless", "don't", "dont", "not", "without"
    ]

    /// The first request, once it is certain that it is a whole one. `exactOnly`: only what needs no model to understand.
    public static func split(_ text: String, exactOnly: Bool = false) -> Split? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let words = tokens.map(plain)
        guard tokens.count > 1 else { return nil }
        for index in 1..<tokens.count {
            let before = words[index - 1]
            // "Mr. Beast" is not the end of a sentence, and "the next result" is not the next request.
            let sentenceEnded = !["mr", "mrs", "ms", "dr", "st", "jr", "sr", "vs", "prof"].contains(before) && tokens[index - 1].last.map { ".!?;".contains($0) } ?? false
            if !sentenceEnded, ["the", "a", "an", "my", "your", "this", "that", "to", "for", "of", "in", "on"].contains(before), words[index] != "and" { continue }
            guard sentenceEnded || links.contains(words[index]) else { continue }
            let first = whole(String(text[..<tokens[index].startIndex]))
            if first.isEmpty { continue }
            let said = first.split(whereSeparator: \.isWhitespace).map(plain)
            guard !said.contains(where: never.contains) else { return nil }
            let split = Split(first: first, rest: String(text[tokens[index].startIndex...]))
            // "Open my documents. And then": the sentence ended, so the name is whole.
            if isExact(first) || (sentenceEnded && OpenRequest.parse(first) != nil) { return split }
            if exactOnly { continue }
            guard let verb = said.first, starts.contains(verb), said.count > 1 else { continue }
            // "Salt and pepper" is one thing. "And open ..." is a new request.
            let next = words[index...].first { !between.contains($0) }
            // "Open the settings and ..." is about the page. "Open Amazon and ..." is not.
            let opens = OpenRequest.parse(first) != nil && !said.prefix(4).contains("the")
            if let next, (opens ? afterOpening : verbs).contains(next) { return split }
            // "Open Amazon and then": something else follows, whatever it is.
            if opens, words[index...].prefix(2).contains("then") { return split }
        }
        return nil
    }

    /// Needs no model, and nothing is lost if it was not wanted.
    public static func isExact(_ request: String) -> Bool { PageCommand.address(in: request) != nil }

    /// Ready before the pause is over. "Open Google" is not: "Docs" may follow.
    public static func isExactAndWhole(_ request: String) -> Bool { PageCommand.address(in: whole(request)) != nil }

    /// "Open Amazon", when that name was opened before and no longer one begins with it. `knows` says so.
    public static func isKnownAndWhole(_ request: String, knows: (String) -> Bool) -> Bool {
        guard let open = OpenRequest.parse(whole(request)) ?? OpenRequest.visit(whole(request)), open.place == nil || open.place == .browser(nil), !OpenRequest.isHalfSaid(whole(request)) else { return false }
        return knows(open.name)
    }

    /// "Open Amazon and look up headphones", said in one go: two requests, and neither needs a model to be understood.
    public static func parts(_ request: String, knows: (String) -> Bool) -> [String]? {
        if let split = split(request), OpenRequest.parse(split.first) != nil, !split.first.lowercased().contains(" the "), isNextStep(split.rest) {
            return [TurnTaking.withoutLead(split.first), TurnTaking.withoutLead(split.rest)]
        }
        return PageCommand.parts(whole(request), knows: knows)
    }

    /// Closing a set of tabs waits a moment longer than scrolling, because "except this one" may follow.
    public static func isTabsAndWhole(_ request: String) -> Bool {
        switch TabCommand.parse(whole(request)) {
        case .closeInactive, .closeOthers, .closeNamed: return true
        default: return false
        }
    }

    /// The rest of a sentence that began with something that is running already: "and then look up headphones".
    /// It comes after that, and nobody has to think about it.
    public static func isNextStep(_ rest: String) -> Bool {
        let words = rest.split(whereSeparator: \.isWhitespace).map(plain).filter { !$0.isEmpty }
        guard let first = words.first, links.contains(first), let verb = words.first(where: { !between.contains($0) }) else { return false }
        return afterOpening.contains(verb) && !words.contains("instead") && !words.contains("actually")
    }

    /// Done at the first short pause: scrolling, showing another tab, and closing the one in front, which can be brought back. If more of the sentence follows, doing it early did no harm.
    public static func isSafeAndWhole(_ request: String) -> Bool {
        if TabCommand.mayGoOn(whole(request)) { return false }
        if let tabs = TabCommand.parse(whole(request)) { return [.closeThis, .closeDuplicates, .reopen].contains(tabs) }
        switch PageCommand.parse(whole(request)) {
        case .tab: return true
        case .steps(let steps): return steps.allSatisfy { if case .scroll = $0 { return true } else { return false } }
        default: return false
        }
    }

    /// The final words, without what was already started. The recognizer may have heard those a little differently this time.
    public static func rest(of text: String, after begun: inout [String]) -> String {
        var rest = text
        while let first = begun.first {
            guard let left = drop(first, from: rest) else { break }
            begun.removeFirst()
            // "Scroll down" was started, and it became "scroll down to the methods": the whole of it is meant.
            if !goesOnInside(left, after: rest.dropLast(left.count)) { rest = left }
            // "Close this tab" was started, and it became "close this tab for me": that is done.
            else if saysTheSame(first, rest) { rest = "" }
        }
        return hasRequest(rest) ? rest : ""
    }

    private static func saysTheSame(_ one: String, _ other: String) -> Bool {
        if let tabs = TabCommand.parse(whole(one)) { return TabCommand.parse(whole(other)) == tabs }
        return PageCommand.parse(whole(one)).map { PageCommand.parse(whole(other)) == $0 } ?? false
    }

    private static func goesOnInside(_ left: String, after head: Substring) -> Bool {
        guard let first = left.split(whereSeparator: \.isWhitespace).map(plain).first(where: { !$0.isEmpty }) else { return false }
        if let end = head.last(where: { !$0.isWhitespace }), ".,!?;".contains(end) { return false }
        return !links.contains(first) && !between.subtracting(["to", "i", "you"]).contains(first) && !verbs.contains(first)
    }

    /// False for the "and then" that is left when nothing followed.
    static func hasRequest(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map(plain).filter { !$0.isEmpty }
        return !words.allSatisfy(links.union(["um", "uh", "so"]).contains)
    }

    /// How many letters differ.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let next = min(row[j + 1] + 1, row[j] + 1, corner + (x == y ? 0 : 1))
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }

    private static func drop(_ piece: String, from text: String) -> String? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let wanted = PageRisk.words(piece)
        for count in stride(from: 1, through: tokens.count, by: 1) {
            let head = String(text[..<(count < tokens.count ? tokens[count].startIndex : text.endIndex)])
            if PageRisk.words(whole(head)) == wanted { return count < tokens.count ? String(text[tokens[count].startIndex...]) : "" }
        }
        // Heard a little differently.
        let (head, left) = split(text).map { ($0.first, $0.rest) } ?? (whole(text), "")
        let heard = PageRisk.words(head)
        if let address = PageCommand.address(in: piece) { return PageCommand.address(in: head) == address ? left : nil }
        guard heard.first == wanted.first else { return nil }
        // "Google Drive" is not "Google Docs" heard badly.
        if let one = OpenRequest.parse(piece)?.name, let other = OpenRequest.parse(head)?.name {
            return distance(one, other) <= 1 + one.count / 8 ? left : nil
        }
        let same = Set(heard).intersection(wanted).count
        return same * 3 >= max(heard.count, wanted.count) * 2 ? left : nil
    }

    private static func whole(_ text: String) -> String {
        TurnTaking.withoutLead(text).trimmingCharacters(in: CharacterSet(charactersIn: " \n\t.,;!"))
    }

    private static func plain(_ token: Substring) -> String {
        token.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"\u{2026}"))
    }
}
