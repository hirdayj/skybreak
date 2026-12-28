import Foundation

/// When something may be remembered for good. Only the owner's own words can ask for it, never a page and never the model.
/// The idea is from Freefall (`MemoryPolicy`, MIT).
public enum MemoryRule {
    /// "Remember that I like window seats", "from now on, use kilometres", "forget that I ...".
    public static func asks(_ said: String) -> Bool {
        let line = " " + words(said).joined(separator: " ") + " "
        // "Remember me" is a box on a sign-in page, and "do you remember" is a question.
        if [" remember me ", " do you remember ", " can t remember ", " don t remember ", " did you remember "].contains(where: line.contains) { return false }
        return asking.contains { line.contains(" " + $0 + " ") }
    }

    /// Whether a note is about what was said, and not about something that was read on the way.
    public static func fits(_ note: String, said: String) -> Bool {
        let has = Set(words(said)), wants = words(note).filter { $0.count > 2 }
        guard !wants.isEmpty else { return false }
        return wants.filter(has.contains).count * 2 >= wants.count
    }

    /// Up to this many days a request and its steps stay on this Mac.
    public static let historyDays = 14

    private static let asking = [
        "remember", "keep in mind", "note that", "make a note", "from now on", "always use", "always call", "don t forget that", "never forget",
        "recuerda", "acuerdate", "ten en cuenta", "de ahora en adelante", "merk dir", "denk daran", "ab jetzt", "souviens toi", "retiens", "desormais", "ricorda", "d ora in poi", "lembre", "a partir de agora",
    ]
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
