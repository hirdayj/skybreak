import Foundation

/// How long to keep listening after a pause before acting. The voice detector only hears silence;
/// this looks at the words, so "open my calendar and" waits for the rest.
public enum Patience: String, CaseIterable, Sendable {
    case quick, normal, patient

    public static let key = "patience"

    /// Extra wait after the detector's own 420-560 ms of silence. Zero means act now.
    /// `speaking`: the owner's languages. English and Spanish count in any case.
    public func extraWaitMs(after text: String, speaking: [String] = []) -> Int {
        let words = TurnTaking.words(text)
        guard let last = words.last else { return 0 }
        if TurnTaking.trailsOff(text, words: words, last: last) || Spoken.openEndings(speaking: speaking).contains(last) && !TurnTaking.isOpenEnding(last) {
            switch self {
            case .quick: return 900
            case .normal: return 1_600
            case .patient: return 2_600
            }
        }
        // "Open Discord" can still become "open Discord in Chrome".
        if TurnTaking.opensSomething(words) {
            switch self {
            case .quick: return 0
            case .normal: return 250
            case .patient: return 900
            }
        }
        // Short, whole commands should feel instant.
        if words.count <= 3 { return self == .patient ? 300 : 0 }
        switch self {
        case .quick: return 0
        case .normal: return 350
        case .patient: return 900
        }
    }
}

/// What speech means while something is already running.
public enum MidTaskSpeech: Equatable, Sendable {
    case stop
    /// Fixes the running task: start again with both the request and the correction.
    case change
    /// A new request. It waits its turn.
    case next
}

public enum TurnTaking {
    public static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    /// Words that nearly always have something after them. Other languages only count when the owner speaks them.
    private static let openEndings = Spoken.openEndings(speaking: [])
    static func isOpenEnding(_ word: String) -> Bool { openEndings.contains(word) }
    /// Verbs that need a target. Only counted when nothing follows them.
    private static let bareVerbs: Set<String> = [
        "open", "click", "press", "type", "write", "find", "search", "send", "tell", "ask", "make", "put", "go", "show",
        "move", "drag", "set", "add", "check", "can", "could", "please", "abre", "busca", "escribe"
    ]

    private static let questionWords: Set<String> = ["what", "what's", "who", "who's", "how", "where", "which"]

    /// Said around a request. On their own they ask for nothing.
    private static let aroundRequests: Set<String> = openEndings.union([
        "can", "could", "would", "will", "you", "please", "hey", "skybreak", "just", "ok", "okay", "oh", "yeah", "want", "need", "now", "go", "ahead", "me",
        "try", "up", "on", "in", "lets", "let", "alright"
    ])
    private static let commandVerbs: Set<String> = bareVerbs.subtracting(["send", "search", "please", "can", "could"])

    /// "Can you open": it began, but there is nothing to do yet. Never act on this.
    public static func onlyBegins(_ text: String) -> Bool {
        let all = words(text)
        guard let last = all.last else { return false }
        let rest = all.filter { !aroundRequests.contains($0) }
        // "Go on" and "okay" mean something by themselves.
        if goesOn(text) || (all.count == 1 && ["ok", "okay", "yeah", "go", "alright"].contains(last)) { return false }
        if ["go up", "move up", "check in"].contains(all.filter { !["please", "can", "could", "you", "hey", "skybreak", "ok", "okay", "now", "just"].contains($0) }.joined(separator: " ")) { return false }
        return rest.isEmpty || (rest.count == 1 && commandVerbs.contains(rest[0])) || (rest == ["search"] && last == "for")
    }

    static func opensSomething(_ words: [String]) -> Bool {
        let rest = words.drop(while: aroundRequests.contains)
        return rest.count <= 5 && ["open", "launch", "start", "abre"].contains(rest.first ?? "")
    }

    static func trailsOff(_ text: String, words: [String], last: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(",") || trimmed.hasSuffix("...") || trimmed.hasSuffix("…") || trimmed.hasSuffix("-") { return true }
        // "turn it on", "sign in" and "log in to" end on small words, so only the listed ones count.
        // So do questions: "What is this article about?"
        let asks = trimmed.hasSuffix("?") || questionWords.contains(words.first { !["and", "so", "ok", "okay", "hey", "skybreak"].contains($0) } ?? "")
        if openEndings.contains(last), !(asks && words.count > 2 && ["about", "for", "from", "like", "of", "to", "at", "with"].contains(last)) { return true }
        // "Click send" is whole: the button is called that.
        if words.count <= 2, bareVerbs.contains(last), words.count == 1 || !["click", "press", "hit", "tap"].contains(words[0]) { return true }
        if onlyBegins(text) { return true }
        // "Go to my mail and open": the verb came right after "and".
        if words.count > 2, commandVerbs.contains(last), ["and", "then", "you", "to", "please", "also"].contains(words[words.count - 2]) { return true }
        return words.suffix(2).elementsEqual(["search", "for"]) || words.suffix(2).elementsEqual(["want", "you"])
    }

