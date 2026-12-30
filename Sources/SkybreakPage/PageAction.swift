import Foundation

/// One step in the browser.
public enum PageAction: Sendable, Equatable {
    case click(id: String)
    case doubleClick(id: String), rightClick(id: String)
    case drag(id: String, onto: String)
    /// A file of the owner's, by its name. Always asks.
    case upload(id: String, file: String)
    /// Points at it on the page, and waits until the owner did it themselves.
    case show(id: String, text: String)
    /// Reload, zoom, play: what a menu or a player's button does.
    case small(SmallStep)
    /// What only an app on this Mac has: its menus, its own keys. And going to one, which works from everywhere.
    case inApp(AppStep)
    case type(id: String, text: String)
    case select(id: String, option: String)
    case hover(id: String)
    case scroll(dx: Double, dy: Double)
    case press(key: String)
    case open(url: String)
    /// A search on the web, with the search engine the owner chose in the browser.
    case search(String)
    case back, forward
    case switchTab(Int), closeTab(Int)
    /// A whole list in one call to the browser.
    case closeTabs([Int]), openTabs([String]), changeTabs([Int], TabChange), reopenTabs
    /// A small script the model wrote, for anything with several tabs, pages or things.
    case run(String)
    case say(String)
    case done
    case tooHard(reason: String)
    /// The words were for somebody else. Only counts when they were marked as maybe not for the app.
    case notForMe

    public var elementID: String? {
        switch self {
        case .click(let id), .type(let id, _), .select(let id, _), .hover(let id), .doubleClick(let id), .rightClick(let id), .drag(let id, _), .upload(let id, _), .show(let id, _): return id
        default: return nil
        }
    }

    /// The same with another number, for steps that can be tried on a thing that moved.
    func on(_ id: String) -> PageAction? {
        switch self {
        case .click: return .click(id: id)
        case .type(_, let text): return .type(id: id, text: text)
        case .select(_, let option): return .select(id: id, option: option)
        case .hover: return .hover(id: id)
        case .doubleClick: return .doubleClick(id: id)
        case .rightClick: return .rightClick(id: id)
        default: return nil
        }
    }
}

extension PageAction {
    /// The owner is still talking, and this can begin all the same: it is typed again, searched again or left again in a moment.
    /// A button isn't, because "Save" with half a name is saved.
    func isPutRight(on page: PageSnapshot) -> Bool {
        switch self {
        case .open, .search, .scroll, .back, .forward, .switchTab, .hover, .show, .say, .done, .tooHard, .notForMe, .inApp(.go): return true
        case .type(let id, _): return page.element(id)?.isTextField == true
        case .click(let id): return page.element(id).map { $0.isTextField || $0.isSearch || $0.role == "link" && page.app == nil } ?? false
        case .press(let key): return !["Enter", "Space"].contains(key) || page.elements.first { $0.focused == true }?.isSearch == true
        default: return false
        }
    }
}

/// Reads the quick model's answer as it arrives: one action per line, each handed on once, as soon as its line ends.
public struct ActionParser: Sendable {
    public enum Line: Sendable, Equatable {
        case action(PageAction)
        /// Ends this answer and asks the page loop for a fresh observation.
        case wait
        case when(String, String)
        /// Starts like a step but isn't a whole one. Never guessed at.
        case unreadable
    }

    private var tail = ""
    private var seen: Set<String> = []
    /// The lines of a script that has begun and not ended.
    private var script: [String]?

    public init() {}

    public mutating func feed(_ piece: String) -> [Line] {
        tail += piece.replacingOccurrences(of: "\r\n", with: "\n")
        var out: [Line] = []
        while let end = tail.firstIndex(of: "\n") {
            let line = String(tail[..<end])
            tail = String(tail[tail.index(after: end)...])
            if let read = take(line) { out.append(read) }
        }
        return out
    }

    /// The last line, once the model has finished properly. Never call this after an error: half a line is not an action.
    public mutating func finish() -> [Line] {
        defer { tail = ""; script = nil }
        let last = take(tail)
        // A script without its end may have lost its second half.
        if script != nil { return [.unreadable] }
        return last.map { [$0] } ?? []
    }

