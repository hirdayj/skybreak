import CloudglideCore
import Foundation

/// Whether the words, with the page in front, are the whole request. "Click the checkout button" with one Checkout button
/// is. "Send it to" isn't. It only ever takes away the extra wait: what sounds unfinished still waits.
public enum SentenceEnd {
    private static let verbs: Set<String> = ["click", "press", "tap", "hit", "open", "select", "choose", "check", "tick"]
    private static let lead: Set<String> = ["please", "can", "could", "you", "hey", "skybreak", "ok", "okay", "now", "just", "and", "then", "i", "want", "to", "on", "the", "a", "my", "that", "for", "me"]
    private static let kinds: Set<String> = ["button", "link", "tab", "page", "menu", "checkbox", "box", "option", "section", "icon"]
    private static let trail: Set<String> = ["please", "thanks", "now", "here", "for", "me"]

    /// `page`: read a moment ago, or nil. Then only the words count.
    public static func isWhole(_ text: String, on page: PageSnapshot?) -> Bool {
        // "And", "to", "the": something follows, whatever is on the page.
        guard Patience.quick.extraWaitMs(after: text) == 0 else { return false }
        let words = PageRisk.words(text)
        // Manners come last.
        if words.count > 2, ["please", "thanks"].contains(words.last ?? "") { return true }
        guard let page, let name = control(in: words) else { return false }
        return names(name, on: page)
    }

    /// "Can you click on the checkout button": checkout.
    private static func control(in words: [String]) -> [String]? {
        guard let at = words.firstIndex(where: { !lead.contains($0) }), verbs.contains(words[at]) else { return nil }
        var name = words[(at + 1)...].drop(while: lead.contains)
        while let last = name.last, trail.contains(last) { name = name.dropLast() }
        return name.isEmpty || name.count > 8 ? nil : Array(name)
    }

    /// One control has that name, and none has a longer one that begins with it: "next" may become "next chapter".
    private static func names(_ said: [String], on page: PageSnapshot) -> Bool {
        let all = page.elements.filter { $0.disabled != true }.map { PageRisk.words($0.name) }
        var tries = [said]
        if said.count > 1, let last = said.last, kinds.contains(last) { tries.append(Array(said.dropLast())) }
        return tries.contains { name in
            all.filter { $0 == name }.count == 1 && !all.contains { $0.count > name.count && $0.starts(with: name) }
        }
    }
}