    /// Joins speech that a pause split in two. Recognizers end each piece with a full stop.
    public static func join(_ first: String, _ second: String) -> String {
        let head = first.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t.,…-"))
        let tail = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.isEmpty { return tail }
        if tail.isEmpty { return head }
        let firstWord = tail.prefix { !$0.isWhitespace }
        // Undo the capital the recognizer gave a new sentence, but leave "I" and names in capitals alone.
        let continues = openEndings.contains(firstWord.lowercased()) && firstWord != "I"
        return head + " " + (continues ? tail.prefix(1).lowercased() + tail.dropFirst() : tail)
    }

    private static let leads = [
        "and then also", "and after that", "and then", "and also", "then also", "after that", "after this", "afterwards", "and", "then", "also",
        "when you're done", "once you're done", "when that's done", "once that's done",
        "okay", "ok", "oh yeah", "oh", "yeah", "alright", "all right", "um", "uh", "so"
    ]

    /// "And then also scroll down" is "scroll down", once it is its turn.
    public static func withoutLead(_ text: String) -> String {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var again = true
        while again {
            again = false
            let plain = rest.replacingOccurrences(of: "\u{2019}", with: "'")
            for lead in leads where plain.count > lead.count && plain.lowercased().hasPrefix(lead) {
                let after = plain.dropFirst(lead.count)
                guard let next = after.first, next == " " || next == "," else { continue }
                let left = after.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                guard !left.isEmpty else { continue }
                rest = left
                again = true
                break
            }
        }
        return rest
    }

    /// "Actually, never mind": they don't want anything any more, however it is put. "Wait" and "no" may still go on.
    public static func dropsIt(_ text: String) -> Bool {
        let line = words(text).drop { aroundDrops.contains($0) }.reversed().drop { aroundDrops.contains($0) }.reversed().joined(separator: " ")
        if drops.contains(line) { return true }
        // "Can you open the ... actually, never mind", in one breath. Not when it is what they want to have written.
        let all = words(text), end = all.joined(separator: " ")
        return !all.contains(where: writes.contains) && ["actually", "no", "oh", "wait", "ok", "okay", "you know what", "sorry"].contains { lead in ["never mind", "nevermind", "forget it"].contains { end.hasSuffix(" \(lead) \($0)") } }
    }
    private static let writes: Set<String> = ["saying", "says", "say", "write", "type", "tell", "reply", "message", "send", "answer"]
    private static let drops: Set<String> = [
        "never mind", "nevermind", "never mind that", "forget it", "forget that", "forget about it", "cancel", "cancel it", "cancel that", "changed my mind", "i changed my mind", "i've changed my mind", "don't need anything", "i don't need anything",
        "olvidalo", "cancela", "no importa", "vergiss es", "egal", "schon gut", "laisse tomber", "oublie", "annule", "laat maar", "vergeet het", "lascia stare", "lascia perdere", "esquece", "deixa"
    ]
    private static let aroundDrops: Set<String> = ["actually", "oh", "ok", "okay", "um", "uh", "ah", "wait", "no", "sorry", "just", "you", "know", "what", "well", "so", "hey", "please", "thanks", "thank", "now", "sky", "skybreak",
                                                   "eigentlich", "en", "fait", "eigenlijk", "bueno", "in", "realta"]

    /// "Go on": pick up what was stopped.
    public static func goesOn(_ text: String) -> Bool {
        let line = words(text).filter { !["please", "skybreak", "hey", "ok", "okay", "yes"].contains($0) }.joined(separator: " ")
        return ["go on", "continue", "keep going", "carry on", "resume", "finish it", "finish that", "go ahead", "continue please",
                "keep working", "do the rest", "and the rest", "sigue", "continua"].contains(line)
    }

