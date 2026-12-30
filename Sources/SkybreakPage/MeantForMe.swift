import CloudglideCore
import Foundation

/// Whether words heard while nothing runs are for the app. It is always listening, so it also hears phone calls and the TV.
/// Plain code, so it costs no time. "Unclear" costs none either on a web page: the quick model gets the request as always,
/// and may answer that it wasn't meant. Only the screenshot lane never starts on an unclear one.
public enum MeantForMe: Sendable, Equatable {
    case clear, unclear

    /// `exact`: the router knows it as an exact command. `answering`: the last thing the app said was a question.
    /// `inCall`: another app uses the microphone. Then only an exact command, or the app's name, is clear.
    /// `afterName`: these came right after "Sky" without a pause, as in "Sky News at ten" and "Sky Sports all day". Then only a verb that is known counts.
    public static func judge(_ text: String, exact: Bool, answering: Bool = false, inCall: Bool = false, afterName: Bool = false, recent: Bool = false) -> MeantForMe {
        if exact || namesTheApp(text) { return .clear }
        if inCall { return .unclear }
        let words = TurnTaking.words(text)
        if answering && words.count <= 20 || TurnTaking.goesOn(text) { return .clear }
        guard let first = words.first, !toOthers.contains(first) else { return .unclear }
        let own = Array(words.drop(while: before.contains))
        guard let verb = own.first else { return .unclear }
        // Short directions are common immediately after a task. Do not treat a
        // fragment as permission, or apply this while listening for a wake word.
        if recent && !afterName && !words.contains("i") && !words.contains("we") {
            let short = own.filter { $0 != "please" }.joined(separator: " ")
            if ["next", "next one", "the next one", "previous one", "go back", "try again", "do it again", "same again",
                "do the next one", "another one", "that one", "the other one", "one more", "keep going", "your turn", "it's your turn",
                "the first one", "the second one", "the third one", "the last one"].contains(short) { return .clear }
        }
        if !afterName, verb == "do", own.count > 2, things.contains(own[1]),
           own.contains(where: computerTasks.contains) { return .clear }
        if !afterName, ["can", "could", "would", "will"].contains(first), words.dropFirst().first == "you",
           own.count >= 2, !atHome.contains(verb), !noOrder.contains(verb), !questions.contains(verb),
           own.contains(where: computerTasks.contains) { return .clear }
        // The weather is something one asks an assistant. Nobody needs a model to know that.
        // "News at ten" alone can be the TV, so there has to be a question or an order in it.
        let isWorld = !afterName && LookUp.isAboutTheWorld(text) && (first == "will" || questions.contains(verb) || asks.contains(verb))
        if isWorld || ["what can you do", "what can i say", "what can i ask you", "what can you help me with"].contains(own.joined(separator: " ")) || DayTime.answer(to: text) != nil { return .clear }
        if questions.contains(verb) {
            // "How much is this one?" is about the screen. "Where did you put the keys?" isn't.
            return own.contains(where: aboutScreen.contains) && !own.contains("you") && !own.contains("your") ? .clear : .unclear
        }
        // "Look, I told him" is talk, "look up mugs" is not.
        if ["look", "go", "get", "come", "tell", "ask", "call"].contains(verb) { return own.count > 1 && !["i", "you", "he", "she", "they", "we"].contains(own[1]) ? .clear : .unclear }
        return own.count > 1 && (asks.contains(verb) || Spoken.requests.contains(verb) || !afterName && isOrder(own, asked: words.prefix(words.count - own.count).contains("please") || words.last == "please")) ? .clear : .unclear
    }

    /// "Queue up a song", "crop this image": a word that isn't known here, and then what it is to be done with. No list has every verb.
    /// What isn't an order begins with one of the small words, or with a verb about the past or a feeling, and those are few.
    private static func isOrder(_ own: [String], asked: Bool) -> Bool {
        let verb = own[0]
        guard verb.allSatisfy(\.isLetter), !noOrder.contains(verb), !atHome.contains(verb), !(verb.count > 4 && (verb.hasSuffix("ed") || verb.hasSuffix("ing") || verb.hasSuffix("ly"))) else { return false }
        return asked || things.contains(own[1])
    }
    private static let things: Set<String> = ["a", "an", "the", "my", "this", "that", "these", "those", "all", "some", "every", "up", "it", "them", "me"]
    private static let noOrder: Set<String> = [
        // Small words.
        "in", "on", "at", "for", "with", "without", "from", "of", "by", "to", "into", "onto", "over", "under", "about", "around", "through", "across", "behind", "between", "near", "off", "out", "up", "down",
        "during", "before", "after", "since", "until", "till", "while", "as", "than", "if", "unless", "because", "cause", "cuz", "but", "or", "nor", "though", "although", "whether", "once",
        "not", "no", "nope", "never", "always", "still", "even", "only", "once", "well", "right", "sure", "thanks", "thank", "sorry", "hi", "hello", "bye", "wow", "god", "all", "both", "half", "most", "some", "any",
        "every", "each", "that", "this", "these", "those", "it", "its", "it's", "that's", "there's", "here's", "there", "here", "the", "a", "an", "my", "your", "his", "her", "our", "their", "me", "us", "him", "them",
        "i'm", "im", "i've", "i'll", "we're", "we'll", "you're", "she's", "he's", "they're", "don't", "dont", "didn't", "can't", "won't", "isn't", "wasn't", "gonna", "gotta", "wanna",
        // What was, and what somebody feels or thinks.
        "be", "am", "was", "were", "been", "has", "have", "had", "got", "went", "came", "saw", "said", "told", "made", "took", "gave", "found", "left", "lost", "won", "felt", "heard", "knew", "met", "paid", "ran", "sat", "sent",
        "thought", "bought", "brought", "caught", "ate", "drank", "drove", "slept", "spent", "broke", "forgot", "may", "might", "must", "should", "shall",
        "love", "hate", "think", "know", "guess", "hope", "mean", "feel", "believe", "imagine", "remember", "forget", "bet", "wish", "suppose", "miss", "enjoy", "see", "hear", "seems", "looks", "sounds", "feels", "says", "means"
    ]
    /// Orders for people. The model is asked about those.
    private static let atHome: Set<String> = [
        "pass", "grab", "feed", "wash", "pour", "hold", "hand", "eat", "drink", "cook", "walk", "drive", "park", "wear", "hug", "kiss", "sit", "stand", "sleep", "wake", "lift", "carry", "throw", "catch", "knock", "sweep",
        "vacuum", "water", "let", "help", "meet", "excuse", "trust", "shut", "leave", "dude", "man", "hey", "wait"
    ]

