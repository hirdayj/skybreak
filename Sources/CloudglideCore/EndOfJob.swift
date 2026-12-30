import Foundation

/// Whether what a model says can be the end of a job. "I'll have to find it again" is work, not an answer.
public enum EndOfJob {
    /// Jobs where doing the next part can depend on somebody or something else.
    /// A question about the current state only needs an answer.
    public static func isOngoing(_ request: String) -> Bool {
        let words = TurnTaking.words(request)
        guard let first = words.first,
              !["what", "what's", "who", "whose", "where", "why", "how", "is", "are", "does", "did", "should", "type", "write", "say"].contains(first) else { return false }
        let line = " " + words.joined(separator: " ") + " "
        if [" don't wait ", " do not wait ", " stop waiting ", " without waiting ", " keep playing video "].contains(where: line.contains) { return false }
        return [" wait for ", " until ", " as soon as ", " whenever ", " every time ", " each turn ", " keep going ", " keep playing ", " keep checking ", " take turns ", " when it's ", " when it is "].contains(where: line.contains)
            || isInteractive(request)
    }

    /// Short, repeated decisions need a faster response than a background export.
    public static func isInteractive(_ request: String) -> Bool {
        let words = TurnTaking.words(request)
        return words.contains { ["play", "solve", "do", "finish", "complete", "beat", "answer", "win"].contains($0) }
            && words.contains { ["game", "match", "round", "rounds", "turn", "turns", "puzzle", "quiz", "prompts", "challenge"].contains($0) }
            || ["do the daily", "play the daily", "solve the daily"].contains(words.joined(separator: " "))
    }