    private static let stops: Set<String> = [
        "stop", "stop it", "stop that", "stop now", "wait", "wait stop", "hold on", "hang on", "pause", "cancel",
        "cancel that", "never mind", "nevermind", "forget it", "no stop", "no no", "no",
        "don't", "dont", "no don't", "wait don't", "actually don't", "actually no", "don't do it", "don't do that", "no don't do that", "actually don't do that", "actually don't do it",
        "para", "detente", "espera", "cancela", "olvidalo"
    ]
    /// "Just stop", "no, stop it", "hold on a second": nothing but that, however it is put.
    private static func onlyStops(_ words: [String]) -> Bool {
        let line = " " + words.joined(separator: " ") + " "
        if words.allSatisfy(aroundStops.contains), [" stop ", " cancel ", " nevermind ", " hold on ", " hang on ", " never mind "].contains(where: line.contains) { return true }
        // "Wait a second", but not "wait, that one".
        return (words.contains("wait") || words.contains("no")) && words.allSatisfy(aroundWaits.contains)
    }
    private static let aroundWaits: Set<String> = ["wait", "no", "just", "a", "one", "second", "sec", "seconds", "moment", "minute", "oh", "ok", "okay"]
    private static let aroundStops = aroundWaits.union(["stop", "cancel", "nevermind", "never", "mind", "hold", "hang", "on", "it", "that", "this", "actually", "now", "right", "there", "everything", "all", "sorry"])
    private static let nextLeads = [
        "after that", "after this", "afterwards", "and then", "then", "next", "when you're done", "when youre done",
        "when that's done", "once you're done", "once that's done", "also", "and also", "later",
        "despues", "luego", "cuando termines"
    ]
    private static let changeLeads = [
        "no ", "actually", "i mean", "i meant", "not that", "not this", "sorry", "wait", "make that", "make it",
        "change it", "change that", "the other", "wrong", "scratch that", "don't", "dont", "do not",
        "mejor", "quise decir", "me refiero"
    ]

    private static let detailLeads: Set<String> = ["in", "on", "with", "from", "using", "not", "inside", "for", "at", "under"]
    private static let requestVerbs = bareVerbs.subtracting(["can", "could", "please", "set"]).union([
        "scroll", "close", "read", "reply", "delete", "download", "select", "create", "summarize", "play", "start", "launch", "switch", "copy", "paste"
    ])

    public static func classify(_ text: String) -> MidTaskSpeech {
        // "Open my mail and, no, stop": the first part may be running already, and only the rest is left here.
        let line = words(text).filter { $0 != "please" && $0 != "skybreak" && $0 != "hey" }
            .drop { ["and", "oh", "ok", "okay", "um", "uh"].contains($0) }.joined(separator: " ")
        if stops.contains(line) || Spoken.isStop(text) || onlyStops(line.split(separator: " ").map(String.init)) { return .stop }
        func leads(_ phrase: String) -> Bool {
            let p = phrase.trimmingCharacters(in: .whitespaces)
            return line == p || line.hasPrefix(p + " ")
        }
        if nextLeads.contains(where: leads) { return .next }
        if changeLeads.contains(where: leads) { return .change }
        let list = line.split(separator: " ")
        if list.contains("instead") || line.hasSuffix(" not that one") { return .change }
        // "In my Chrome tab", "with the blue cover": no verb, so it is about what is being done now.
        if let first = list.first, list.count <= 8, detailLeads.contains(String(first)), !list.contains(where: { requestVerbs.contains(String($0)) }) { return .change }
        return .next
    }

    // MARK: Whether it can be done without a step

    /// A reply that ends by asking the owner something.
    public static func isQuestion(_ reply: String) -> Bool {
        reply.last { !$0.isWhitespace && !"\"'*_)\u{201D}\u{2019}".contains($0) }.map { "?\u{FF1F}\u{061F}".contains($0) } ?? false
    }

    /// "But don't buy it", "keep the red one": it may be right already.
    public static func onlyHoldsBack(_ text: String) -> Bool {
        let own = words(text).drop { ["no", "oh", "ok", "okay", "wait", "actually", "sorry", "but", "and", "please", "um", "uh", "just", "yeah"].contains($0) }
        guard let first = own.first, ["don't", "dont", "never", "without", "leave", "keep", "stay"].contains(first) || own.prefix(2).elementsEqual(["do", "not"]) else { return false }
        return !own.dropFirst().contains { ["but", "instead", "then", "and", "rather"].contains($0) }
    }

