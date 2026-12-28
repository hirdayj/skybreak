import CloudglideCore
import Foundation

/// Whether words heard while nothing runs are for the app. It is always listening, so it also hears phone calls and the TV.
/// Plain code, so it costs no time. "Unclear" costs none either on a web page: the quick model gets the request as always,
/// and may answer that it wasn't meant. Only the screenshot lane never starts on an unclear one.
public enum MeantForMe: Sendable, Equatable {
    case clear, unclear

    /// `exact`: the router knows it as an exact command. `answering`: the last thing the app said was a question.
    /// `inCall`: another app uses the microphone. Then only an exact command, or the app's name, is clear.
    public static func judge(_ text: String, exact: Bool, answering: Bool = false, inCall: Bool = false) -> MeantForMe {
        if exact || namesTheApp(text) { return .clear }
        if inCall { return .unclear }
        let words = TurnTaking.words(text)
        if answering && words.count <= 20 || TurnTaking.goesOn(text) { return .clear }
        guard let first = words.first, !toOthers.contains(first) else { return .unclear }
        let own = Array(words.drop(while: before.contains))
        guard let verb = own.first else { return .unclear }
        if questions.contains(verb) {
            // "How much is this one?" is about the screen. "Where did you put the keys?" isn't.
            return own.contains(where: aboutScreen.contains) && !own.contains("you") && !own.contains("your") ? .clear : .unclear
        }
        // "Look, I told him" is talk, "look up mugs" is not.
        if ["look", "go", "get", "come", "tell", "ask", "call"].contains(verb) { return own.count > 1 && !["i", "you", "he", "she", "they", "we"].contains(own[1]) ? .clear : .unclear }
        return own.count > 1 && (asks.contains(verb) || Spoken.requests.contains(verb)) ? .clear : .unclear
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
    private static let aboutScreen: Set<String> = [
        "this", "these", "here", "page", "article", "tab", "tabs", "site", "website", "email", "emails", "mail", "inbox", "calendar", "document", "screen", "price", "cost", "costs",
        "much", "many", "says", "title", "author", "weather", "result", "results", "table", "list", "video", "button", "link", "score"
    ]
    static let asks: Set<String> = TaskListener.asks.union([
        "pick", "choose", "take", "give", "get", "wrap", "fill", "sign", "log", "compare", "reserve", "explain", "describe", "convert", "calculate", "sort", "filter", "hide",
        "zoom", "remove", "rewrite", "fix", "change", "undo", "redo", "enter", "continue", "keep", "watch", "listen", "bookmark", "share", "forward", "archive", "upload", "wait", "stop",
        "hover", "expand", "collapse", "highlight", "point", "draw", "circle", "tap", "hit", "double", "right", "restart", "refresh", "plan", "research", "organize", "clean", "collect"
    ])
}
