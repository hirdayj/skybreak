import CloudglideCore
import Foundation

public enum TabChange: String, Codable, Sendable, CaseIterable {
    case pin, unpin, mute, unmute, sleep, group, ungroup, newWindow

    func label(_ count: Int) -> String {
        let tabs = count == 1 ? "a tab" : "\(count) tabs"
        switch self {
        case .pin: return "Pin \(tabs)"
        case .unpin: return "Unpin \(tabs)"
        case .mute: return "Mute \(tabs)"
        case .unmute: return "Unmute \(tabs)"
        case .sleep: return "Put \(tabs) to sleep"
        case .group: return "Group \(tabs)"
        case .ungroup: return "Ungroup \(tabs)"
        case .newWindow: return "Move \(tabs) to a new window"
        }
    }
}

/// Every open tab, in one answer. `tabs` includes the ones no model may hear about, marked `sensitive`.
public struct TabList: Sendable, Equatable {
    public var tabs: [PageTab]
    /// Private tabs are only counted.
    public var privateTabs: Int

    public init(_ tabs: [PageTab], privateTabs: Int = 0) {
        self.tabs = tabs
        self.privateTabs = privateTabs
    }

    /// What a model may see.
    public var open: [PageTab] { tabs.filter { $0.sensitive != true } }
}

public struct ClosedTab: Codable, Sendable, Equatable {
    public let id: Int
    public let url: String
    public let title: String
    public var windowId: Int?
    public var index: Int?
    public var pinned: Bool?
    /// The page the job is on. A new tab comes in the window of that one, also when its owner is in another by now.
    public var beside: Int?

    public init(id: Int, url: String, title: String, windowId: Int? = nil, index: Int? = nil, pinned: Bool? = nil, beside: Int? = nil) {
        self.beside = beside
        self.id = id
        self.url = url
        self.title = title
        self.windowId = windowId
        self.index = index
        self.pinned = pinned
    }
}

public struct ClosedTabs: Codable, Sendable, Equatable {
    public var closed: [ClosedTab]
    /// Their page asked something first, so they are still there.
    public var stayed: [Int]

    public init(closed: [ClosedTab], stayed: [Int] = []) {
        self.closed = closed
        self.stayed = stayed
    }
}

public struct TabText: Codable, Sendable, Equatable {
    public let id: Int
    public var title: String?
    public var url: String?
    public var text: String?
    /// Why there is no text.
    public var error: String?

    public init(id: Int, title: String? = nil, url: String? = nil, text: String? = nil, error: String? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.text = text
        self.error = error
    }
}

/// The tabs closed last, so that "bring them back" works. In memory only.
public final class ClosedTabMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var batches: [[ClosedTab]] = []

    public init() {}

    public func keep(_ tabs: [ClosedTab]) {
        // A new tab or one of Chrome's own pages has nothing to bring back.
        let real = tabs.filter { ActionParser.webAddress($0.url) != nil }
        guard !real.isEmpty else { return }
        lock.withLock {
            batches.append(real)
            if batches.count > 10 { batches.removeFirst() }
        }
    }

    public var last: [ClosedTab]? { lock.withLock { batches.last } }
    public func forgetLast() { lock.withLock { _ = batches.popLast() } }
}

/// Requests about tabs that are exact enough to need no model. Which tabs they mean is decided from the real list.
public enum TabCommand: Sendable, Equatable {
    /// All but the one in front.
    case closeOthers
    /// All that aren't in front in a window, pinned or playing something.
    case closeInactive
    case closeAll
    case closeDuplicates
    case reopen
    /// The one in front.
    case closeThis
    /// "Close the YouTube tab": the words of the name. `all`: "tabs".
    case closeNamed([String], all: Bool)

    private static let notNames: Set<String> = [
        "tab", "tabs", "except", "but", "not", "besides", "apart", "than", "from", "with", "about", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "last", "first", "second", "third", "next", "previous", "new", "newest", "old", "older", "oldest", "left", "right", "current", "active", "inactive", "unused",
        "background", "empty", "private", "pinned", "duplicate", "duplicated", "double", "extra", "few", "couple", "some", "any", "both", "group"
    ]

    private static let polite: Set<String> = [
        "please", "hey", "skybreak", "ok", "okay", "now", "just", "can", "could", "you", "and", "then", "also", "my", "the", "of", "for", "me", "chrome", "browser", "in", "up",
        "go", "ahead", "want", "to", "i", "all", "every", "other", "open", "those", "these", "them", "that", "are", "right"
    ]