    private mutating func take(_ raw: String) -> Line? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if let lines = script {
            guard ["end", "end run", "```"].contains(line.lowercased()) else {
                if !(lines.isEmpty && line.hasPrefix("```")) { script = lines + [raw] }
                return nil
            }
            script = nil
            let whole = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return whole.isEmpty ? .unreadable : .action(.run(whole))
        }
        if ["run", "run:"].contains(line.lowercased()) { script = []; return nil }
        if line.lowercased().hasPrefix("run ") {
            let code = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
            // Backticks around the whole line are the model's, inside it they are JavaScript's.
            return code.isEmpty ? .unreadable : .action(.run(code))
        }
        if line.isEmpty || line.hasPrefix("```") { return nil }
        while let first = line.first, "-*•`".contains(first) { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
        while line.hasSuffix("`") { line = String(line.dropLast()) }
        if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }), dot != line.startIndex, line[..<dot].allSatisfy(\.isNumber) {
            line = String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
        }
        if line.isEmpty { return nil }
        if ["wait", "wait()"].contains(line.lowercased()) { return .wait }
        if line.lowercased().hasPrefix("when ") {
            let tail = line.dropFirst(5)
            guard tail.first == "\"", let end = tail.dropFirst().firstIndex(of: "\""),
                  case .click(let id)? = Self.read(tail[tail.index(after: end)...].trimmingCharacters(in: .whitespaces))
            else { return .unreadable }
            let cue = String(tail[tail.index(after: tail.startIndex)..<end])
            return (2...100).contains(cue.count) ? .when(cue, id) : .unreadable
        }
        guard let action = Self.read(line) ?? Self.called(line) else {
            // "Sure, here you go:" is chatter. A broken step is not: what comes after it may depend on it.
            let first = line.prefix { !$0.isWhitespace }.lowercased()
            return first == "wait" || Self.verbs.contains(first) ? .unreadable : nil
        }
        switch action {
        case .scroll, .press, .back, .forward, .small, .inApp(.keys): break
        default:
            guard seen.insert("\(action)").inserted else { return nil }
        }
        return .action(action)
    }

    private static let verbs: Set<String> = [
        "click", "hover", "type", "select", "scroll", "press", "open", "search", "back", "forward", "tab", "close", "say", "done", "too_hard", "not_for_me", "run",
        "double_click", "right_click", "drag", "upload", "show", "reload", "zoom", "move_tab", "play", "pause", "skip", "save_pdf", "menu", "app"
    ]

    /// `say("Hello")` instead of `say "Hello"`. Models mix them up, because in a script the same words are functions. It was
    /// passed over as chatter, and the "done" after it counted. With more inside than an id and words, it is a script of one line.
    private static func called(_ line: String) -> PageAction? {
        let line = line.hasSuffix(";") ? String(line.dropLast()) : line
        guard line.hasSuffix(")"), let open = line.firstIndex(of: "(") else { return nil }
        let word = line[..<open].lowercased(), inside = line[line.index(after: open)...].dropLast().trimmingCharacters(in: .whitespaces)
        guard verbs.contains(word), word != "run" else { return nil }
        var rest = inside
        if let comma = inside.firstIndex(of: ","), let id = elementID(Substring(inside[..<comma].trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))) {
            rest = id + " " + inside[inside.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        } else if let id = elementID(Substring(inside.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))) { rest = id }
        return read(word + " " + rest) ?? (inside.isEmpty ? nil : .run(line))
    }

    static func read(_ line: String) -> PageAction? {
        let cut = line.firstIndex(where: \.isWhitespace) ?? line.endIndex
        let word = line[..<cut].lowercased()
        let rest = line[cut...].trimmingCharacters(in: .whitespaces)
        switch word {
        case "click":
            return onlyID(rest).map { .click(id: $0) }
        case "hover":
            return onlyID(rest).map { .hover(id: $0) }
        case "double_click":
            return onlyID(rest).map { .doubleClick(id: $0) }
        case "right_click":
            return onlyID(rest).map { .rightClick(id: $0) }
        case "drag":
            let ends = rest.split(whereSeparator: \.isWhitespace).filter { !["to", "onto"].contains($0.lowercased()) }
            guard ends.count == 2, let from = elementID(ends[0]), let onto = elementID(ends[1]), from != onto else { return nil }
            return .drag(id: from, onto: onto)
        case "upload":
            return idAndText(rest).flatMap { $1.isEmpty ? nil : .upload(id: $0, file: $1) }
        case "show":
            return idAndText(rest).flatMap { $1.isEmpty ? nil : .show(id: $0, text: $1) }
        case "reload", "zoom", "move_tab", "play", "pause", "skip", "save_pdf":
            return SmallStep.read(word, rest).map { .small($0) }
        case "menu", "app":
            return AppStep.read(word, rest).map { .inApp($0) }
        case "type":
            return idAndText(rest).map { .type(id: $0, text: $1) }
        case "select":
            return idAndText(rest).flatMap { $1.isEmpty ? nil : .select(id: $0, option: $1) }
        case "scroll":
            switch rest.lowercased() {
            case "down": return .scroll(dx: 0, dy: 600)
            case "up": return .scroll(dx: 0, dy: -600)
            case "left": return .scroll(dx: -400, dy: 0)
            case "right": return .scroll(dx: 400, dy: 0)
            case "bottom": return .scroll(dx: 0, dy: 100_000)
            case "top": return .scroll(dx: 0, dy: -100_000)
            default: return nil
            }
        case "press":
            let key = rest.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if key.contains("+") { return KeyCombination(key).map { .small(.keys($0)) } ?? AppStep.read("press", key).map { .inApp($0) } }
            // Only an app uses these. A page never sees them.
            if ["delete", "backspace"].contains(key) || key.first == "f" && Int(key.dropFirst()).map({ (1...19).contains($0) }) == true { return .inApp(.keys(key)) }
            return keys[key].map { .press(key: $0) }
        case "open":
            return webAddress(quoted(rest) ?? rest).map { .open(url: $0) }
        case "search":
            guard let text = quoted(rest)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 200 else { return nil }
            return .search(text)
        case "back": return rest.isEmpty ? .back : nil
        case "forward": return rest.isEmpty ? .forward : nil
        case "tab": return tabNumber(rest).map { .switchTab($0) }
        case "close":
            let words = rest.split(separator: " ")
            guard words.count == 2, words[0].lowercased() == "tab" else { return nil }
            return tabNumber(String(words[1])).map { .closeTab($0) }
        case "say":
            guard let text = quoted(rest), !text.isEmpty else { return nil }
            return .say(text)
        case "done": return rest.isEmpty || rest == "." ? .done : nil
        case "not_for_me": return rest.isEmpty || rest == "." ? .notForMe : nil
        case "too_hard":
            return .tooHard(reason: quoted(rest) ?? rest)
        default: return nil
        }
    }

    private static let keys: [String: String] = [
        "enter": "Enter", "return": "Enter", "escape": "Escape", "esc": "Escape", "tab": "Tab", "space": "Space",
        "up": "Up", "arrowup": "Up", "down": "Down", "arrowdown": "Down", "left": "Left", "arrowleft": "Left",
        "right": "Right", "arrowright": "Right", "pageup": "PageUp", "pagedown": "PageDown", "home": "Home", "end": "End"
    ]

    private static func elementID(_ text: Substring) -> String? {
        let id = text.lowercased()
        guard id.hasPrefix("e"), id.count > 1, id.count < 10, id.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    /// `e12`, or `e12 "Sign in"` when the model adds the name. Anything else after the id is not trusted.
    private static func onlyID(_ rest: String) -> String? {
        let cut = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
        guard let id = elementID(rest[..<cut]) else { return nil }
        let more = rest[cut...].trimmingCharacters(in: .whitespaces)
        return more.isEmpty || quoted(more) != nil ? id : nil
    }

    private static func idAndText(_ rest: String) -> (String, String)? {
        guard let cut = rest.firstIndex(where: \.isWhitespace), let id = elementID(rest[..<cut]),
              let text = quoted(rest[cut...].trimmingCharacters(in: .whitespaces)) else { return nil }
        return (id, text)
    }

    private static func tabNumber(_ text: String) -> Int? {
        guard let number = Int(text), number >= 0 else { return nil }
        return number
    }

    /// The text between the quotes. Nil when the closing quote is missing, because then part of the text is too.
    static func quoted(_ text: String) -> String? {
        guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return nil }
        if let decoded = try? JSONDecoder().decode([String].self, from: Data("[\(text)]".utf8)), decoded.count == 1 { return decoded[0] }
        let inner = String(text.dropFirst().dropLast())
        // `"half \"` ends on an escaped quote, so the real end never came.
        return inner.hasSuffix("\\") ? nil : inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
    }

    /// A web address, or nil. Only http and https, and no name or password inside it.
    public static func webAddress(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 2_000, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, host.contains(".") || host == "localhost", url.user == nil, url.password == nil else { return nil }
        return full
    }
}
