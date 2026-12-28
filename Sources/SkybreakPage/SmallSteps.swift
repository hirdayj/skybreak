import Foundation

/// What a menu or a player's button does. Each is one call to the browser, and none needs a model when it is said plainly.
public enum SmallStep: Sendable, Equatable {
    public enum Zoom: Sendable, Equatable {
        case closer, wider, normal, percent(Int)
        /// What the extension calls it.
        public var word: String {
            switch self {
            case .closer: return "in"
            case .wider: return "out"
            case .normal: return "reset"
            case .percent(let size): return String(size)
            }
        }
    }
    public enum Place: String, Sendable, Equatable { case left, right, first, last }

    case reload
    case zoom(Zoom)
    /// The tab in front, among the others.
    case moveTab(Place)
    case play, pause
    /// Forward, or back when it is less than nothing.
    case skip(seconds: Double)
    case savePDF
    /// Several keys at once, for a shortcut of the page itself.
    case keys(KeyCombination)

    public var isPlayer: Bool {
        switch self {
        case .play, .pause, .skip: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .reload: return "Reload the page"
        case .zoom(.closer): return "Zoom in"
        case .zoom(.wider): return "Zoom out"
        case .zoom(.normal): return "Normal size"
        case .zoom(.percent(let size)): return "Zoom to \(size)%"
        case .moveTab: return "Move the tab"
        case .play: return "Play"
        case .pause: return "Pause"
        case .skip(let seconds): return "\(seconds < 0 ? "Go back" : "Skip") \(Int(abs(seconds).rounded())) seconds"
        case .savePDF: return "Save as PDF"
        case .keys(let keys): return "Press \(keys.shown)"
        }
    }

    // MARK: From a model's line

    /// `zoom in`, `move_tab left`, `skip -10`, `play`. Nil when it isn't a whole one.
    static func read(_ word: String, _ rest: String) -> SmallStep? {
        let rest = rest.lowercased()
        switch word {
        case "reload": return rest.isEmpty ? .reload : nil
        case "play": return rest.isEmpty ? .play : nil
        case "pause": return rest.isEmpty ? .pause : nil
        case "save_pdf": return rest.isEmpty ? .savePDF : nil
        case "move_tab": return Place(rawValue: rest).map { .moveTab($0) }
        case "skip": return Double(rest).flatMap { $0 != 0 && abs($0) <= 36_000 ? .skip(seconds: $0) : nil }
        case "zoom":
            switch rest {
            case "in": return .zoom(.closer)
            case "out": return .zoom(.wider)
            case "reset": return .zoom(.normal)
            default: return size(rest.hasSuffix("%") ? String(rest.dropLast()) : rest)
            }
        default: return nil
        }
    }

    private static func size(_ text: String) -> SmallStep? {
        guard let percent = Int(text), (25...500).contains(percent) else { return nil }
        return .zoom(percent == 100 ? .normal : .percent(percent))
    }

    // MARK: From the owner's words

