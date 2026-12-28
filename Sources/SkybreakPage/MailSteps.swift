import CloudglideCore
import Foundation

/// Which steps send an email, on a page and in an app. What counts as sending is in `MailRule`.
extension PageRisk {
    /// A site for mail, or any page where one is being written: it asks for whom and about what.
    static func isMail(_ page: PageSnapshot) -> Bool {
        if let app = page.app, MailRule.isMail(app.name, app.bundleID, app.window) { return true }
        let path = URL(string: page.url)?.path.lowercased().split(separator: "/").map(String.init) ?? []
        return MailRule.isMail(page.host) || path.contains("mail") || path.contains("webmail") || writesMail(page)
    }

    private static func writesMail(_ page: PageSnapshot) -> Bool {
        let fields = page.elements.filter(\.isTextField).map { Set(words($0.name)) }
        return fields.contains { !$0.isDisjoint(with: ["subject", "betreff", "asunto", "objet", "assunto", "oggetto", "onderwerp"]) }
            && fields.contains { $0.count <= 4 && !$0.isDisjoint(with: ["to", "recipients", "recipient", "cc", "bcc", "para", "destinataires", "destinatari", "aan"]) || $0 == ["an"] || $0 == ["a"] }
    }

    static func mails(_ action: PageAction, on page: PageSnapshot) -> Bool {
        func presses(_ element: PageElement?) -> Bool {
            guard let element, !element.isTextField, !["row", "cell", "gridcell", "treeitem", "checkbox", "radio", "switch"].contains(element.role) else { return false }
            // The subject of a mail in a list is a link too.
            if element.role == "link", words(element.name).count > 2 { return false }
            return MailRule.sends(element.name) || element.submits == true && !element.isSearch && writesMail(page)
        }
        let does: Bool = switch action {
        case .click(let id), .doubleClick(let id), .type(let id, _): presses(page.element(id))
        case .press: presses(page.elements.first { $0.focused == true })
        case .select(_, let option): MailRule.sends(option)
        case .small(.keys(let keys)): MailRule.sends(keys: keys.held + [keys.key])
        default: false
        }
        return does && isMail(page)
    }

    /// A script can press anything, so on a page for mail one that may send isn't let through.
    static func mayMail(_ code: String, on page: PageSnapshot) -> Bool {
        guard isMail(page) else { return false }
        let plain = code.lowercased()
        return MailRule.sends(code) || ["send", "submit", "keyboardevent", "fetch(", "xmlhttprequest"].contains(where: plain.contains)
    }
}

extension AppRisk {
    func mails(_ step: StepToJudge) -> Bool {
        let target = step.target
        if CommandRisk.isTerminal(bundleID: step.bundleID) {
            return step.action.kind == .typeText ? MailRule.sends(command: step.line + (step.action.text ?? "")) : MailRule.sends(command: step.line) && step.action.kind == .pressKey
        }
        guard MailRule.isMail(step.app, step.bundleID, step.window) else { return false }
        /// "OK" under "Send this message without a subject?" sends it.
        func presses(_ name: String) -> Bool { MailRule.sends(name) || PageRisk.isVague(name) && MailRule.sends(target.dialog) }
        let isThing = target.read == .found && !AppRole.content.contains(target.role) && !target.name.isEmpty
        switch step.action.kind {
        case .click, .doubleClick:
            guard isThing else { return MailRule.sends(step.action.reason) }
            return !AppRole.fields.contains(target.role) && !["row", "cell", "treeitem"].contains(target.role) && presses(target.name)
        case .pressKey:
            let keys = ((step.action.modifiers ?? []) + [step.action.key ?? ""]).flatMap { $0.lowercased().split(separator: "+").map(String.init) }
            if MailRule.sends(keys: keys) { return true }
            guard let key = keys.last ?? (step.action.key == " " ? "space" : nil), ["return", "enter", "kpenter", "space", "spacebar", " "].contains(key), keys.count <= 1 else { return false }
            if !target.defaultButton.isEmpty, !key.hasPrefix("sp"), key != " " { return presses(target.defaultButton) }
            return isThing && !AppRole.fields.contains(target.role) && presses(target.name)
        default: return false
        }
    }
}
