import CloudglideCore
import Foundation

/// Facts about a single request. The model can ask to finish, but cannot mark its own paste successful.
struct TaskProgress: Sendable {
    struct Held: Sendable {
        let text: String
        let source: String
    }

    var held: Held?
    var wrote = false
    var actions = 0
    var lastWasTravel = false
    var clicked = false
    var signInDocument: String?

    mutating func record(_ action: PageAction, on page: PageSnapshot) {
        actions += 1
        lastWasTravel = BrowserHands.leavesPage(action)
        if case .click(let id) = action {
            clicked = true
            if page.element(id)?.signIn == true { signInDocument = page.docID }
        }
        if case .type(let id, let text) = action, !text.isEmpty, let field = page.element(id), field.isTextField, !field.isSearch {
            if let held, held.text != text { return }
            wrote = true
            held = nil
        }
    }

    /// The prompts get only the state, never a second copy of the text.
    var reminder: String {
        if held != nil { return "The requested text is held for this job. It has NOT been pasted. At the destination use run pasteHeld().\n" }
        if wrote { return "Text was written. Don't repeat the write. Check what remains of the request.\n" }
        return ""
    }

    func unfinished(_ request: String, answered: Bool) -> String? {
        if held != nil { return "the text is still held. Find the requested destination, check the editor and use run pasteHeld()" }
        if Chore.transfersText(request), !wrote {
            return "no text has been put at the destination. Get the requested part from the source with hold(text), then use pasteHeld() at the destination. Don't send it"
        }
        guard let last = Chore.lastStep(request) else { return nil }
        switch last {
        case "type", "write", "draft", "fill", "paste":
            if !wrote { return "the requested text still needs to be written" }
        case "tell", "summarize", "read":
            if !answered { return "you still owe the person the answer they asked for" }
        case "click", "tap":
            if !clicked { return "the requested click has not happened yet" }
        default:
            if actions == 1, lastWasTravel, !answered { return "you only navigated. Read the new place and do the rest of the request" }
        }
        return nil
    }
}

extension Chore {
    /// A direction, not merely the word “copy” in a title, or a request to put something on the clipboard.
    public static func isMultiStep(_ request: String) -> Bool {
        let words = PageRisk.words(request)
        return transfersText(words) || lastStep(words) != nil
    }

    static func transfersText(_ request: String) -> Bool { transfersText(PageRisk.words(request)) }

    static func transfersText(_ words: [String]) -> Bool {
        guard let verb = words.firstIndex(where: { ["copy", "paste", "transfer"].contains($0) }),
              !words[..<verb].contains(where: { ["saying", "type", "write", "how", "not", "dont", "don", "without"].contains($0) }) else { return false }
        let rest = words[(verb + 1)...]
        return !rest.contains("clipboard") && !rest.contains(where: { ["file", "files", "folder", "folders", "image", "images", "photo", "photos"].contains($0) })
            && rest.dropLast().contains(where: { ["into", "to", "in"].contains($0) })
    }

    static func lastStep(_ request: String) -> String? { lastStep(PageRisk.words(request)) }

    private static func lastStep(_ words: [String]) -> String? {
        var last: String?
        for index in words.indices.dropFirst() {
            if ["saying", "says", "type", "write"].contains(words[index - 1]) { break }
            if ["and", "then"].contains(words[index]), let next = words.dropFirst(index + 1).first,
               HeadStart.afterOpening.contains(next) { last = next }
        }
        return last
    }
}
