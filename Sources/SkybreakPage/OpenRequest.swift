import CloudglideCore
import Foundation

/// "Open Discord in my Chrome tab": what to open, and where it was asked for.
/// Also understands the correction that so often follows: "no, the web app", "in Chrome".
public struct OpenRequest: Sendable, Equatable {
    public enum Place: Sendable, Equatable {
        /// A tab. Nil means whichever browser is in use.
        case browser(String?)
        /// A website installed as an app of its own, the way Chrome does it.
        case webApp
        case app
    }

    /// As it was said, in small letters.
    public let name: String
    public let place: Place?
    /// "In a new tab", "a new window": also when that site is open already.
    public let newTab: Bool
    /// That new place is a window of its own.
    public let newWindow: Bool

    public init(name: String, place: Place?, newTab: Bool = false, newWindow: Bool = false) {
        self.name = name
        self.place = place
        self.newTab = newTab || newWindow
        self.newWindow = newWindow
    }

    private static let politeWords: Set<String> = [
        "please", "hey", "skybreak", "ok", "okay", "now", "just", "can", "could", "would", "will", "you", "try", "to", "i", "want", "need", "let", "s", "lets", "me", "go", "ahead", "and", "then", "also", "so", "um", "uh", "oh", "yeah"
    ]
    private static let verbs: Set<String> = ["open", "launch", "start", "abre"]
    private static let small: Set<String> = ["my", "the", "a", "an", "new", "up", "mi", "another"]
    /// How browsers are called. The app fills this in with the ones that are on this Mac.
    public static let browserNames = BrowserNames()
    private static var browsers: [String] { browserNames.all }
    /// "Open the next tab" is about a tab, not about something called "next".
    private static let notNames: Set<String> = ["next", "previous", "other", "last", "first", "second", "third", "it", "that", "this", "one", "them", "same"]
    private static let linking: Set<String> = ["and", "then", "also", "after", "or"]

    /// Nil unless the whole request is to open one thing.
    public static func parse(_ request: String) -> OpenRequest? {
        guard let open = read(request), !open.name.isEmpty else { return nil }
        let words = open.name.split(separator: " ").map(String.init)
        guard words.count <= 4, !notNames.contains(words[0]), !words.contains(where: linking.contains) else { return nil }
        return open
    }

    /// "Go to Amazon", "pull up YouTube". It can also be a link or a place on the page, so it only counts for a name that is known.
    public static func visit(_ request: String) -> OpenRequest? {
        let lead: Set<String> = ["please", "hey", "skybreak", "ok", "okay", "can", "could", "would", "you", "now", "just", "and", "then", "um", "uh", "oh", "yeah", "so", "also"]
        let words = Array(PageRisk.words(request).drop(while: lead.contains))
        for start in [["go", "to"], ["go", "on"], ["go", "into"], ["go", "over", "to"], ["head", "over", "to"], ["hop", "on"], ["jump", "to"], ["switch", "to"], ["switch", "over", "to"], ["take", "me", "to"], ["get", "me", "to"], ["head", "to"], ["pull", "up"], ["bring", "up"], ["visit"]] where words.count > start.count && Array(words.prefix(start.count)) == start {
            let name = words.dropFirst(start.count).drop(while: small.contains).filter { $0 != "please" }
            guard (1...4).contains(name.count), !notNames.contains(name[0]), !name.contains(where: linking.contains) else { return nil }
            return OpenRequest(name: name.joined(separator: " "), place: nil)
        }
        return nil
    }

    /// Like `parse`, but the name can be empty or "it".
    private static func read(_ request: String) -> OpenRequest? {
        guard request.count < 200 else { return nil }
        let words = Array(PageRisk.words(request).drop(while: politeWords.contains))
        guard let verb = words.first, verbs.contains(verb) else { return nil }
        let (rest, place) = takePlace(Array(words.dropFirst()).filter { $0 != "please" && $0 != "instead" })
        let new = newPlace(words)
        return OpenRequest(name: rest.drop(while: small.contains).joined(separator: " "), place: place, newTab: new == "tab", newWindow: new == "window")
    }

    private static let fresh: Set<String> = ["new", "another", "separate", "fresh"]
    /// "A new Google Docs window", "in another tab": which of the two.
    private static func newPlace(_ words: [String]) -> String? {
        words.indices.first { ["tab", "window"].contains(words[$0]) && words[..<$0].suffix(4).contains(where: fresh.contains) }.map { words[$0] }
    }

