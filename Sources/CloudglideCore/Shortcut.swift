import Foundation

/// A key with ⌃, ⌥, ⇧ or ⌘, for talking and typing from any app.
/// The bits, the key names and the rules follow Freefall's `Shortcuts` (MIT).
public struct Shortcut: Codable, Sendable {
    /// The bits Carbon wants when a shortcut is registered.
    public static let command: UInt32 = 0x0100, shift: UInt32 = 0x0200, option: UInt32 = 0x0800, control: UInt32 = 0x1000
    private static let signs: [(UInt32, String)] = [(control, "\u{2303}"), (option, "\u{2325}"), (shift, "\u{21E7}"), (command, "\u{2318}")]
    /// Keys without a letter, by the number the keyboard sends.
    private static let named: [UInt16: String] = [
        49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward delete", 115: "Home", 119: "End", 116: "Page up", 121: "Page down",
        123: "\u{2190}", 124: "\u{2192}", 125: "\u{2193}", 126: "\u{2191}", 53: "Esc",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"
    ]

    public let key: UInt16
    public let modifiers: UInt32
    /// The letter as it was typed, because that depends on the keyboard.
    private let letter: String

    public init(key: UInt16, modifiers: UInt32, letter: String = "") {
        self.key = key
        self.modifiers = modifiers
        self.letter = letter
    }

    /// `flags` are the bits of an AppKit key event, `letter` what the key types by itself.
    public init(key: UInt16, flags: UInt, letter: String) {
        var modifiers: UInt32 = 0
        if flags & 0x4_0000 != 0 { modifiers |= Self.control }
        if flags & 0x8_0000 != 0 { modifiers |= Self.option }
        if flags & 0x2_0000 != 0 { modifiers |= Self.shift }
        if flags & 0x10_0000 != 0 { modifiers |= Self.command }
        self.init(key: key, modifiers: modifiers, letter: letter)
    }

    public static let talk = Shortcut(key: 49, modifiers: control)
    /// macOS keeps ⌃Space for itself on a Mac with two keyboard languages.
    public static let otherTalk = Shortcut(key: 49, modifiers: control | option)
    public static let type = Shortcut(key: 38, modifiers: command | shift, letter: "J")

    public var isEsc: Bool { key == 53 }
    private var isFunctionKey: Bool { Self.named[key].map { $0.hasPrefix("F") && $0.dropFirst().allSatisfy(\.isNumber) } ?? false }

    /// The way macOS writes it, such as ⇧⌘J.
    public var shown: String {
        let typed = letter.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return Self.signs.filter { modifiers & $0.0 != 0 }.map(\.1).joined() + (Self.named[key] ?? (typed.isEmpty ? "Key \(key)" : typed))
    }

    /// What macOS does with it, by how it is written.
    private static let taken: [String: String] = [
        "\u{2318}Space": "Spotlight", "\u{2325}\u{2318}Space": "Finder search", "\u{2303}\u{2318}Space": "emoji",
        "\u{2318}Tab": "switching apps", "\u{21E7}\u{2318}Tab": "switching apps", "\u{21E7}\u{2318}Q": "logging out", "\u{2303}\u{2318}Q": "locking the screen",
        "\u{2325}\u{2318}H": "hiding others", "\u{2303}\u{2318}F": "full screen", "\u{21E7}\u{2318}Z": "redo",
        "\u{21E7}\u{2318}3": "screenshots", "\u{21E7}\u{2318}4": "screenshots", "\u{21E7}\u{2318}5": "screenshots",
        "\u{2303}\u{2191}": "Mission Control", "\u{2303}\u{2193}": "Mission Control", "\u{2303}\u{2190}": "switching desktops", "\u{2303}\u{2192}": "switching desktops"
    ]

    /// Why it can't be used, or nil when it can.
    public func problem(besides other: Shortcut) -> String? {
        if isEsc { return "Esc always stops." }
        if modifiers & (Self.control | Self.option | Self.command) == 0, !isFunctionKey { return "Add \u{2303}, \u{2325} or \u{2318}." }
        if self == other { return "Already used here." }
        if let what = Self.taken[shown] { return "macOS uses it for \(what)." }
        // Copy, paste, save, close: with only ⌘, a letter belongs to the app in front.
        if modifiers == Self.command, Self.named[key] == nil { return "Other apps use it." }
        return nil
    }
}

extension Shortcut: Equatable {
    public static func == (a: Shortcut, b: Shortcut) -> Bool { a.key == b.key && a.modifiers == b.modifiers }
}
