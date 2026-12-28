import Foundation

/// Whether a step sends an email. That always asks, also with "Bypass permissions" on: it goes out in the owner's name and never comes
/// back. The owner decided this on December 28, 2026. Deleting, closing and moving things in the same place doesn't ask then.
public enum MailRule {
    static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static let places: Set<String> = ["outlook", "superhuman", "mimestream", "thunderbird", "spark", "postbox", "missive", "roundcube"]
    /// The name of an app, its bundle, the title of a window or the host of a page.
    public static func isMail(_ names: String...) -> Bool {
        names.contains { words($0).contains { $0.contains("mail") || places.contains($0) } }
    }

    private static let sending: Set<String> = [
        "send", "resend", "enviar", "reenviar", "envoyer", "renvoyer", "senden", "absenden", "abschicken", "verschicken", "invia", "inviare", "verzend", "verzenden", "verstuur", "versturen",
        "skicka", "wyslij", "gonder"
    ]
    private static let elsewhere = ["отправить", "надіслати", "送信", "发送", "發送", "보내기", "إرسال", "שלח", "भेजें", "αποστολη"]
    /// What is on a button, in a menu, or what the model calls a step. "Undo send" and "Send feedback" are something else.
    public static func sends(_ name: String) -> Bool {
        let words = words(name)
        guard Set(words).isDisjoint(with: ["undo", "cancel", "don", "dont", "feedback", "annuler", "abbrechen", "deshacer", "ruckgangig"]) else { return false }
        if words.contains(where: sending.contains) { return true }
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return elsewhere.contains { plain.contains($0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()) }
    }

    /// The keys that send in mail apps. A plain Return only makes a line, or adds somebody to the list.
    public static func sends(keys: [String]) -> Bool {
        guard let key = keys.last else { return false }
        let held = Set(keys.dropLast()), command = !held.isDisjoint(with: ["cmd", "command", "super", "meta"])
        if ["return", "enter", "kpenter"].contains(key) { return command || !held.isDisjoint(with: ["ctrl", "control"]) }
        return key == "d" && command && held.contains("shift")
    }

    /// A line in a terminal.
    public static func sends(command: String) -> Bool {
        let line = CommandRisk.plain(command)
        return line.range(of: #"(?:^|[\n;&|(`]|\bsudo)\s*(?:\S*/)?(?:mailx?|sendmail|msmtp|mutt|neomutt|swaks)(?= |$)|\bsmtps?://"#, options: .regularExpression) != nil
            || line.contains("osascript") && line.contains("mail") && words(line).contains("send")
    }
}
