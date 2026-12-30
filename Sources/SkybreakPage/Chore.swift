import CloudglideCore
import Foundation

/// A request that sounds like a lot of small steps, or like waiting for something and reacting.
///
/// Only a hint, from plain code, so that it costs no time. The quick model then gets to see right away how the page is built,
/// and which tabs are open. It still decides by itself, also when the request was said in other words.
public enum Chore {
    public static func sounds(_ request: String) -> Bool {
        let words = PageRisk.words(request)
        let line = " " + words.joined(separator: " ") + " "
        if transfersText(words) || signs.contains(where: { line.contains(" " + $0 + " ") }) { return true }
        // "Copy the table into my notes", "put these names in the form": something is carried from one place to another.
        return words.contains(where: carries.contains) && places.contains { line.contains(" " + $0 + " ") }
    }

    /// Really a lot of steps, or watching and reacting: the deeper model writes one good script, instead of the quick one several bad ones.
    public static func isLong(_ request: String) -> Bool {
        let words = PageRisk.words(request)
        let line = " " + words.joined(separator: " ") + " "
        func has(_ list: [String]) -> Bool { list.contains { line.contains(" " + $0 + " ") } }
        if transfersText(words) || EndOfJob.isOngoing(request) || has(reacts) || has(plays) && has(games) { return true }
        // A question about the page in front is one look, whatever it asks for.
        if asks.contains(words.first ?? "") { return false }
        // A whole lot of things, and something to do with each. "Show all the mugs" is one click.
        return words.count > 5 && has(whole) || words.contains(where: carries.contains) && has(places) && has(amounts)
    }
    private static let reacts = [
        "whenever", "as soon as", "until", "again and again", "over and over", "keep clicking", "keep pressing", "keep going", "as fast as", "every time", "each time", "the second it", "the moment it", "the moment they", "the moment one", "the moment a", "the moment something", "the moment someone",
        "one by one", "one at a time", "one after another", "reaction", "hasta que", "sobald", "bis", "jedes mal", "jusqu a ce", "des que", "finche"
    ]
    private static let plays = ["play", "win", "beat", "solve", "level", "round", "rounds", "spiel", "spiele", "joue", "commence", "juega", "gioca"]
    private static let games = ["game", "level", "levels", "round", "rounds", "score", "spiel", "jeu", "juego", "gioco"]
    private static let asks: Set<String> = ["what", "whats", "who", "how", "when", "where", "why", "is", "are", "does", "do", "summarize"]
    private static let whole = ["every", "each", "everyone", "everybody", "everything", "all of", "all the", "all my", "all these", "whole", "entire", "todos", "todas", "cada", "alle", "jede", "jeden", "jedes", "tous", "toutes", "chaque", "tutti", "tutte", "ogni"]
    private static let amounts = ["all", "every", "each", "whole", "entire", "table", "list", "rows", "pages", "names", "everything", "everybody", "everyone"]

    /// A question that wants to be answered. "Can you open the second one?" doesn't.
    public static func asks(_ request: String) -> Bool {
        guard request.contains("?") else { return false }
        let words = PageRisk.words(request), line = " " + words.joined(separator: " ") + " "
        if ["can", "could", "would", "will", "please", "shall"].contains(words.first ?? "") { return false }
        return [" which ", " what ", " whats ", " who ", " whose ", " when ", " where ", " why ", " how ", " is ", " are ", " does "].contains { line.contains($0) }
    }

    /// "Go on", "finish it", "continue where you stopped"
    static func goesOn(_ request: String) -> Bool {
        let line = " " + PageRisk.words(request).joined(separator: " ") + " "
        return ["go on", "goes on", "going", "continue", "resume", "carry on", "finish", "the rest", "you stopped", "it stopped", "left off", "sigue", "continua", "weiter", "continue"]
            .contains { line.contains(" " + $0 + " ") }
    }

    private static let signs = [
        "all of", "all the", "all my", "all these", "all those", "every", "each", "everything", "everyone", "whole list", "entire", "one by one", "one after another", "the rest",
        "whenever", "as soon as", "until", "again and again", "over and over", "keep clicking", "keep pressing", "keep going", "as fast as", "every time", "wait for", "wait until", "when it",
        "go on", "goes on", "keep on", "repeat", "times", "pages", "rows", "table", "list", "reaction",
        "todos", "todas", "cada", "hasta que", "alle", "jede", "jeden", "jedes", "sobald", "bis", "tous", "toutes", "chaque", "jusqu"
    ]
    private static let carries: Set<String> = ["copy", "move", "transfer", "put", "paste", "export", "collect", "gather", "fill", "enter", "add", "save", "copia", "kopier", "kopiere", "copie"]
    private static let places = ["into", "in to", "to my", "to the", "in my", "from here", "from this", "over to", "tab"]
}
