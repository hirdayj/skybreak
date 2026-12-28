import CloudglideCore
import Foundation

/// Questions about the world and not about the page in front: the weather, the news, a score, when a shop closes. Whatever is in front has nothing to do with
/// them, so a page that can't be read, or a bank, is no reason not to answer.
public enum LookUp {
    public static func isAboutTheWorld(_ request: String) -> Bool {
        let all = PageRisk.words(request)
        guard all.count <= 20, !all.contains(where: aboutHere.contains), !all.contains(where: aboutPeople.contains) else { return false }
        let line = " " + all.joined(separator: " ") + " "
        guard all.contains(where: things.contains) || phrases.contains(where: { line.contains(" " + $0 + " ") }) else { return false }
        // "The weather is lovely" is talk. "What's the weather" isn't, and "weather tomorrow" isn't either.
        let own = Array(all.drop(while: around.contains))
        guard let first = own.first, !["click", "tap", "press", "open", "close", "go", "switch", "scroll", "type", "write", "launch", "start", "turn"].contains(first) else { return false }
        return asks.contains(first) || request.contains("?") || own.count <= 3 && !own.contains { ["is", "was", "s"].contains($0) }
    }

    /// Words that belong to a search and say nothing about anybody. A search may have them although nobody said them: "the Lakers game" is "Lakers schedule".
    static let common: Set<String> = [
        "weather", "forecast", "temperature", "rain", "today", "tonight", "tomorrow", "yesterday", "week", "weekend", "month", "year", "current", "currently", "latest", "live", "news", "headlines",
        "score", "scores", "result", "results", "schedule", "next", "game", "match", "price", "prices", "stock", "share", "rate", "exchange", "hours", "opening", "open", "closing", "time", "near",
        "nearby", "location", "distance", "driving", "drive", "directions", "duration", "traffic", "movie", "movies", "showtimes", "theaters", "cinema", "review", "reviews", "best", "recipe",
        "meaning", "definition", "define", "translate", "translation", "pronunciation", "spelling", "height", "tall", "born", "birthday", "population", "capital", "winner", "who", "what", "when",
        "where", "which", "many", "much", "long", "does", "from", "with", "that", "this", "than", "local", "image", "images", "picture", "pictures", "photo", "photos", "lyrics", "video", "wikipedia",
        "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"
    ]
    /// So many other words may be new, such as the name of what was meant. Enough for "dollars" as "USD", too few to carry anything away.
    static let mostNew = 3

    /// Whether a search says nothing that the owner didn't. A page can't get its words into one: none of the new words may be on it, and no number.
    static func isPlain(_ search: String, request: String, page: PageSnapshot, stem: (String) -> String) -> Bool {
        let all = PageRisk.words(search), said = Set(PageRisk.words(request).map(stem))
        // It is about what was asked, and not something else altogether.
        guard isAboutTheWorld(request) || all.contains(where: { $0.count > 2 && said.contains(stem($0)) && !common.contains($0) && !around.contains($0) }) else { return false }
        let new = all.filter { !said.contains(stem($0)) && !common.contains($0) && !isYear($0) && !around.contains($0) }
        guard new.count <= mostNew, new.allSatisfy({ $0.count <= 14 && $0.allSatisfy(\.isLetter) }) else { return false }
        guard !new.isEmpty else { return true }
        let seen = Set(PageRisk.words(([page.title, page.text, page.url] + page.elements.flatMap { [$0.name, $0.value ?? "", $0.context ?? ""] }).joined(separator: " ")))
        return !new.contains { $0.count > 3 && seen.contains($0) }
    }
    private static func isYear(_ word: String) -> Bool { word.count == 4 && Int(word).map { (1_900...2_100).contains($0) } == true }

    private static let things: Set<String> = [
        "weather", "forecast", "rain", "raining", "snow", "snowing", "sunny", "umbrella", "humid", "sunrise", "sunset", "news", "headlines", "traffic", "population",
        "movies", "showtimes", "clima", "wetter", "meteo", "noticias", "nachrichten"
    ]
    private static let phrases = [
        "how hot", "how cold", "how warm", "how far", "how tall", "how old", "how long is the drive", "how long does it take to get", "stock price", "share price", "exchange rate", "the capital of",
        "the president of", "the population of", "near me", "nearby", "the score of", "who won", "who is winning", "s winning", "what time does", "when does", "what time is it in", "opening hours",
        "open today", "open now", "open tomorrow", "open on", "days until", "weeks until", "how many days", "playing tonight", "playing today", "next game", "game tonight", "tiempo hace", "que tiempo"
    ]
    private static let aboutHere: Set<String> = ["this", "these", "that", "page", "article", "site", "website", "tab", "tabs", "document", "email", "emails", "mail", "inbox", "file", "selected", "says", "window"]
    private static let aboutPeople: Set<String> = ["you", "your", "yours", "he", "she", "they", "we", "us", "our", "his", "her", "their", "mom", "dad"]
    private static let asks: Set<String> = [
        "what", "what's", "whats", "how", "how's", "hows", "when", "when's", "where", "where's", "who", "who's", "which", "is", "are", "will", "does", "do", "did", "should", "tell", "check", "show", "find", "look",
        "get", "give", "read", "que", "cuando", "wie", "wann", "quel", "quelle"
    ]
    private static let around: Set<String> = ["hey", "ok", "okay", "so", "um", "uh", "and", "please", "can", "could", "would", "the", "a", "an", "of", "for", "in", "to", "me", "at", "on", "is", "it", "my", "i", "s"]
}

/// What day and time it is, for the models and for whoever asks. A model on its own thinks it is the day it was made.
public enum DayTime {
    static let start = "Right now it is "

    /// On the person's side of a prompt.
    public static func line(_ now: Date = Date(), zone: TimeZone = .current) -> String {
        start + text(now, zone, "EEEE, d MMMM yyyy, HH:mm") + " in time zone \(zone.identifier).\n"
    }

    /// The same without it. A question asked a moment earlier is still the same question.
    package static func without(_ prompt: String) -> String {
        guard let from = prompt.range(of: start), let end = prompt[from.upperBound...].firstIndex(of: "\n") else { return prompt }
        return String(prompt[..<from.lowerBound] + prompt[prompt.index(after: end)...])
    }

    /// "What time is it?" needs no model. Nil for anything else, such as the time in Tokyo.
    public static func answer(to request: String, now: Date = Date(), zone: TimeZone = .current) -> String? {
        var words = PageRisk.words(request)
        while let first = words.first, ["hey", "ok", "okay", "so", "please", "um", "uh", "and"].contains(first) { words.removeFirst() }
        while let last = words.last, ["please", "right", "now", "today", "again"].contains(last), words.count > 3 { words.removeLast() }
        let line = words.joined(separator: " ").replacingOccurrences(of: "what is", with: "what s").replacingOccurrences(of: "whats", with: "what s").replacingOccurrences(of: "what's", with: "what s")
        switch line {
        case "what time is it", "what s the time", "tell me the time", "what time s it": return "It's \(text(now, zone, "h:mm a"))."
        case "what day is it", "what s the date", "what date is it", "what s today s date", "what day s it", "what day is", "what s the day", "tell me the date", "what s today": return "It's \(text(now, zone, "EEEE, MMMM d"))."
        default: return nil
        }
    }

    private static func text(_ now: Date, _ zone: TimeZone, _ format: String) -> String {
        let writer = DateFormatter()
        writer.locale = Locale(identifier: "en_US_POSIX")
        writer.timeZone = zone
        writer.dateFormat = format
        return writer.string(from: now)
    }
}