    public static func parse(_ request: String) -> TabCommand? {
        let words = PageRisk.words(request)
        guard words.count <= 16 else { return nil }
        let has = Set(words)
        let left = words.filter { !polite.contains($0) }
        let core = left.joined(separator: " ")
        if ["reopen tabs", "reopen tab", "reopen closed tabs", "reopen closed tab", "bring tabs back", "bring tab back", "bring back tabs", "bring back tab", "bring closed tabs back",
            "bring back closed tabs", "reopen tabs just closed", "undo closing tabs", "restore tabs", "restore closed tabs", "bring back tabs closed", "bring tabs closed back", "reopen tabs closed"].contains(core) { return .reopen }
        guard let first = left.first, ["close", "shut"].contains(first), has.contains("tab") || has.contains("tabs") else { return nil }
        let name = Array(left.dropFirst())
        // "That tab" and "the right tab" are not certain. "This tab" is.
        if ["tab", "current tab", "active tab"].contains(name.joined(separator: " ").replacingOccurrences(of: "this ", with: "")),
           has.isDisjoint(with: ["that", "those", "these", "them", "other", "right", "all", "every"]) { return .closeThis }
        if let last = name.last, ["tab", "tabs"].contains(last), (2...4).contains(name.count), has.isDisjoint(with: ["this", "that", "those", "these", "them", "other", "right"]),
           name.dropLast().allSatisfy({ !notNames.contains($0) && Int($0) == nil }) {
            return .closeNamed(Array(name.dropLast()), all: last == "tabs")
        }
        switch name.joined(separator: " ") {
        case "inactive tabs", "unused tabs", "background tabs": return .closeInactive
        case "duplicate tabs", "duplicated tabs", "double tabs": return .closeDuplicates
        case "tabs except this one", "tabs but this one", "tab except this one", "tab but this one", "tabs except this", "tabs but this", "tab except this",
             "tab but this", "tabs except one", "tab except one", "tabs except current one", "tabs except active one", "tabs apart from this one":
            return .closeOthers
        case "tabs":
            // "To the right", "those": which ones is not in the words. "Right now" is only a hurry.
            let right = has.contains("right") && !(" " + words.joined(separator: " ") + " ").contains(" right now ")
            if right || !has.isDisjoint(with: ["those", "these", "them", "that"]) { return nil }
            if has.contains("other") { return .closeOthers }
            return has.contains("all") || has.contains("every") ? .closeAll : nil
        default: return nil
        }
    }

    /// "Close the tab" can still become "... with the recipe". "This tab" can't.
    public static func mayGoOn(_ request: String) -> Bool { parse(request) == .closeThis && PageRisk.words(request).contains("the") && !PageRisk.words(request).contains("current") }

    /// The step for the tabs that are open now. Nil when there is nothing to do.
    public func step(for list: TabList) -> PageAction? {
        let open = list.open
        func close(_ tabs: [PageTab]) -> PageAction? { tabs.isEmpty ? nil : .closeTabs(tabs.map(\.id)) }
        switch self {
        case .reopen: return .reopenTabs
        case .closeAll: return close(open)
        case .closeThis: return close(open.filter(\.active))
        case .closeNamed(let words, let all):
            let hits = open.filter { Self.named(words, $0, strict: all && words.count == 1) }
            // Two of them, and only one is meant: that is not certain.
            return hits.count == 1 || all ? close(hits) : nil
        case .closeOthers:
            // Nothing in front (a private window, say): then it isn't clear which one stays.
            guard list.tabs.contains(where: \.active) else { return nil }
            return close(open.filter { !$0.active })
        case .closeInactive:
            return close(open.filter { !$0.active && $0.shown != true && $0.pinned != true && $0.audible != true })
        case .closeDuplicates:
            var kept: [String: PageTab] = [:]
            var extra: [PageTab] = []
            for tab in open.sorted(by: { ($0.active ? 0 : 1, $0.idleMs ?? 0) < ($1.active ? 0 : 1, $1.idleMs ?? 0) }) where !tab.url.isEmpty {
                if kept[tab.url] == nil { kept[tab.url] = tab } else { extra.append(tab) }
            }
            return close(extra)
        }
    }

    /// Its site has that name, or its title ends with it. "Shopping" is not "Google Shopping". `strict`: only the site.
    private static func named(_ words: [String], _ tab: PageTab, strict: Bool) -> Bool {
        if PageRisk.site(URL(string: tab.url)?.host?.lowercased() ?? "").name.replacingOccurrences(of: "-", with: "") == words.joined() { return true }
        if strict { return false }
        var title = tab.title
        for line in [" \u{2013} ", " \u{2014} ", " | ", " \u{00B7} "] { title = title.replacingOccurrences(of: line, with: " - ") }
        return PageRisk.words(title.components(separatedBy: " - ").last ?? "") == words
    }

    /// When it finds nothing, something else has a go: the keys for the tab in front, the quick model for a name.
    var isCertain: Bool {
        switch self {
        case .closeThis, .closeNamed: return false
        default: return true
        }
    }

    var nothingToDo: String {
        switch self {
        case .reopen: return "I haven't closed any tabs."
        case .closeDuplicates: return "No two tabs show the same page."
        default: return "There are no other tabs to close."
        }
    }
}

/// Whether a request is about tabs or windows and not about a page. Then it needs no page, and works from any app.
public enum TabTalk {
    public static func isAboutTabs(_ request: String) -> Bool {
        let words = PageRisk.words(request)
        guard words.contains("tabs") || words.contains("tab") || words.contains("pestanas") else { return false }
        return !words.contains("key")
    }

    /// "Show me the tab with the recipe": they want it in front of them, and not to hear about it.
    package static func shows(_ request: String) -> Bool {
        let words = PageRisk.words(request)
        guard isAboutTabs(request), words.count <= 16, let verb = words.firstIndex(where: { ["show", "switch", "bring", "pull", "take", "go", "jump", "open", "find"].contains($0) }) else { return false }
        return verb <= 4 && !words.contains("how") && !words.contains("close")
    }
    static let mustShow = "the person wants that tab in front of them, and hearing about it isn't seeing it. Write tab with its number, also when it is \"this one\" already: its window may be behind another. Then write done"
}
