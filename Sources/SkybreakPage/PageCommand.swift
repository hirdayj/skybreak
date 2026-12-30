import CloudglideCore
import Foundation

/// Requests in the browser that are exact enough to need no model.
public enum PageCommand: Sendable, Equatable {
    case steps([PageAction])
    case click(name: String)
    case tab(name: String)
    /// `lookUp`: "look up", which means the web when the page has nothing to search with.
    case search(String, lookUp: Bool)

    public static func parse(_ request: String) -> PageCommand? {
        let words = PageRisk.words(request).filter { !polite.contains($0) }
        let line = words.joined(separator: " ")
        // A button with that very name. When there are two, or none, nothing is guessed.
        if let first = words.first, ["click", "press", "tap", "hit"].contains(first) {
            let rest = words.dropFirst().filter { !["on", "the", "button"].contains($0) }
            if rest == ["next"] || rest == ["previous"] { return .click(name: rest[0]) }
        }
        switch line {
        case "scroll to the bottom", "scroll to bottom", "go to the bottom", "scroll all the way down", "bottom of the page",
             "go to the bottom of the page", "scroll to the bottom of the page", "scroll to the end", "all the way down", "go all the way down", "all the way to the bottom",
             "scroll all the way to the bottom", "go all the way to the bottom", "go back to the bottom", "scroll down to the bottom", "scroll back to the bottom":
            return .steps([.scroll(dx: 0, dy: 100_000)])
        case "scroll to the top", "scroll to top", "go to the top", "scroll all the way up", "top of the page",
             "go to the top of the page", "scroll to the top of the page", "back to the top", "scroll back up to the top", "all the way up", "go all the way up", "all the way to the top",
             "scroll all the way to the top", "go all the way to the top", "go back to the top", "scroll up to the top", "scroll back to the top", "go back up to the top":
            return .steps([.scroll(dx: 0, dy: -100_000)])
        case "scroll down more", "scroll more", "keep scrolling", "scroll down a little", "scroll down a bit", "scroll a bit", "scroll a little", "scroll a little bit", "scroll again", "scroll some more": return .steps([.scroll(dx: 0, dy: 600)])
        case "go back", "back", "go back a page", "go back one page", "previous page": return .steps([.back])
        case "go forward", "forward", "go forward a page": return .steps([.forward])
        default: break
        }
        if let small = SmallStep.said(words) { return .steps([.small(small)]) }
        if words.count >= 3, ["press", "hit"].contains(words[0]), let keys = KeyCombination(spoken: Array(words.dropFirst())) {
            // Copy, a new tab and the like are the browser's own, and stay with the keyboard.
            if case .shortcut? = DesktopRequest.parse(request) { return nil }
            return .steps([.small(.keys(keys))])
        }
        if words.count >= 3, ["switch", "go", "change", "move"].contains(words[0]), words[1] == "to", words.contains("tab") {
            var name = words.dropFirst(2)
            if name.first == "the" || name.first == "my" { name = name.dropFirst() }
            if name.last == "tab" { name = name.dropLast() } else { return nil }
            let said = name.joined(separator: " ")
            guard !said.isEmpty, !["next", "previous", "other", "last", "first", "new", "that", "this"].contains(said) else { return nil }
            return .tab(name: said)
        }
        if let name = shownTab(words) { return .tab(name: name) }
        if case .scrollPages(let way, let count)? = HandCommand.parse(request) {
            let far = Double(count * HandCommand.pageHeight)
            switch way {
            case .up: return .steps([.scroll(dx: 0, dy: -far)])
            case .down: return .steps([.scroll(dx: 0, dy: far)])
            case .left: return .steps([.scroll(dx: -far, dy: 0)])
            case .right: return .steps([.scroll(dx: far, dy: 0)])
            }
        }
        switch DesktopRequest.parse(request) {
        case .scroll(let direction, _):
            switch direction {
            case .up: return .steps([.scroll(dx: 0, dy: -600)])
            case .down: return .steps([.scroll(dx: 0, dy: 600)])
            case .left: return .steps([.scroll(dx: -400, dy: 0)])
            case .right: return .steps([.scroll(dx: 400, dy: 0)])
            }
        case .click(let target, _): return .click(name: target)
        // In other languages too.
        case .shortcut(.reload): return .steps([.small(.reload)])
        case .shortcut(.zoomIn): return .steps([.small(.zoom(.closer))])
        case .shortcut(.zoomOut): return .steps([.small(.zoom(.wider))])
        case .findInPage: return nil
        default: return searching(request)
        }
    }

