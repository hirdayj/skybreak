import CloudglideCore
import Foundation

/// Putting words into a document that draws its own text, such as Google Docs. That needs no picture and no pointer: the words go
/// where the cursor is, all at once, through the browser. Only what has to be seen first still needs a picture.
public enum PaintedWriting {
    private static let lead: Set<String> = ["please", "hey", "skybreak", "ok", "okay", "can", "could", "would", "will", "you", "now", "just", "and", "then", "also", "so", "um", "uh", "oh", "yeah", "i", "want", "to", "let", "s", "lets", "me", "need", "a", "the"]
    private static let verbs: Set<String> = [
        "write", "type", "add", "put", "insert", "append", "jot", "note", "dictate", "enter", "draft", "escribe", "añade", "anade", "schreib", "schreibe", "schrijf", "typ", "ajoute", "écris", "ecris", "scrivi", "aggiungi", "escreve", "napisz"
    ]
    private static let lists: Set<String> = ["list", "lists", "bullet", "bullets", "todo", "outline", "lista", "liste", "lijst"]
    /// These are about what is there already, or about how it looks.
    private static let seen = [
        "replace", "bold", "italic", "italics", "underline", "highlight", "picture", "image", "photo", "drawing", "chart", "comment", "font", "color", "colour", "under the", "below the", "above the", "after the", "before the",
        "between the", "next to", "instead of", "in the middle", "into the table", "in the table"
    ]

    /// The owner wants words put down, and it doesn't take a look at the text to do it.
    public static func sounds(_ request: String) -> Bool {
        // What comes after a colon is what to write, and can say anything.
        let head = request.split(maxSplits: 1, omittingEmptySubsequences: true) { [":", "\u{201C}", "\"", "\n"].contains($0) }.first.map(String.init) ?? request
        let words = Array(PageRisk.words(head).drop(while: lead.contains))
        guard let first = words.first else { return false }
        let line = " " + words.prefix(14).joined(separator: " ") + " "
        guard !seen.contains(where: { line.contains(" \($0) ") }) else { return false }
        return verbs.contains(first) || ["make", "start", "create", "begin"].contains(first) && !lists.isDisjoint(with: words.prefix(8))
    }

    /// Documents and sheets: whatever is pasted goes to the cursor. In a drawing or a map it doesn't.
    public static func takesWords(_ address: String) -> Bool {
        guard let url = URL(string: address), url.host?.lowercased() == "docs.google.com" else { return false }
        return ["/document/", "/spreadsheets/"].contains { url.path.lowercased().hasPrefix($0) } && PageSites.drawsItself(address)
    }

    /// A document, where a new line is only a new line.
    public static func isDocument(_ address: String) -> Bool { takesWords(address) && URL(string: address)?.path.lowercased().hasPrefix("/document/") == true }

    static let manual = """
    This page draws its own text, so you can't see that text, and there is nothing in it to click. You can still write in it: run paste("...") puts the words where the cursor is. \
    To write at the end, press cmd+Down first, and begin with \\n for a new line. For the very start, press cmd+Up. Write exactly what the person wants there, tidy and without the words they said to you. \
    Lines that begin with 1. or with - become a real list. Start the list with its first line, and put every item on a line of its own. \
    You can't check it by looking, so write done after it. If you have to read what is there first, use copyAll(). If you have to see or click a place in the text, write too_hard.

    """

    /// The same words as a web page has them, so that a list arrives as a list. Nil when there is none in it.
    public static func html(_ text: String) -> String? {
        var out = "", open: String?, hasList = false
        func close() { if let was = open { out += "</\(was)>"; open = nil } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard let (kind, item) = item(line) else {
                close()
                out += line.isEmpty ? "<p><br></p>" : "<p>\(Pasteable.plain(line))</p>"
                continue
            }
            hasList = true
            if open != kind {
                close()
                out += "<\(kind)>"
                open = kind
            }
            out += "<li>\(Pasteable.plain(item))</li>"
        }
        close()
        return hasList ? "<meta charset=\"utf-8\">" + out : nil
    }

    private static func item(_ line: String) -> (kind: String, text: String)? {
        for (kind, pattern) in [("ol", #"^\d{1,3}[.)]\s+(?=\S)"#), ("ul", #"^[-*•]\s+(?=\S)"#)] {
            if let mark = line.range(of: pattern, options: .regularExpression) { return (kind, String(line[mark.upperBound...])) }
        }
        return nil
    }
}