    /// Recover when a model describes the wait instead of scheduling another look.
    public static func isWaiting(_ reply: String, for request: String) -> Bool {
        guard !reply.isEmpty, !TurnTaking.isQuestion(reply), !givesUp(reply) else { return false }
        // Also catch a named activity whose title gives no hint about turns.
        guard isOngoing(request) || TurnTaking.words(request).first == "play" else { return false }
        let plain = reply.lowercased().replacingOccurrences(of: "’", with: "'")
        guard !["waiting for you to", "waiting for your approval", "need you to", "timed out", "stopped waiting"].contains(where: plain.contains),
              let line = plain.split(whereSeparator: { ".!?\n".contains($0) }).last(where: { $0.contains(where: \.isLetter) }) else { return false }
        return String(line).range(of: #"\b(?:(?:i'll|i will|let me|need to|have to) (?:keep )?wait|(?:still )?waiting(?: (?:for|until|on)|$)|not (?:yet )?(?:my|our|your) turn|(?:someone|somebody) else's turn|(?:still|currently) (?:pending|in progress|loading))\b"#, options: .regularExpression) != nil
    }

    /// It announces something that then has to happen. Only its last sentence counts.
    public static func isPromise(_ reply: String) -> Bool {
        guard !TurnTaking.isQuestion(reply) else { return false }
        let sentences = reply.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().split { ".!?\n\u{3002}".contains($0) }
        guard let last = sentences.last(where: { $0.contains(where: \.isLetter) }).map({ $0.trimmingCharacters(in: .whitespaces) }) else { return false }
        guard let lead = last.range(of: announces, options: .regularExpression) else { return false }
        let rest = TurnTaking.words(String(last[lead.upperBound...]))
        return !rest.isEmpty && !leaves.contains(rest[0])
    }

    /// At the start, or after a comma or a small word.
    private static let announces = "(?:^|[,;:\u{2013}-]\\s*|\\b(?:so|and|then|but|now|okay|ok|first)\\s+)(?:i'll|i will|i'm going to|i am going to|i'm about to|i need to|i have to|i still need to|i still have to|let me"
        + "|voy a|d\u{00E9}jame|dejame|tengo que|ich werde|ich muss|lass mich|je vais|je dois|laisse-moi)(?=\\s)"
    /// "Let me know", "I'll leave it", "I need to know your size": nothing more happens, or it is the person's turn.
    private static let leaves: Set<String> = ["know", "be", "leave", "stop", "stay", "need", "keep", "not", "never", "ask", "skip", "saber", "dejar", "parar", "wissen", "savoir"]

    /// "I couldn't see any results", "there are no matches", "it's still loading": true or not, that depends on when it looked.
    public static func foundNothing(_ reply: String) -> Bool {
        let plain = reply.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
        return plain.range(of: nothing, options: .regularExpression) != nil
    }

    private static let nothing = "\\b(?:"
        + "(?:can't|cannot|can not|couldn't|could not|didn't|did not|don't|do not|doesn't|does not|haven't|unable to|wasn't able to)(?: \\w+){0,3} (?:find|found|see|seen|locate|load|loaded|show|appear)"
        + "|no (?:\\w+ ){0,3}(?:results?|matches|match|items?|entries|documents?|files?|messages?|emails?)|nothing (?:came up|showed up|shows up|was found|found|there|matches|matched|appears)"
        + "|(?:still|not yet|hasn't|haven't)(?: \\w+)? (?:loading|loaded)|(?:isn't|aren't|wasn't|weren't) (?:any|there|here|showing|listed)|there (?:is|are|was|were) no"
        + "|no (?:encuentro|encontr\u{00E9}|veo|hay|aparece)|sin resultados|kein(?:e|en)? (?:\\w+ )?(?:ergebnisse|treffer)|nicht (?:gefunden|finden|sehen)|finde (?:\\w+ ){0,3}nicht"
        + "|aucune?|pas (?:trouv\u{00E9}|de r\u{00E9}sultats?)|(?:trouve|vois) pas|geen (?:\\w+ )?(?:resultaten|treffers)|niet (?:gevonden|vinden|zien)"
        + ")\\b"

    /// "I can't reach the weather from here", "I don't have access to your calendar". Fine after a try. Before one it is only giving up. "I can't find it" is no giving up: it looked.
    public static func givesUp(_ reply: String) -> Bool {
        reply.replacingOccurrences(of: "\u{2019}", with: "'").lowercased().range(of: gaveUp, options: .regularExpression) != nil
    }

    private static let gaveUp = "(?:\\b(?:i|we) (?:can't|cannot|can not|couldn't|could not|don't have|do not have|am not able|am unable|'m not able|'m unable)\\b(?! (?:\\w+ )?(?:find|found|tell)\\b)"
        + "|\\bi'm (?:not able|unable)\\b|\\b(?:you'd|you'll|you will|you would) (?:need|have) to (?:check|look|go|open|use|ask|visit)\\b|\\b(?:isn't|is not|aren't) (?:something i can|available (?:here|on this page|from here))"
        + "|\\bno (?:puedo|tengo acceso)\\b|\\bich (?:kann|habe) (?:\\w+ ){0,4}(?:nicht|keinen zugriff)\\b|\\bje ne peux pas\\b|\\bn\u{00E3}o (?:posso|consigo)\\b|\\bnon posso\\b|\\bik kan (?:\\w+ ){0,4}niet\\b)"

    /// "Look for the best one here", "show me the cheapest": the owner wants it in front of them, not only its name.
    public static func wantsToSee(_ request: String) -> Bool {
        let own = Array(TurnTaking.words(request).drop { around.contains($0) })
        guard let first = own.first else { return false }
        let second = own.dropFirst().first ?? ""
        if first != "show", own.contains(where: { ["how", "what", "what's", "when", "who", "why", "whether", "if"].contains($0) }) { return false }
        switch first {
        // "Find out how much it is" and "show me how" want words, or something else.
        case "find", "locate", "encuentra", "finde", "trouve": return second != "out"
        case "look": return second == "for" || second == "up"
        case "search": return second == "for"
        case "show": return !own.prefix(3).contains("how")
        case "pick", "choose", "busca", "muestrame", "such", "suche", "zeig", "cherche", "montre": return true
        default: return false
        }
    }
    private static let around: Set<String> = ["oh", "yeah", "yes", "ok", "okay", "hey", "so", "um", "uh", "like", "and", "then", "now", "please", "just", "can", "could", "would", "you", "skybreak", "alright", "well",
                                              "i", "want", "to", "need", "let's", "help", "me", "go", "ahead", "por", "favor", "bitte"]
}