    // MARK: Searching

    /// Words that point at something, or that belong to a longer request. Then a model has to understand it.
    private static let pointing: Set<String> = [
        "my", "this", "that", "these", "those", "it", "them", "here", "tab", "tabs", "page", "pages", "inbox", "email", "emails", "mail", "message", "messages",
        "file", "files", "folder", "folders", "document", "documents", "then", "each", "all", "every", "button", "link", "section", "setting", "settings"
    ]

    private static func after(_ pattern: String, in request: String) -> String? {
        let text = request.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t.,;!?"))
        guard let range = text.range(of: "(?i)^(?:(?:please|hey|skybreak|okay|ok|and|then|now|just|can you|could you|i want to|let's)[, ]+)*(?:\(pattern))\\s+", options: .regularExpression) else { return nil }
        let rest = text[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " \"\u{201C}\u{201D}"))
        return rest.isEmpty || rest.count > 120 ? nil : rest
    }

    private static func searching(_ request: String) -> PageCommand? {
        let look = after("look up|look for", in: request)
        guard var text = look ?? after("search for|search up", in: request) else { return nil }
        for small in ["a ", "an ", "some "] where text.lowercased().hasPrefix(small) { text = String(text.dropFirst(small.count)) }
        let words = PageRisk.words(text)
        guard (1...12).contains(words.count), !["the", "whether", "if"].contains(words[0]), !words.contains(where: pointing.contains),
              HeadStart.split(request) == nil, !text.contains(". "), !(words.contains("and") && words.contains { ["open", "click", "tell", "show", "read", "add", "buy", "sort"].contains($0) }),
              Int(words[0]) == nil, !["different", "several", "two", "three", "four", "five"].contains(words[0]), !asksForMore(words) else { return nil }
        return .search(text, lookUp: after("look up", in: request) != nil)
    }

    /// "Lofi jazz and play the first one": a second request. "Search and rescue" is one thing.
    private static func asksForMore(_ words: [String]) -> Bool {
        words.indices.dropLast(2).contains { index in
            words[index] == "and" && HeadStart.afterOpening.contains(words[index + 1]) && ["the", "a", "it", "them", "one", "me", "my", "this", "that"].contains(words[index + 2])
        }
    }

    /// "Look up running shoes": what to look for on the web, when no site and nothing on a page is meant.
    public static func lookUp(_ request: String) -> String? {
        if case .search(let text, true) = parse(request), place(in: text) == nil { return text }
        return nil
    }

    /// "Pokemon cards on eBay": what to look for, and where.
    static func place(in text: String) -> (query: String, site: String)? {
        guard let on = text.range(of: " on ", options: [.backwards, .caseInsensitive]) else { return nil }
        let site = PageRisk.words(String(text[on.upperBound...])), query = String(text[..<on.lowerBound]).trimmingCharacters(in: .whitespaces)
        return site.isEmpty || site.count > 2 || query.isEmpty ? nil : (query, site.joined(separator: " "))
    }

    /// "Look up Pokemon cards on eBay" as two requests. `knows`: whether that name was opened before.
    public static func parts(_ request: String, knows: (String) -> Bool) -> [String]? {
        guard webQuery(request) == nil, let (query, site) = siteQuery(request), knows(site) else { return nil }
        return ["Open \(site)", "Search for \(query)"]
    }

    /// "Look up mugs on eBay" and "search eBay for mugs": what to look for, and the name of the site as it was said.
    public static func siteQuery(_ request: String) -> (query: String, site: String)? {
        if case .search(let text, _) = parse(request) { return place(in: text) }
        guard let rest = after("search", in: request), let middle = rest.range(of: " for ", options: .caseInsensitive), HeadStart.split(request) == nil else { return nil }
        let site = PageRisk.words(String(rest[..<middle.lowerBound])), query = String(rest[middle.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard (1...2).contains(site.count), !site.contains(where: pointing.contains), !["the", "a", "on", "in", "for", "web", "internet", "google", "online"].contains(site[0]),
              (1...12).contains(PageRisk.words(query).count), !PageRisk.words(query).contains(where: pointing.contains) else { return nil }
        return (query, site.joined(separator: " "))
    }

    /// What was typed into a search field by an exact command, without the name of the site.
    public static func query(in request: String) -> String? {
        guard case .search(let text, _) = parse(request) else { return nil }
        return place(in: text)?.query ?? text
    }

    /// The owner said where: "google ...", "search the web for ...".
    public static func webQuery(_ request: String) -> String? {
        if let text = after("(?:search|look) (?:on )?(?:the web|the internet|online|google) for|google for|do a (?:web|google) search for", in: request) {
            return HeadStart.split(request) == nil && !asksForMore(PageRisk.words(text)) ? text : nil
        }
        if case .search(let text, _) = parse(request), let (query, site) = place(in: text), ["google", "the web", "the internet", "web"].contains(site) { return query }
        guard let text = after("google", in: request), PageRisk.words(text).count >= 2, HeadStart.split(request) == nil, !asksForMore(PageRisk.words(text)) else { return nil }
        return text
    }

    /// Only for when no browser is connected. A connected one uses the search engine the owner chose.
    static func webSearch(_ query: String) -> String? {
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: query)]
        return parts?.url?.absoluteString
    }

    /// The address a request is certain to mean: one that was said, or a search on the web.
    public static func target(in request: String) -> String? { address(in: request) ?? webQuery(request).flatMap(webSearch) }

    /// The steps on this page, or nil when it is not certain which control or tab is meant. Then the quick model decides.
    public func steps(on page: PageSnapshot, tabs: [PageTab]) -> [PageAction]? {
        switch self {
        case .steps(let steps): return steps
        case .click(let name):
            let wanted = PageRisk.words(name)
            guard !wanted.isEmpty else { return nil }
            let same = page.elements.filter { PageRisk.words($0.name) == wanted }
            guard same.count == 1, same[0].disabled != true else { return nil }
            return [.click(id: same[0].id)]
        case .search(let text, let lookUp):
            var query = text
            if let (left, site) = Self.place(in: text) {
                // "On eBay" while eBay is open. Another site is for the model.
                guard PageRisk.words(site).joined() == PageRisk.site(page.host).name.replacingOccurrences(of: "-", with: "") else { return nil }
                query = left
            }
            let fields = page.elements.filter { $0.isTextField && $0.isSearch && $0.disabled != true }
            if fields.count == 1 { return [.type(id: fields[0].id, text: query), .press(key: "Enter")] }
            return fields.isEmpty && lookUp ? [.search(query)] : nil
        case .tab(let name):
            let wanted = PageRisk.words(name)
            let hits = tabs.filter { tab in
                let title = PageRisk.words(tab.title)
                let site = PageRisk.site(URL(string: tab.url)?.host?.lowercased() ?? "").name.replacingOccurrences(of: "-", with: "")
                return wanted.joined() == site || (!wanted.isEmpty && wanted.allSatisfy(title.contains))
            }
            // Three of one site: the one they used last. It only gets shown, so a wrong one costs nothing. On different sites two could be meant.
            guard Set(hits.map { URL(string: $0.url)?.host ?? "" }).count == 1,
                  let hit = hits.first(where: \.active) ?? hits.min(by: { ($0.idleMs ?? .infinity) < ($1.idleMs ?? .infinity) }) else { return nil }
            return [.switchTab(hit.id)]
        }
    }

    /// "Show me the invoices tab", "bring up my GitHub tab", "show me the tab with the recipe": its name.
    private static func shownTab(_ words: [String]) -> String? {
        var rest = words[...]
        while let first = rest.first, ["please", "can", "could", "you", "just", "hey", "ok", "okay", "and", "now"].contains(first) { rest = rest.dropFirst() }
        guard let lead = [["show", "me"], ["show"], ["bring", "me", "to"], ["bring", "up"], ["pull", "up"], ["take", "me", "to"], ["jump", "to"], ["switch", "to"], ["go", "to"], ["go", "back", "to"]]
            .first(where: { rest.starts(with: $0) }) else { return nil }
        rest = rest.dropFirst(lead.count)
        while let last = rest.last, ["please", "again", "now"].contains(last) { rest = rest.dropLast() }
        let small: Set<String> = ["the", "my", "that", "a", "of", "with", "for", "where", "has", "open"]
        if let first = rest.first, ["the", "my", "that"].contains(first), rest.dropFirst().first == "tab", rest.count > 3 { rest = rest.dropFirst(2) } else {
            guard rest.last == "tab" else { return nil }
            rest = rest.dropLast()
        }
        let name = rest.drop(while: small.contains)
        guard (1...4).contains(name.count), name.allSatisfy({ !notTabNames.contains($0) && Int($0) == nil }) else { return nil }
        return name.joined(separator: " ")
    }
    private static let notTabNames: Set<String> = [
        "next", "previous", "other", "last", "first", "second", "third", "new", "this", "that", "it", "them", "active", "current", "all", "every", "each", "my", "and", "then", "how", "which", "is", "was", "i", "right", "left",
        "open", "old", "oldest", "tab", "tabs", "playing", "to", "in", "on"
    ]

    public var isTab: Bool { if case .tab = self { return true } else { return false } }

    /// "Click Next". It works in every app that says what its buttons are called.
    public var isClick: Bool { if case .click = self { return true } else { return false } }

    public static func plainWords(_ text: String) -> [String] { PageRisk.words(text) }

    /// "Go to example.com": the address to open. Nil for anything longer, and for a name without its address.
    public static func address(in request: String) -> String? {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        let spoken = trimmed.lowercased().replacingOccurrences(of: " dot ", with: ".").split(separator: " ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",;:.!?\"'")) }.filter { !$0.isEmpty && !polite.contains($0) }
        var rest: ArraySlice<String>
        if let first = spoken.first, ["open", "visit", "abre"].contains(first) { rest = spoken.dropFirst() }
        else if spoken.count >= 3, ["go", "take"].contains(spoken[0]) {
            rest = spoken.dropFirst()
            if rest.first == "me" { rest = rest.dropFirst() }
            guard rest.first == "to" else { return nil }
            rest = rest.dropFirst()
        } else { return nil }
        if rest.first == "up" { rest = rest.dropFirst() }
        if rest.count > 1, let first = rest.first, ["my", "the", "mi"].contains(first) { rest = rest.dropFirst() }
        let target = rest.count == 1 ? rest.joined() : spelledHost(rest.joined(separator: " "))
        guard target.contains("."), let address = ActionParser.webAddress(target),
              let ending = URL(string: address)?.host?.split(separator: ".").last, ending.count >= 2, ending.allSatisfy(\.isLetter) else { return nil }
        // "open report.pdf" is a file.
        return ["pdf", "doc", "docx", "txt", "app", "xls", "xlsx", "ppt", "pptx", "png", "jpg", "zip", "csv", "md", "key", "pages", "numbers"].contains(String(ending)) ? nil : address
    }

    private static let polite: Set<String> = ["please", "hey", "skybreak", "ok", "okay", "now", "just"]
}
