import Foundation

/// Small commands that need no model, in any app: a click where the pointer is, a number of pages, and any key combination.
public enum HandCommand: Equatable, Sendable {
    public enum Button: String, Equatable, Sendable { case click, doubleClick, rightClick }
    case clickHere(Button)
    case scrollPages(DesktopRequest.ScrollDirection, Int)
    /// `key` as `MacOSInputController.keyCode` knows it, `modifiers` as "cmd", "shift", "opt", "ctrl".
    case keys(key: String, modifiers: [String])

    /// What one page is, in points. The real height differs from window to window.
    public static let pageHeight = 750
    static let mostPages = 20

    public static func parse(_ text: String) -> HandCommand? {
        var words = tokens(text)
        while let first = words.first, words.count > 1, ["please", "hey", "skybreak", "ok", "okay", "now", "just", "can", "could", "you"].contains(first) { words.removeFirst() }
        while words.count > 1, ["please", "thanks", "now"].contains(words.last ?? "") { words.removeLast() }
        return click(words) ?? pages(words) ?? keys(words)
    }

    /// Small letters, with the signs that name a key kept as words.
    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "\u{2318}", with: " command ").replacingOccurrences(of: "\u{21E7}", with: " shift ")
            .replacingOccurrences(of: "\u{2325}", with: " option ").replacingOccurrences(of: "\u{2303}", with: " control ")
            .replacingOccurrences(of: "+", with: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init).flatMap(split)
    }

    /// "Command-shift-T." is three words. A lone "," or "." is a key.
    private static func split(_ word: String) -> [String] {
        if word.count == 1 { return [word] }
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
        if bare.isEmpty { return [] }
        return bare.split(separator: "-").map(String.init)
    }

    // MARK: Where the pointer is

    private static func click(_ words: [String]) -> HandCommand? {
        var rest = words[...]
        let button: Button
        func drops(_ list: [String]) -> Bool {
            guard rest.starts(with: list) else { return false }
            rest = rest.dropFirst(list.count)
            return true
        }
        if drops(["double", "click"]) || drops(["doubleclick"]) || drops(["doble", "clic"]) { button = .doubleClick }
        else if drops(["right", "click"]) || drops(["rightclick"]) || drops(["clic", "derecho"]) { button = .rightClick }
        else if drops(["click"]) || drops(["clic"]) { button = .click }
        else { return nil }
        if let first = rest.first, ["on", "right", "aqui"].contains(first), rest.count > 1 { rest = rest.dropFirst() }
        let place = rest.joined(separator: " ")
        // A plain "click" could be the beginning of something, the other two are whole.
        if place.isEmpty { return button == .click ? nil : .clickHere(button) }
        return ["here", "this", "that", "there", "this one", "that one", "over here", "aqui", "esto"].contains(place) ? .clickHere(button) : nil
    }

    // MARK: Pages

    private static let numbers = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5
    ]
    private static let kinds: Set<String> = ["page", "pages", "screen", "screens", "times", "pagina", "paginas", "veces"]

    /// "Scroll down three pages", "scroll three pages up", "go down 2 screens".
    private static func pages(_ words: [String]) -> HandCommand? {
        guard let first = words.first, ["scroll", "go", "move", "page", "baja", "sube"].contains(first), (3...6).contains(words.count) else { return nil }
        var way: DesktopRequest.ScrollDirection? = first == "baja" ? .down : first == "sube" ? .up : nil
        var count: Int?
        var saysPages = false
        for word in words.dropFirst() {
            if let named = DesktopRequest.ScrollDirection(rawValue: word), way == nil { way = named }
            else if let number = numbers[word] ?? Int(word), count == nil { count = number }
            else if kinds.contains(word), !saysPages { saysPages = true }
            else if ["by", "for", "further", "more"].contains(word) { continue }
            else { return nil }
        }
        guard saysPages, let count, (1...mostPages).contains(count) else { return nil }
        // "Go three pages" may be back or forward.
        guard let way = way ?? (first == "scroll" ? .down : nil) else { return nil }
        return .scrollPages(way, count)
    }

    // MARK: Keys

    private static let modifiers = [
        "command": "cmd", "cmd": "cmd", "comando": "cmd", "shift": "shift", "option": "opt", "opt": "opt", "alt": "opt", "control": "ctrl", "ctrl": "ctrl"
    ]
    private static let named: [String: String] = [
        "enter": "return", "return": "return", "tab": "tab", "space": "space", "spacebar": "space", "escape": "escape", "esc": "escape",
        "left": "left", "right": "right", "up": "up", "down": "down", "home": "home", "end": "end", "pageup": "pageup", "pagedown": "pagedown",
        "plus": "=", "equals": "=", "minus": "-", "dash": "-", "comma": ",", "period": ".", "dot": ".", "slash": "/", "backslash": "\\", "semicolon": ";", "quote": "'",
        "delete": "delete", "backspace": "delete",
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9"
    ]

    /// "Press command shift T", "control tab". Always with Command, Option or Control: one key alone may be the name of a button.
    private static func keys(_ words: [String]) -> HandCommand? {
        var rest = words[...]
        var asked = false
        if let first = rest.first, ["press", "hit", "push", "do", "type", "pulsa", "presiona"].contains(first) { rest = rest.dropFirst(); asked = true }
        rest = rest.filter { !["the", "and", "key", "keys", "plus"].contains($0) || $0 == rest.last && $0 == "plus" }[...]
        var held: [String] = []
        while let next = rest.first, let name = modifiers[next] {
            if !held.contains(name) { held.append(name) }
            rest = rest.dropFirst()
        }
        // "Option one" is an answer, "press option one" is a key.
        guard held.contains(where: { $0 != "shift" }), asked || held != ["opt"] else { return nil }
        if rest.last == "arrow", rest.count == 2 { rest = rest.dropLast() }
        if rest.count == 2, rest.first == "page", let way = rest.last, ["up", "down"].contains(way) { rest = ["page" + way] }
        guard rest.count == 1, let last = rest.first else { return nil }
        if let key = named[last] { return .keys(key: key, modifiers: held) }
        if last.count == 1, let sign = last.first, sign.isASCII, sign.isLetter || sign.isNumber || "=-[],./\\;'`".contains(sign) { return .keys(key: last, modifiers: held) }
        if last.first == "f", let number = Int(last.dropFirst()), (1...12).contains(number) { return .keys(key: last, modifiers: held) }
        return nil
    }

    /// Combinations that can send, delete, quit or log out. These go to a model, whose steps ask first.
    public var needsCare: Bool {
        guard case .keys(let key, let modifiers) = self else { return false }
        return ["return", "delete", "q"].contains(key) || key == "escape" && modifiers.contains("cmd") || key == "w" && modifiers.count > 1
    }

    /// Shown on the island.
    public var label: String {
        switch self {
        case .clickHere(.click): return "Click here"
        case .clickHere(.doubleClick): return "Double-click here"
        case .clickHere(.rightClick): return "Right-click here"
        case .scrollPages(let way, let count): return "Scroll \(way.rawValue) \(count) \(count == 1 ? "page" : "pages")"
        case .keys(let key, let modifiers):
            let signs = modifiers.map { ["cmd": "Command", "shift": "Shift", "opt": "Option", "ctrl": "Control"][$0] ?? $0 }
            return "Press " + (signs + [key.count == 1 ? key.uppercased() : key.prefix(1).uppercased() + key.dropFirst()]).joined(separator: "-")
        }
    }
}