    /// It was ignored, and they say it again: then it was meant. Not for a question, because people repeat those to each other.
    public static func saysAgain(_ text: String, after ignored: String) -> Bool {
        func words(_ text: String) -> [String] { Array(TurnTaking.words(text).drop(while: before.contains)) }
        let now = words(text), then = words(ignored)
        guard let first = now.first, now.count > 1, then.count > 1, !questions.contains(first), !toOthers.contains(first), !noOrder.contains(first), !atHome.contains(first) else { return false }
        let same = Set(now).intersection(then).count
        return same >= 2 && same * 3 >= min(Set(now).count, Set(then).count) * 2
    }

    /// "Skybreak, ...", "... Skybreak", also when it was heard as two words.
    static func namesTheApp(_ text: String) -> Bool {
        let words = TurnTaking.words(text)
        let ends = [Array(words.prefix(4)), Array(words.suffix(2))].map { $0.joined(separator: " ") }
        return ends.contains { (" " + $0 + " ").contains(" skybreak ") || (" " + $0 + " ").contains(" sky break ") }
    }

    /// For the screenshot lane, when the words were unclear and no model has seen them yet. The listener says it in one line.
    /// When it can't say, the answer is no.
    public static func check(_ text: String, with listener: TaskListener, app: String, asked: Bool = false) async -> Bool {
        let context = ListenerContext(request: asked ? "(none: the assistant asked the person something and waits for the answer)" : "(none: the assistant does nothing and waits for a request)", app: app)
        switch await listener.sort(text, during: context).heard {
        case .next, .instead, .add, .change: return true
        case .nothing, .stop, .wait, .unclear, .later, .skip: return false
        }
    }

    private static let before: Set<String> = [
        "please", "can", "could", "would", "will", "you", "hey", "now", "just", "i", "i'd", "want", "need", "to", "like", "ok", "okay", "oh", "and", "then", "so", "um", "uh",
        "yeah", "yes", "also", "let's", "lets", "maybe", "quickly", "again"
    ]
    private static let toOthers: Set<String> = ["he", "she", "they", "we", "mom", "dad", "honey", "babe", "dude", "guys", "darling", "sweetie"]
    private static let questions: Set<String> = ["what", "what's", "whats", "how", "when", "where", "who", "who's", "why", "which", "is", "are", "does", "do", "did"]
    private static let computerTasks: Set<String> = ["daily", "game", "round", "level", "prompt", "quiz", "puzzle", "tab", "tabs", "page", "website", "screen", "browser", "link", "button", "document", "file", "email"]
    private static let aboutScreen: Set<String> = [
        "this", "these", "here", "page", "article", "tab", "tabs", "site", "website", "email", "emails", "mail", "inbox", "calendar", "document", "screen", "price", "cost", "costs",
        "much", "many", "says", "title", "author", "weather", "result", "results", "table", "list", "video", "button", "link", "score"
    ]
    static let asks: Set<String> = TaskListener.asks.union([
        "pick", "choose", "take", "give", "get", "wrap", "fill", "sign", "log", "compare", "reserve", "explain", "describe", "convert", "calculate", "sort", "filter", "hide",
        "zoom", "remove", "rewrite", "fix", "change", "undo", "redo", "enter", "continue", "keep", "watch", "listen", "bookmark", "share", "forward", "archive", "upload", "wait", "stop",
        "queue", "cue", "shuffle", "skip", "repeat", "hover", "expand", "collapse", "highlight", "point", "draw", "circle", "tap", "hit", "double", "right", "restart", "refresh", "plan", "research", "organize", "clean", "collect"
    ])
}