    /// "Open a new Google Docs": a tab, a window or something else is still to come, so this isn't the whole of it yet.
    static func isHalfSaid(_ request: String) -> Bool {
        let words = Array(PageRisk.words(request).drop(while: politeWords.contains)).dropFirst()
        return words.drop { ["me", "up", "a"].contains($0) }.first.map(fresh.contains) == true && newPlace(Array(words)) == nil
    }

    /// Takes "in my Chrome tab", "web app" or "app" off the end.
    private static func takePlace(_ words: [String]) -> ([String], Place?) {
        func ends(_ list: [String], _ tail: String) -> [String]? {
            let tail = tail.split(separator: " ").map(String.init)
            return list.count >= tail.count && Array(list.suffix(tail.count)) == tail ? Array(list.dropLast(tail.count)) : nil
        }
        func trimmed(_ list: [String]) -> [String] {
            var list = list
            while let last = list.last, small.contains(last) || fresh.contains(last) || ["in", "on", "with", "using", "inside", "from", "as", "for", "s"].contains(last) { list.removeLast() }
            return list
        }
        for tail in ["web app", "webapp", "web application", "browser app"] {
            if let left = ends(words, tail) {
                var left = trimmed(left)
                for browser in browsers { if let shorter = ends(left, browser) { left = trimmed(shorter); break } }
                return (left, .webApp)
            }
        }
        for browser in browsers {
            if let left = ends(words, browser + " app") { return (trimmed(left), left.isEmpty ? .app : .webApp) }
            for tail in ["", " tab", " tabs", " browser", " window", " website"] {
                guard let left = ends(words, browser + tail) else { continue }
                // "The Discord web app in Chrome", "the Discord app in Chrome".
                let (name, inner) = takePlace(trimmed(left))
                return (name, inner == .webApp ? .webApp : .browser(browser == "google chrome" ? "chrome" : browser))
            }
        }
        for tail in ["web browser", "browser tab", "browser window", "browser", "website", "web site", "web version", "web page", "webpage", "internet", "web", "tab"] {
            if let left = ends(words, tail) { return (trimmed(left), .browser(nil)) }
        }
        for tail in ["mac app", "desktop app", "real app", "normal app", "app", "application"] {
            if let left = ends(words, tail) { return (trimmed(left), .app) }
        }
        // Sites and apps both have windows, so this says nothing about which of the two it is.
        for tail in ["window", "windows"] {
            if let left = ends(words, tail) { return (trimmed(left), nil) }
        }
        return (words, nil)
    }

    /// The same request as one plain line, for the screen and for the models.
    public var line: String {
        let shown = name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        let new = newWindow ? "window" : "tab"
        switch place {
        case nil where newTab: return "Open \(shown) in a new \(new)"
        case nil: return "Open \(shown)"
        case .browser(nil) where newWindow: return "Open \(shown) in a new browser window"
        case .browser(nil) where newTab: return "Open \(shown) in a new tab"
        case .browser(let browser?) where newTab: return "Open \(shown) in a new \(browser.prefix(1).uppercased() + browser.dropFirst()) \(new)"
        case .app: return "Open the \(shown) app"
        case .webApp: return "Open the \(shown) web app"
        case .browser(nil): return "Open \(shown) in my browser"
        case .browser(let browser?): return "Open \(shown) in \(browser.prefix(1).uppercased() + browser.dropFirst())"
        }
    }

    // MARK: Corrections

    private static let around: Set<String> = small.union(politeWords).union([
        "no", "nope", "not", "actually", "sorry", "wait", "mean", "meant", "said", "instead", "it", "that", "this", "one", "use", "put", "do", "is", "be",
        "in", "on", "with", "like", "stop", "version", "but", "for", "rather", "s", "wrong", "open", "launch", "start", "wanted", "was"
    ])