    /// `words`: in small letters, without "please" and the like. Only what can't mean anything else.
    static func said(_ words: [String]) -> SmallStep? {
        // "Refresh the page now" and "zoom in a bit" say no more than without the small words.
        let core = words.filter { !small.contains($0) }.joined(separator: " ")
        // "Play again" is a game's button, and "play a video" is one that isn't here yet.
        if !Set(words).isDisjoint(with: ["again", "a", "an"]), ["play", "start", "resume", "pause", "stop"].contains(where: { core.hasPrefix($0) }) { return nil }
        switch core {
        case "reload", "refresh", "reload page", "refresh page", "reload tab", "refresh tab", "reload site", "refresh site", "reload website", "refresh website": return .reload
        case "zoom in", "zoom in more", "zoom in further", "zoom in page", "make page bigger", "make text bigger": return .zoom(.closer)
        case "zoom out", "zoom out more", "zoom out further", "zoom out page", "make page smaller", "make text smaller": return .zoom(.wider)
        case "reset zoom", "zoom reset", "normal zoom", "actual size", "normal size", "zoom to normal", "zoom back to normal", "undo zoom": return .zoom(.normal)
        case "play", "play video", "start video", "resume video", "unpause", "unpause video", "play music", "resume music", "play song", "continue video", "keep playing video": return .play
        case "pause", "pause video", "pause music", "pause song", "stop video", "stop music", "pause podcast": return .pause
        case "play podcast", "resume podcast": return .play
        case "rewind", "skip back", "skip backward", "skip backwards", "rewind video": return .skip(seconds: -10)
        case "fast forward", "skip forward", "skip ahead", "skip forwards", "fast forward video": return .skip(seconds: 10)
        case "save as pdf", "save page as pdf", "download page as pdf", "print to pdf", "print page to pdf", "make pdf of page", "save pdf of page", "export page as pdf", "save as pdf file", "print as pdf",
             "turn page into pdf", "save to pdf", "save page to pdf": return .savePDF
        default: break
        }
        if core.hasPrefix("move tab ") || core.hasPrefix("move current tab ") {
            switch core.replacingOccurrences(of: "move current tab ", with: "").replacingOccurrences(of: "move tab ", with: "") {
            case "left", "to left", "one to left", "one left": return .moveTab(.left)
            case "right", "to right", "one to right", "one right": return .moveTab(.right)
            case "to start", "to beginning", "to front", "first", "all way to left", "to far left": return .moveTab(.first)
            case "to end", "to back", "last", "all way to right", "to far right": return .moveTab(.last)
            default: return nil
            }
        }
        let left = core.split(separator: " ").map(String.init)
        if left.count >= 2, left.count <= 5, left[0] == "zoom" || left[0] == "set" && left[1] == "zoom" {
            let numbers = left.filter { Int($0) != nil }
            guard numbers.count == 1, left.allSatisfy({ ["zoom", "set", "to", "at", "percent"].contains($0) || $0 == numbers[0] }) else { return nil }
            return size(numbers[0])
        }
        return skipping(left)
    }

    /// "Skip ahead 30 seconds", "go back two minutes in the video". Without a time, "skip" could be a song or an advert.
    private static func skipping(_ words: [String]) -> SmallStep? {
        guard let unit = words.firstIndex(where: { ["second", "seconds", "sec", "secs", "minute", "minutes", "min", "mins"].contains($0) }), unit >= 2,
              let count = Int(words[unit - 1]) ?? numbers[words[unit - 1]], (1...600).contains(count) else { return nil }
        let end = words[(unit + 1)...].joined(separator: " ")
        guard ["", "in video", "back", "forward", "ahead", "forwards", "backward", "backwards", "further"].contains(end) else { return nil }
        let seconds = Double(count) * (words[unit].hasPrefix("m") ? 60 : 1)
        switch words[..<(unit - 1)].joined(separator: " ") {
        case "skip", "jump", "go":
            if ["back", "backward", "backwards"].contains(end) { return .skip(seconds: -seconds) }
            return ["forward", "ahead", "forwards", "further"].contains(end) || words[0] != "go" ? .skip(seconds: seconds) : nil
        case "skip forward", "skip ahead", "jump forward", "jump ahead", "fast forward", "go forward", "forward", "go ahead", "skip forwards": return .skip(seconds: seconds)
        case "skip back", "jump back", "rewind", "go back", "skip backward", "skip backwards", "back": return .skip(seconds: -seconds)
        default: return nil
        }
    }

    private static let small: Set<String> = ["the", "this", "a", "an", "it", "bit", "little", "again", "for", "me", "by"]
    private static let numbers: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "fortyfive": 45, "sixty": 60
    ]
}

/// Such as Command and K. The extension presses them in the page.
public struct KeyCombination: Sendable, Equatable {
    /// In the extension's own words, such as `cmd+shift+k`.
    public let keys: String
    let held: [String]
    let key: String

