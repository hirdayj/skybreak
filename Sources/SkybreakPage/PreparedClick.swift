import CloudglideCore
import Foundation

/// A one-shot, conditional click. Only the model may propose it. A page can
/// supply the expected visible cue, never an action, an id or permission.
package struct PreparedClick: Sendable {
    let cue: String
    let target: PageElement
    let tab: Int
    let doc: String
    let url: String

    package init?(_ cue: String, id: String, on page: PageSnapshot, request: String) {
        guard EndOfJob.isInteractive(request), !TurnTaking.words(request).contains(where: { ["don't", "not", "never"].contains($0) }),
              !page.docID.isEmpty, page.app == nil,
              let target = page.element(id), target.role == "button", !target.name.isEmpty,
              target.form == nil, target.signIn != true, target.submits != true, target.href == nil,
              Self.harmless(id, page, request) else { return nil }
        self.cue = cue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.target = target
        tab = page.tabID
        doc = page.docID
        url = page.url
        if self.cue.isEmpty || visible(on: page) { return nil }
    }

    private func visible(on page: PageSnapshot) -> Bool {
        page.text.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == cue }
    }

    private static func harmless(_ id: String, _ page: PageSnapshot, _ request: String) -> Bool {
        [.safe, .reversible].contains(PageRisk().assess(.click(id: id), on: page, request: request).tier)
    }

    package func ready(on page: PageSnapshot, request: String) -> PageAction? {
        guard page.tabID == tab, page.docID == doc, page.url == url, page.app == nil, !page.busy, visible(on: page),
              var now = page.element(target.id), now.disabled != true, Self.harmless(target.id, page, request) else { return nil }
        now.disabled = target.disabled
        now.focused = target.focused
        now.rect = target.rect
        return now == target ? .click(id: target.id) : nil
    }
}

extension PageSnapshot {
    /// Timers can tick under an unchanged question. Keep ordinary numbers in
    /// the question significant, including scores, prices and answer choices.
    package func samePrompt(as other: PageSnapshot, ignoringClock: Bool = false) -> Bool {
        guard showsTheSame(as: other), busy == other.busy else { return false }
        func withoutClock(_ text: String) -> String {
            text.replacingOccurrences(of: #"(?m)^[ \t]*\d{1,2}:\d{2}[ \t]*$"#, with: "", options: .regularExpression)
        }
        return text == other.text || ignoringClock && withoutClock(text) == withoutClock(other.text)
    }

    /// A background canvas doesn't make the foreground question unreadable.
    package var hasTextChoices: Bool {
        guard drawn, app == nil, !PageSites.drawsItself(url) else { return false }
        let choices = elements.filter { ["button", "radio", "option"].contains($0.role) && !$0.name.isEmpty && $0.signIn != true && $0.form == nil }
        guard choices.count >= 2 else { return false }
        let labels = Set(choices.map(\.name))
        return text.split(whereSeparator: \.isNewline).contains { $0.count >= 8 && !labels.contains(String($0)) }
    }
}