    /// What `request` becomes after `words`, or nil when the words are about something else.
    /// "Open Discord", then "no, in my Chrome tab": open Discord in Chrome.
    public static func amend(_ request: String, with words: String) -> OpenRequest? {
        guard let before = parse(request) else { return nil }
        var said = PageRisk.words(words)
        guard !said.isEmpty, said.count <= 14 else { return nil }
        let corrects = !Set(said.prefix(3)).isDisjoint(with: ["no", "nope", "not", "actually", "sorry", "wait", "meant", "mean", "wrong", "stop"])
        // "Not the app, the web app": what is not wanted comes first.
        if let not = said.firstIndex(of: "not"), let end = said[not...].firstIndex(where: { ["app", "tab", "browser", "one", "website"].contains($0) }), end + 1 < said.count,
           said[(end + 1)...].contains(where: { !around.contains($0) }) {
            said.removeSubrange(not...end)
        }
        let start = said.drop { !verbs.contains($0) }
        if !start.isEmpty, said.prefix(while: { !verbs.contains($0) }).allSatisfy(around.contains), let whole = read(start.joined(separator: " ")) {
            let same = whole.name.isEmpty || notNames.contains(whole.name) || whole.name == before.name
            if same { return whole.place.map { OpenRequest(name: before.name, place: $0, newTab: before.newTab, newWindow: before.newWindow) } }
            // "No, open Slack" is a new request in place of the old one.
            return corrects ? parse(start.joined(separator: " ")) : nil
        }
        let (rest, place) = takePlace(said.filter { $0 != "please" && $0 != "instead" })
        guard var place else { return nil }
        // "Not the app" and nothing else: then the website.
        if rest.last(where: { !small.contains($0) }) == "not" { place = place == .app ? .browser(nil) : .app }
        let known = Set(before.name.split(separator: " ").map(String.init)).union(around)
        return rest.allSatisfy(known.contains) ? OpenRequest(name: before.name, place: place, newTab: before.newTab, newWindow: before.newWindow) : nil
    }

    // MARK: Websites

    /// An open tab that has this name: its site, or a word in front of it, or the start or end of its title.
    /// Nil when two different sites could be meant.
    public func openTab(in tabs: [PageTab]) -> PageTab? {
        let wanted = PageRisk.words(name)
        guard !wanted.isEmpty else { return nil }
        let joined = wanted.joined()
        func fits(_ tab: PageTab) -> Bool {
            let host = URL(string: tab.url)?.host?.lowercased() ?? ""
            if PageRisk.site(host).name.replacingOccurrences(of: "-", with: "") == joined { return true }
            // "Inbox (3) - Example Mail" is Example Mail.
            let title = PageRisk.words(tab.title)
            return title.count >= wanted.count && (Array(title.suffix(wanted.count)) == wanted || title == wanted)
        }
        let hits = tabs.filter(fits)
        guard Set(hits.map { URL(string: $0.url)?.host ?? "" }).count == 1 else { return nil }
        return hits.first(where: \.active) ?? hits.min { ($0.idleMs ?? 0) < ($1.idleMs ?? 0) }
    }

    /// Whether the open tab is the one they mean. Not when it is only the front page of the maker, and they always go to another site of that name:
    /// slack.com is open, and their Slack is app.slack.com.
    public static func isFront(_ tab: PageTab) -> Bool { Places.frontPage(tab.url) != nil }
    public static func isRight(_ tab: PageTab, usual: String?) -> Bool {
        guard let usual, isFront(tab) else { return true }
        return self.tab(for: usual, in: [tab]) != nil
    }

    /// An open tab on this site, so that opening it again doesn't lose the place. The front one wins.
    public static func tab(for address: String, in tabs: [PageTab]) -> PageTab? {
        func host(_ text: String) -> String {
            let host = URL(string: text)?.host?.lowercased() ?? ""
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        let wanted = host(address)
        guard !wanted.isEmpty else { return nil }
        let hits = tabs.filter { host($0.url) == wanted }
        return hits.first(where: \.active) ?? hits.first
    }
}

/// Names of browsers as they are said, in small letters, the longest first.
public final class BrowserNames: @unchecked Sendable {
    private let lock = NSLock()
    private var names = ["google chrome", "chrome", "safari", "firefox", "brave", "edge", "arc"]
    public init() {}
    public var all: [String] { lock.withLock { names } }

    /// "Google Chrome" is also called Chrome, "Microsoft Edge" Edge and "Brave Browser" Brave.
    public static func spoken(_ name: String) -> [String] {
        let makers: Set<String> = ["google", "microsoft", "mozilla", "apple", "browser", "the"]
        let words = PageRisk.words(name)
        let short = words.filter { !makers.contains($0) }.joined(separator: " ")
        return Array(Set([words.joined(separator: " "), short])).filter { $0.count > 2 }
    }

    /// `installed`: the names of the apps that open web pages here. Known names stay, so that a missing one can be said.
    public func add(_ installed: [String]) {
        let more = installed.flatMap(Self.spoken)
        lock.withLock { names = Array(Set(names + more)).sorted { ($0.count, $0) > ($1.count, $1) } }
    }
}