    private static let handVerbs: Set<String> = [
        "open", "click", "press", "type", "write", "send", "make", "put", "move", "drag", "set", "add", "scroll", "close", "reply", "delete", "remove", "download",
        "select", "choose", "pick", "create", "play", "start", "launch", "switch", "copy", "paste", "buy", "order", "book", "save", "wrap", "turn", "mute", "pin", "take", "change", "cancel", "rename", "schedule",
        "abre", "escribe", "cierra", "compra", "anade", "agrega", "pon"
    ]

    /// The request as it is now leaves out what it was about, or forbids it, and asks for something else.
    public static func turnsAway(from before: String, to whole: String) -> Bool {
        let old = words(before), now = words(whole)
        guard let verb = old.first(where: handVerbs.contains) else { return false }
        func isForbidden(_ at: Int) -> Bool { at > 0 && ["don't", "dont", "not", "never", "without"].contains(now[at - 1]) }
        guard now.firstIndex(of: verb).map(isForbidden) ?? true else { return false }
        return now.indices.contains { handVerbs.contains(now[$0]) && !old.contains(now[$0]) && !isForbidden($0) }
    }

    /// How long a breath in the middle of a sentence is, from the last sound to the next one.
    public static let breathMs = 2_500.0

    /// "Review", right after "Rename the meeting to Budget": the rest of that sentence, and nothing by itself. Only what is certain,
    /// because it is joined without asking a model.
    public static func isRest(_ text: String) -> Bool {
        let own = words(text)
        guard let first = own.first, own.count <= 6, classify(text) == .next || detailLeads.contains(first) && first != "not", !goesOn(text), !onlyBegins(text), !text.hasSuffix("?") else { return false }
        // "And the red one" goes on, "and open it" is a request.
        let line = own.joined(separator: " ")
        if nextLeads.contains(where: { !["also", "and also", "next", "later"].contains($0) && (line == $0 || line.hasPrefix($0 + " ")) }) { return false }
        let start = ["and", "also", "or"].contains(first) ? own.dropFirst().first ?? "" : first
        guard !start.isEmpty, !handVerbs.contains(start), !requestVerbs.contains(start), !questionWords.contains(start), !startsTalk.contains(start) else { return false }
        return !own.allSatisfy(aroundRequests.contains)
    }
    private static let startsTalk: Set<String> = [
        "i", "i'm", "i'll", "i've", "he", "he's", "she", "she's", "they", "they're", "we", "we're", "you", "you're", "it", "it's", "that's", "that", "this", "there", "there's", "let's",
        "yes", "yeah", "yep", "no", "ok", "okay", "oh", "um", "uh", "hmm", "good", "great", "nice", "cool", "perfect", "awesome", "thanks", "thank", "wow", "right", "sorry", "hey", "hi", "hello", "bye",
        "is", "are", "was", "were", "do", "does", "did", "can", "could", "would", "will", "should", "why", "when", "honey", "babe", "dude", "guys", "mom", "dad", "please", "go", "keep", "leave", "remind", "email",
        "call", "text", "message", "look", "say", "stay", "try", "use", "get", "give", "let", "translate", "print", "zoom", "undo", "reload", "share", "rename", "skip", "next", "then", "later"
    ]

    /// "One more", "do it again".
    static func asksForMoreOfIt(_ text: String) -> Bool { words(text).contains { ["again", "another", "more", "once", "twice", "otra", "otro"].contains($0) } }

    /// Whether an answer in words is enough for what was said. "How much is it?" yes, "add to my cart" no.
    public static func answersDo(_ text: String) -> Bool {
        let own = words(text).drop { ["and", "oh", "ok", "okay", "but", "wait", "um", "uh", "so"].contains($0) }
        if ["how", "what", "what's", "when", "where", "who", "why", "which", "is", "are", "does", "did", "que", "como", "cuanto", "cuando", "donde"].contains(own.first ?? "") { return true }
        return onlyHoldsBack(text) || !own.contains(where: handVerbs.contains)
    }

    /// Told to every model that works with words as they were heard.
    public static let heardWords = "It was spoken, so a comma or a full stop can be missing: \"don't move it to Friday\", said about something that wasn't to be moved, means \"Don't. Move it to Friday\"."

    /// The request the model gets after a correction.
    public static func corrected(_ request: String, with correction: String) -> String {
        "\(request)\n\nThe user corrected this while you were working on it: \(correction)\nLook at the screen first. Keep what is already right. \(heardWords)"
    }
}
