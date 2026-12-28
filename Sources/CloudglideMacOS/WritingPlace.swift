import AppKit
import Carbon
import CloudglideCore
import SkybreakPage

/// Where the owner's words go while they are being said: the place that has the cursor, in the app in front. Never a password.
public struct WritingPlace: Sendable, Equatable {
    public let pid: pid_t
    /// Google Docs: a real list, and the keys go there though nobody can read the text.
    public let isDocument: Bool
    /// More than one line fits, and a new line doesn't send or start anything.
    public let lines: Bool
    /// Right before the cursor, when the app says so.
    public let before: Character?

    public init(pid: pid_t, isDocument: Bool = false, lines: Bool = true, before: Character? = nil) {
        (self.pid, self.isDocument, self.lines, self.before) = (pid, isDocument, lines, before)
    }

    /// `address`: the page in front, when a browser is. Nil when nothing there takes words. It asks the app, so not on the main thread.
    public static func now(address: String?) -> WritingPlace? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let pid = app.processIdentifier, id = app.bundleIdentifier ?? ""
        guard MacAppBrowser.canRead(pid), AccessibilityService.sensitiveCaptureReason(bundleID: id, pid: pid) == nil else { return nil }
        let focus = AppReader.focus(front: pid), role = focus?.role ?? ""
        if let address, PageSites.drawsItself(address) {
            // The line for addresses is a field too, and the document isn't what has the cursor then.
            guard PaintedWriting.isDocument(address), role != kAXTextFieldRole, role != kAXComboBoxRole else { return nil }
            return WritingPlace(pid: pid, isDocument: true)
        }
        guard let focus, focus.pid == pid, [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"].contains(role), focus.subrole != kAXSecureTextFieldSubrole else { return nil }
        let isTerminal = terminals.contains(id) || (focus.text(kAXDescriptionAttribute) + focus.text(kAXTitleAttribute)).lowercased().contains("terminal")
        return WritingPlace(pid: pid, lines: role == kAXTextAreaRole && !isTerminal, before: before(focus))
    }
    private static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper"]

    private static func before(_ focus: AppThing) -> Character? {
        var range = CFRange()
        guard let chosen = focus.value(kAXSelectedTextRangeAttribute), CFGetTypeID(chosen) == AXValueGetTypeID(), AXValueGetValue(chosen as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        if range.location == 0 { return "\n" }
        var one = CFRange(location: range.location - 1, length: 1), out: CFTypeRef?
        guard let asked = AXValueCreate(.cfRange, &one),
              AXUIElementCopyParameterizedAttributeValue(focus.element, kAXStringForRangeParameterizedAttribute as CFString, asked, &out) == .success else { return nil }
        return (out as? String)?.last
    }
}

extension MacOSInputController {
    /// Takes away what it wrote itself, and writes on. Only while that app stays in front, and never with a key that sends: a new line is
    /// Shift and Return, except in a document, where Return makes the next thing on the list.
    public func write(_ edit: LiveWriting.Edit, in place: WritingPlace) async throws {
        func isThere() throws {
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == place.pid, !AccessibilityService.hidesTyping else { throw CancellationError() }
        }
        // In a real list the delete key does something else at the beginning of a line. Chosen first and then deleted, all of it goes.
        let chooses = place.isDocument && edit.back > 0
        for _ in 0..<edit.back {
            try isThere()
            for down in [true, false] { chooses ? key(123, down, [.maskShift, .maskNumericPad, .maskSecondaryFn]) : key(51, down) }
            try await Task.sleep(for: .milliseconds(3))
        }
        if chooses { for down in [true, false] { key(51, down) } }
        for (at, line) in edit.add.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            try isThere()
            if at > 0 { try await press(place.isDocument ? "return" : "shift+return", in: place.pid) }
            if !line.isEmpty { try await type(String(line), into: place.pid) }
        }
    }

    /// Google Docs makes the list, so that Return goes on with it.
    public func beginList(_ look: LiveWriting.Look, in place: WritingPlace) async throws {
        guard place.isDocument, look != .plain else { return }
        try await press(look == .numbers ? "cmd+shift+7" : "cmd+shift+8", in: place.pid)
        try await Task.sleep(for: .milliseconds(80))
    }

    private func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags = []) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        event.post(tap: .cghidEventTap)
    }
}

extension AccessibilityService {
    /// Somebody types a password somewhere.
    public static var hidesTyping: Bool { IsSecureEventInputEnabled() }
}