    /// `cmd+shift+k`. Nil when it isn't one, and for those that belong to the browser: a page never gets to see them.
    public init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, parts.count <= 4, let last = parts.last else { return nil }
        self.init(holding: Array(parts.dropLast()), last)
    }

    /// "Command shift K", as it was said.
    init?(spoken words: [String]) {
        guard words.count >= 2, words.count <= 5, let last = words.last else { return nil }
        // "Press option B" is an answer in a quiz.
        if words.count == 2, words[0] == "option" { return nil }
        self.init(holding: words.dropLast().filter { !["and", "plus"].contains($0) }, last)
    }

    private init?(holding: [String], _ last: String) {
        let named = holding.compactMap { Self.holds[$0] }
        guard !named.isEmpty, named.count == holding.count, Set(named).count == named.count else { return nil }
        let key = Self.others[last] ?? last
        guard Self.names[key] != nil || key.count == 1 && Self.single.contains(key) else { return nil }
        held = ["ctrl", "alt", "shift", "cmd"].filter(named.contains)
        self.key = key
        keys = (held + [key]).joined(separator: "+")
        // A lone Shift and a letter is a capital letter, not a shortcut.
        if held == ["shift"], Self.names[key] == nil { return nil }
        if held.contains("cmd"), Self.browsers.contains((held.filter { $0 != "cmd" } + [key]).joined(separator: "+")) || held == ["cmd"] && key.first?.isNumber == true { return nil }
        if held.contains("ctrl"), key == "tab" { return nil }
    }

    var shown: String {
        let signs = ["ctrl": "Control", "alt": "Option", "shift": "Shift", "cmd": "Command"]
        return (held.compactMap { signs[$0] } + [Self.names[key] ?? key.uppercased()]).joined(separator: " ")
    }

    /// Enter with a key held sends in most places, and the others delete.
    var maySend: Bool { ["enter", "backspace", "delete"].contains(key) }
    /// Known to be harmless wherever there is such a shortcut: looking for something, choosing all, making bold, undoing, moving the cursor.
    var isHarmless: Bool {
        if maySend { return false }
        if ["up", "down", "left", "right", "home", "end", "pageup", "pagedown", "escape"].contains(key) || key == "tab" && held == ["shift"] { return true }
        return ["cmd+k", "cmd+a", "cmd+b", "cmd+i", "cmd+u", "cmd+z", "shift+cmd+z", "cmd+/", "ctrl+/", "ctrl+k"].contains(keys)
    }

    /// Whether the owner said these very keys.
    func isSaid(in request: String) -> Bool {
        let words = PageRisk.words(request)
        let said = Set(words.map { Self.others[$0] ?? $0 })
        let holds = Set(words.compactMap { Self.holds[$0] })
        // A sign such as "/" isn't a word.
        let sign = key.count == 1 && "-=[]\\;',./`".contains(key)
        return held.allSatisfy(holds.contains) && (sign ? request.contains(key) || said.contains(key) : said.contains(key))
    }

    private static let single = "abcdefghijklmnopqrstuvwxyz0123456789-=[]\\;',./`"
    private static let holds: [String: String] = [
        "cmd": "cmd", "command": "cmd", "meta": "cmd", "ctrl": "ctrl", "control": "ctrl", "alt": "alt", "option": "alt", "opt": "alt", "shift": "shift"
    ]
    private static let others: [String: String] = [
        "return": "enter", "esc": "escape", "del": "delete", "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right", "slash": "/", "comma": ",", "period": ".", "dot": "."
    ]
    private static let names: [String: String] = [
        "enter": "Enter", "escape": "Escape", "tab": "Tab", "space": "Space", "backspace": "Backspace", "delete": "Delete", "up": "Up", "down": "Down", "left": "Left", "right": "Right",
        "pageup": "Page up", "pagedown": "Page down", "home": "Home", "end": "End"
    ]
    private static let browsers: Set<String> = ["t", "w", "n", "q", "l", "r", "m", "h", "c", "x", "v", "p", ",", "=", "-", "shift+t", "shift+n", "shift+w", "shift+r", "alt+i", "`", "tab", "space", "[", "]", "shift+["]
}

/// The page as a PDF, in a folder of the owner's.
public enum SavedPage {
    /// Never over a file that is there already. The page's title becomes the name, without anything that means something in a path.
    public static func name(for title: String, taken: (String) -> Bool) -> String {
        let cleaned = pageWords(title, max: 80).map { "/\\:*?\"|\u{2026}".contains($0) ? " " : String($0) }.joined()
        var base = cleaned.split(separator: " ").joined(separator: " ")
        while base.hasPrefix(".") { base = String(base.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if base.isEmpty { base = "Page" }
        if !taken(base + ".pdf") { return base + ".pdf" }
        for number in 2...999 where !taken("\(base) \(number).pdf") { return "\(base) \(number).pdf" }
        return "\(base) \(UUID().uuidString.prefix(8)).pdf"
    }

    public static func write(_ data: Data, title: String, to folder: URL) throws -> URL {
        guard data.starts(with: Data("%PDF-".utf8)) else { throw PageBrowserError.refused("the browser gave no PDF") }
        let file = folder.appendingPathComponent(name(for: title) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
        try data.write(to: file, options: [.withoutOverwriting])
        return file
    }
}
