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
        "visit", "take", "give", "draft", "schedule", "text", "call", "join", "rename", "track", "cancel", "reorder", "return", "pull", "bring", "jot", "connect", "export", "import", "shuffle", "need",
        "help", "hit", "tap", "update", "change", "edit", "post", "share", "submit", "print", "upload", "invite", "respond", "archive", "move", "mark", "pause", "resume", "stop", "skip", "record",
        "translate", "calculate", "figure", "grab", "continue", "leave", "star", "follow", "subscribe", "like", "comment", "enter", "run", "count", "list", "view", "watch", "remind", "note", "finish", "save", "copy", "paste", "pick", "choose", "sort", "filter", "use", "ask", "see", "browse", "navigate", "tell", "message", "email", "pon", "mira"
    ])
    /// "And track my package": whatever the first word is, with one of these after it something is to be done. "And Beyond" and "and Schuster" have none.
    private static let things: Set<String> = ["my", "the", "a", "an", "me", "it", "this", "these", "those", "all", "some", "his", "her", "our", "your", "their", "every", "everything", "any"]
    /// After "open Amazon and", these begin a new part of the sentence and no name.
    private static let clause: Set<String> = ["i", "i'm", "i'd", "i'll", "i've", "let", "let's", "can", "could", "would", "please", "maybe", "just", "then", "also", "we"]
    /// Said before what is wanted, and not needed to do it: "and I want to", "and let me", "so that I can".
    private static let soft: Set<String> = between.union(["maybe", "let", "let's", "me", "we", "i'd", "i'll", "i'm", "like", "love", "need", "gonna", "going", "wanna", "would", "will", "should", "quickly", "go"])
    /// "How to use the app" is a name.
    private static let beforeTo: Set<String> = ["how", "guide", "what", "where", "when", "intro", "introduction", "way", "ways", "steps", "instructions", "tips", "time", "things", "ticket", "road", "back", "go", "next", "access"]
    /// Whatever comes after these can be somebody's own words, or is not harmless.
    private static let never: Set<String> = [
        "saying", "says", "say", "write", "type", "tell", "reply", "message", "send", "email", "delete", "remove", "buy", "order", "pay", "post", "publish",
        "submit", "share", "if", "when", "unless", "don't", "dont", "not", "without"
    ]

    /// Whether this opens an app or a site and nothing else. "Open the settings" is about the page. "Go to Amazon" can be too, so only for a name that is known.
    private static func opens(_ first: String, knows: (String) -> Bool) -> Bool {
        let said = first.split(whereSeparator: \.isWhitespace).map(plain)
        // "I need to open Slack", "let me open Slack": that is told to somebody.
        if said.prefix(4).contains(where: ["i", "let", "let's", "we", "i'll", "i'm"].contains) { return false }
        if let open = OpenRequest.parse(first) { return open.place == .app || open.place == .webApp || !said.prefix(4).contains("the") }
        return OpenRequest.visit(first).map { knows($0.name) } == true
    }

    /// Whether something else to do begins with these words. The first one is an "and" or a "then".
    private static func isClause(_ words: ArraySlice<String>) -> Bool {
        let after = words.drop(while: links.contains)
        if let first = after.first, clause.contains(first) { return true }
        return words.prefix(2).contains("then") || isDoing(words)
    }
    private static func isDoing(_ words: ArraySlice<String>) -> Bool {
        let rest = words.drop { between.contains($0) }
        guard let verb = rest.first else { return false }
        if afterOpening.contains(verb) { return true }
        let deeper = words.drop { soft.contains($0) && !afterOpening.contains($0) }
        if let verb = deeper.first, afterOpening.contains(verb) { return true }
        return verb.count > 2 && !things.contains(verb) && rest.dropFirst().first.map(things.contains) == true
    }
    /// "Open Amazon, search for ...", "open Amazon search for ..." and "open Amazon to buy ...": a new part without an "and".
    private static func beginsWithoutAnd(_ words: [String], at index: Int, comma: Bool) -> Bool {
        let word = words[index], next = index + 1 < words.count ? words[index + 1] : nil
        if word == "to" { return next.map(afterOpening.contains) == true && index + 2 < words.count && !beforeTo.contains(words[index - 1]) }
        if word == "so" { return next.map { ["i", "we", "that"].contains($0) } == true }
        guard afterOpening.contains(word) else { return false }
        return comma || next.map { things.contains($0) || word == "search" && $0 == "for" || word == "look" && ["for", "up"].contains($0) } == true
    }

    /// The first request, once it is certain that it is a whole one. `exactOnly`: only what needs no model to understand.
    /// `knows`: whether an app or a site has that name. `paused`: a short silence, so "open Amazon and" is certain too when the name is known.
    public static func split(_ text: String, exactOnly: Bool = false, paused: Bool = false, knows: (String) -> Bool = { _ in false }) -> Split? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let words = tokens.map(plain)
        guard tokens.count > 1 else { return nil }
        for index in 1..<tokens.count {
            let before = words[index - 1]
            // "Mr. Beast" is not the end of a sentence, and "the next result" is not the next request.
            let sentenceEnded = !["mr", "mrs", "ms", "dr", "st", "jr", "sr", "vs", "prof"].contains(before) && tokens[index - 1].last.map { ".!?;".contains($0) } ?? false
            if !sentenceEnded, ["the", "a", "an", "my", "your", "this", "that", "to", "for", "of", "in", "on"].contains(before), words[index] != "and" { continue }
            let joined = !sentenceEnded && !links.contains(words[index])
            if joined, exactOnly || !beginsWithoutAnd(words, at: index, comma: tokens[index - 1].last == ",") { continue }
            let first = whole(String(text[..<tokens[index].startIndex]))
            if first.isEmpty { continue }
            let said = first.split(whereSeparator: \.isWhitespace).map(plain)
            // "Open my email" is a name.
            let isOpening = opens(first, knows: knows)
            guard isOpening || !said.contains(where: never.contains) else { return nil }
            let split = Split(first: first, rest: String(text[tokens[index].startIndex...]))
            // "Open my documents. And then": the sentence ended, so the name is whole.
            if isExact(first) || (sentenceEnded && OpenRequest.parse(first) != nil) { return split }
            if joined {
                if isOpening { return split }
                continue
            }
            if isOpening {
                if exactOnly || paused, index == tokens.count - 1, let name = (OpenRequest.parse(first) ?? OpenRequest.visit(first))?.name, knows(name) { return split }
                if !exactOnly, isClause(words[index...]) { return split }
                continue
            }
            if exactOnly { continue }
            guard let verb = said.first, starts.contains(verb), said.count > 1 else { continue }
            // "Salt and pepper" is one thing. "And open ..." is a new request.
            let next = words[index...].first { !between.contains($0) }
            if let next, verbs.contains(next) { return split }
        }
        return nil
    }

    /// Needs no model, and nothing is lost if it was not wanted.
    public static func isExact(_ request: String) -> Bool { PageCommand.address(in: request) != nil }

    /// Ready before the pause is over. "Open Google" is not: "Docs" may follow.
    public static func isExactAndWhole(_ request: String) -> Bool { PageCommand.address(in: whole(request)) != nil }

    /// "Open Amazon", when that name was opened before and no longer one begins with it. `knows` says so.
    /// `apps`: the same for the apps on this Mac. Only after "open", because "go to messages" can be about the page.
    public static func isKnownAndWhole(_ request: String, knows: (String) -> Bool, apps: (String) -> Bool = { _ in false }) -> Bool {
        if let open = OpenRequest.parse(whole(request)), open.place == nil || open.place == .app, !OpenRequest.isHalfSaid(whole(request)), apps(open.name) { return true }
        guard let open = OpenRequest.parse(whole(request)) ?? OpenRequest.visit(whole(request)), open.place == nil || open.place == .browser(nil), !OpenRequest.isHalfSaid(whole(request)) else { return false }
        return knows(open.name)
    }

    /// "Open Amazon and look up headphones", said in one go: two requests, and neither needs a model to be understood.
    public static func parts(_ request: String, knows: (String) -> Bool) -> [String]? {
        if let split = split(request, knows: knows), opens(split.first, knows: knows), isNextStep(split.rest) { return [TurnTaking.withoutLead(split.first), step(split.rest)] }
        // "Open Slack and Outlook".
        let tokens = whole(request).split(whereSeparator: \.isWhitespace)
        if let and = tokens.firstIndex(where: { links.contains(plain($0)) }), and > 1, and + 1 < tokens.count {
            let first = tokens[..<and].joined(separator: " ")
            if opens(first, knows: knows), let name = OpenRequest.parse(first)?.name, knows(name), let other = alsoOpens(tokens[and...].joined(separator: " "), knows: knows) { return [first, other] }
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
        guard let first = words.first, links.contains(first) || beginsWithoutAnd(["", first] + words.dropFirst(), at: 1, comma: true) else { return false }
        return isDoing(words[...]) && !words.contains("instead") && !words.contains("actually")
    }

    /// "And I want to buy a lamp" as a request of its own: "buy a lamp". "I need a charger" stays as it is.
    public static func step(_ rest: String) -> String {
        let plainly = TurnTaking.withoutLead(rest), tokens = plainly.split(whereSeparator: \.isWhitespace), words = tokens.map(plain)
        guard let at = words.firstIndex(where: { !soft.contains($0) || afterOpening.contains($0) && $0 != "need" && $0 != "like" }), at > 0, afterOpening.contains(words[at]) else { return plainly }
        return String(plainly[tokens[at].startIndex...])
    }

    /// "Open Slack", "and Outlook": that one is to be opened too.
    public static func alsoOpens(_ rest: String, knows: (String) -> Bool) -> String? {
        guard let open = OpenRequest.parse("Open " + TurnTaking.withoutLead(rest)), open.place == nil, knows(open.name) else { return nil }
        return open.line
    }

    /// "Open Amazon and ..." ended there. What they say next belongs to it.
    public static func isLeftOpen(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).last.map(plain).map(links.contains) == true }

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
