import CloudglideCore
import Foundation

/// Whether a step in a Mac app needs the owner's Allow, judged by the control it lands on and not by what the model calls it.
/// It asks `PageRisk`, so an app and a page have the same rules. What the app shows can add a question, never take one away.
/// What a dialog adds, and which fields Return is harmless in, was worked out by Freefall (`safety/gate.py`, MIT).
public struct AppRisk: StepJudge {
    private let page: PageRisk

    public init(page: PageRisk = PageRisk()) { self.page = page }

    public func judge(_ step: StepToJudge) -> SafetyAssessment {
        let judged = judging(step)
        return mails(step) ? judged.mailing() : judged
    }

    private func judging(_ step: StepToJudge) -> SafetyAssessment {
        if step.base.tier == .forbidden { return step.base }
        // "Buy milk" in a list of things to do is chosen, not bought.
        if [.click, .doubleClick, .rightClick].contains(step.action.kind), step.target.read == .found, ["row", "cell", "treeitem"].contains(step.target.role),
           !step.target.name.isEmpty, Self.label(step.action.reason).allSatisfy(Set(PageRisk.words(step.target.name) + ["row", "cell", "item", "line", "open", "in", "list"]).contains) {
            return SafetyAssessment(tier: .reversible, reason: "Chooses something in a list.")
        }
        let found: SafetyAssessment
        switch step.action.kind {
        case .click, .doubleClick, .rightClick: found = clicking(step)
        case .drag: found = dropping(step)
        case .pressKey: found = pressing(step)
        case .typeText: found = typing(step)
        case .move, .scroll, .wait, .annotate, .clearAnnotations, .zoom, .systemNotify, .finish, .browser, .openApp, .focusApp, .drawPath: return step.base
        }
        return Self.strictest(step.base, routine(found, step))
    }

    static func strictest(_ one: SafetyAssessment, _ other: SafetyAssessment) -> SafetyAssessment {
        func weight(_ a: SafetyAssessment) -> Int {
            switch a.tier {
            case .forbidden: 4
            case .consequential: a.always ? 3 : 2
            case .reversible: 1
            case .safe: 0
            }
        }
        // The real thing says more than the model's words, so it wins a tie.
        let worst = weight(other) >= weight(one) ? other : one
        return SafetyAssessment(
            tier: worst.tier, reason: worst.reason, pays: one.pays || other.pays, signs: one.signs || other.signs, sends: one.sends || other.sends, loses: one.loses || other.loses, mails: one.mails || other.mails, always: one.always || other.always)
    }

    /// The owner asked to send exactly this, in the chat that is open. That is their yes, once.
    private func routine(_ found: SafetyAssessment, _ step: StepToJudge) -> SafetyAssessment {
        guard step.maySend, found.tier == .consequential, found.sends, !found.always else { return found }
        return SafetyAssessment(tier: .reversible, reason: "Sends what you asked to send.", sends: true)
    }

    // MARK: Clicks

    private func clicking(_ step: StepToJudge) -> SafetyAssessment {
        let target = step.target
        switch target.read {
        case .failed: return SafetyAssessment(tier: .consequential, reason: "\(Self.app(step)) didn't say what is there, so I'm asking first.")
        case .nothing: return unknown(step)
        case .found: break
        }
        if target.secure { return SafetyAssessment(tier: .reversible, reason: "Puts the cursor in a field.") }
        if step.action.kind == .rightClick { return SafetyAssessment(tier: .reversible, reason: "Opens a menu.") }
        if AppRole.content.contains(target.role) { return unknown(step) }
        return press(named: target.name, role: target.role, target: target, step: step)
    }

    /// Something drawn, a row or a text. Its words are what it shows, not what it does, so the model's word for it counts.
    private func unknown(_ step: StepToJudge) -> SafetyAssessment {
        // "Click Buy now" on a thing the app doesn't explain, or a text that says "Buy now" itself.
        let names = [Self.label(step.action.reason).joined(separator: " "), ["text", "image", "heading"].contains(step.target.role) ? step.target.name : ""].filter { !$0.isEmpty }
        let judged = names.map { page.assess(.click(id: "1"), on: snapshot($0, role: "link", step: step), request: step.said) }
        return judged.reduce(SafetyAssessment(tier: .reversible, reason: "Clicks something in \(Self.app(step)).")) { $1.tier == .consequential ? Self.strictest($0, $1) : $0 }
    }

    /// What the model says it clicks on, without "Click the".
    private static func label(_ reason: String) -> [String] {
        Array(PageRisk.words(reason).drop { ["click", "press", "tap", "hit", "choose", "select", "double", "open", "the", "on"].contains($0) })
    }

    private func press(named name: String, role: String, target: StepTarget, step: StepToJudge) -> SafetyAssessment {
        let words = PageRisk.words(name)
        let line = words.joined(separator: " ")
        if PageRisk.loses(name, in: target.dialog) {
            return SafetyAssessment(tier: .consequential, reason: "\u{201C}\(pageWords(name, max: 40))\u{201D} loses what isn't saved yet.", loses: true)
        }
        // Leaving a dialog as it is.
        if Self.leaves.contains(line) { return SafetyAssessment(tier: .reversible, reason: "Closes it without changing anything.") }
        if role == "button" || role == "menuitem", Self.isSeriousInApps(line, words) {
            return SafetyAssessment(tier: .consequential, reason: "\u{201C}\(pageWords(name, max: 40))\u{201D} can lose something or stop the Mac.")
        }
        // "OK" under "Delete Report 12?" is a delete.
        if PageRisk.isVague(name) || Self.agrees.contains(line), !target.dialog.isEmpty {
            let asks = page.assess(.click(id: "1"), on: snapshot(target.dialog, role: "button", step: step, dialog: false), request: step.said)
            let about = pageWords(target.dialog, max: 90)
            if PageRisk.isSerious(target.dialog) || asks.pays || asks.signs {
                return SafetyAssessment(
                    tier: .consequential, reason: "\u{201C}\(pageWords(name, max: 40))\u{201D} answers: \u{201C}\(about)\u{201D}", pays: asks.pays || PageRisk.isAboutPaying(target.dialog),
                    signs: asks.signs, sends: PageRisk.sends(target.dialog))
            }
            return SafetyAssessment(tier: .reversible, reason: "Answers \u{201C}\(about)\u{201D}.")
        }
        // A menu says it all in the item. A toggle in a list has the name of its row.
        let known = words.isEmpty ? target.around : name
        let judged = page.assess(.click(id: "1"), on: snapshot(known, role: role == "menuitem" || role == "disclosure" ? "tab" : role, step: step), request: step.said)
        if judged.tier == .consequential { return judged }
        // System Settings changes the Mac itself. Looking around in it is fine.
        if step.bundleID == "com.apple.systempreferences", ["button", "checkbox", "switch", "radio", "slider"].contains(role), !Self.looks.contains(line) {
            return SafetyAssessment(tier: .consequential, reason: "\u{201C}\(pageWords(known, max: 40))\u{201D} changes a setting of this Mac.")
        }
        return judged
    }

    private func dropping(_ step: StepToJudge) -> SafetyAssessment {
        guard let end = step.dropsOn, end.read == .found, !Set(PageRisk.words(end.name)).isDisjoint(with: ["trash", "bin", "papierkorb", "papelera", "corbeille", "cestino"]) else { return step.base }
        return SafetyAssessment(tier: .consequential, reason: "This moves something to the Trash.")
    }

    // MARK: Keys

    private func pressing(_ step: StepToJudge) -> SafetyAssessment {
        let words = ((step.action.modifiers ?? []) + [step.action.key ?? ""]).flatMap { $0.lowercased().split(separator: "+").map(String.init) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let key = words.last ?? (step.action.key == " " ? "space" : ""), held = Set(words.dropLast())
        let command = !held.isDisjoint(with: ["cmd", "command", "super", "meta"]), control = !held.isDisjoint(with: ["ctrl", "control"])
        let option = !held.isDisjoint(with: ["opt", "option", "alt"]), shift = held.contains("shift")
        if ["return", "enter", "kpenter"].contains(key) {
            // A new line in every chat.
            if shift, !command, !control, !option { return SafetyAssessment(tier: .reversible, reason: "Makes a new line.") }
            if command || control { return combined(step) }
            return returning(step)
        }
        // In a terminal these end the line, like Return.
        if control, !command, ["m", "j"].contains(key), terminal(step) { return returning(step) }
        if ["space", "spacebar"].contains(key), !command, !control, !option, step.target.read == .found, !AppRole.fields.contains(step.target.role), !AppRole.content.contains(step.target.role) {
            return press(named: step.target.name, role: step.target.role, target: step.target, step: step)
        }
        // The keys for "Don't save".
        if command, ["d", "delete", "backspace"].contains(key), PageRisk.loses("Don't save", in: step.target.dialog), !step.target.dialog.isEmpty {
            return SafetyAssessment(tier: .consequential, reason: "This closes it without saving.", loses: true)
        }
        // On a chosen mail, file or row, Delete takes it away. In a text it takes away a letter.
        if ["delete", "backspace", "del", "forwarddelete"].contains(key), !step.target.document, !AppRole.fields.contains(step.target.role), !AppRole.content.contains(step.target.role) || step.target.read == .found && step.target.role != "webarea" {
            return SafetyAssessment(tier: .consequential, reason: "This may delete what is chosen in \(Self.app(step)).")
        }
        return SafetyAssessment(tier: .reversible, reason: "Presses \(key).")
    }

    /// Command and Return sends in most apps with a big field, and does nothing in the others.
    private func combined(_ step: StepToJudge) -> SafetyAssessment {
        if step.target.document, !Self.isChat(step.target) { return SafetyAssessment(tier: .reversible, reason: "Presses Return in a document.") }
        return SafetyAssessment(tier: .consequential, reason: "This may send what is written in \(Self.app(step)).", sends: true)
    }

    /// Return does what the thing with the focus does.
    private func returning(_ step: StepToJudge) -> SafetyAssessment {
        let target = step.target
        guard target.read == .found else {
            return SafetyAssessment(tier: .consequential, reason: "I can't see what Return does in \(Self.app(step)), so I'm asking first.", sends: true)
        }
        if terminal(step) { return running(step.line, in: step) }
        if target.secure { return SafetyAssessment(tier: .consequential, reason: "This sends a password.") }
        if AppRole.fields.contains(target.role) {
            if target.role == "searchbox" { return SafetyAssessment(tier: .reversible, reason: "Searches.") }
            if target.multiline {
                if target.document, !Self.isChat(target) { return SafetyAssessment(tier: .reversible, reason: "Makes a new line.") }
                return SafetyAssessment(tier: .consequential, reason: "Return may send this in \(Self.app(step)).", sends: true)
            }
            if !target.defaultButton.isEmpty { return press(named: target.defaultButton, role: "button", target: target, step: step) }
            if Self.isSearch(target) { return SafetyAssessment(tier: .reversible, reason: "Searches.") }
            return SafetyAssessment(tier: .consequential, reason: "Return may send this in \(Self.app(step)).", sends: true)
        }
        if ["row", "cell", "list", "treeitem", "text", "heading", "image"].contains(target.role) {
            return target.defaultButton.isEmpty ? SafetyAssessment(tier: .reversible, reason: "Opens what is chosen.") : press(named: target.defaultButton, role: "button", target: target, step: step)
        }
        if AppRole.content.contains(target.role) {
            if !target.defaultButton.isEmpty { return press(named: target.defaultButton, role: "button", target: target, step: step) }
            if target.document, !Self.isChat(target) { return SafetyAssessment(tier: .reversible, reason: "Presses Return in a document.") }
            return SafetyAssessment(tier: .consequential, reason: "I can't see what Return does in \(Self.app(step)), so I'm asking first.", sends: true)
        }
        return press(named: target.name, role: target.role, target: target, step: step)
    }

    private func running(_ line: String, in step: StepToJudge) -> SafetyAssessment {
        if let why = CommandRisk.reason(line) { return SafetyAssessment(tier: .consequential, reason: why) }
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return SafetyAssessment(tier: .consequential, reason: "This runs whatever is written in \(Self.app(step)).")
        }
        return SafetyAssessment(tier: .reversible, reason: "Runs a command.")
    }

    private func typing(_ step: StepToJudge) -> SafetyAssessment {
        let text = step.action.text ?? ""
        if step.target.read == .found, step.target.secure { return SafetyAssessment(tier: .forbidden, reason: "I never type into a password field.") }
        if step.target.read == .failed { return SafetyAssessment(tier: .consequential, reason: "I can't see where this would be typed, so I'm asking first.") }
        if terminal(step) {
            if let why = CommandRisk.reason(step.line + text) { return SafetyAssessment(tier: .consequential, reason: why) }
            guard text.contains(where: \.isNewline) else { return SafetyAssessment(tier: .reversible, reason: "Types in a terminal.") }
            return running(step.line + text, in: step)
        }
        // A new line in the text is a Return. A line break at the very start or end counts too.
        if text.contains(where: \.isNewline) || text.contains("\t") && text.last?.isNewline == true { return returning(step) }
        return SafetyAssessment(tier: .reversible, reason: "Types.")
    }

    // MARK: Words

    private func terminal(_ step: StepToJudge) -> Bool {
        CommandRisk.isTerminal(bundleID: step.bundleID) || CommandRisk.isTerminal(bundleID: "", role: step.target.role, names: [step.target.name, step.target.around])
    }

    /// One button on a page, so that the page's rules can look at it.
    private func snapshot(_ name: String, role: String, step: StepToJudge, dialog: Bool = true) -> PageSnapshot {
        PageSnapshot(tabID: 0, docID: "app", url: "", title: "", elements: [PageElement(id: "1", role: role, name: name)], text: dialog ? step.target.dialog : "")
    }

    private static func app(_ step: StepToJudge) -> String { step.app.isEmpty ? "this app" : pageWords(step.app, max: 40) }

    private static func isChat(_ target: StepTarget) -> Bool {
        !Set(PageRisk.words(target.name + " " + target.around)).isDisjoint(with: [
            "chat", "message", "messages", "reply", "comment", "ask", "prompt", "agent", "composer", "assistant", "send", "question", "post", "conversation",
            "nachricht", "antworten", "mensaje", "responder", "mensagem", "repondre", "messaggio", "rispondi",
        ])
    }
    private static func isSearch(_ target: StepTarget) -> Bool {
        guard let first = PageRisk.words(target.name).first else { return false }
        return ["search", "find", "filter", "buscar", "suchen", "suche", "rechercher", "cerca"].contains(first) || PageRisk.words(target.name).joined(separator: " ") == "address and search bar"
    }

    /// Buttons that leave a dialog as it was.
    private static let leaves: Set<String> = [
        "cancel", "close", "dismiss", "later", "maybe later", "remind me later", "not now", "got it", "no thanks", "no", "skip", "skip for now", "back", "previous", "learn more",
        "more info", "details", "show details", "help", "minimize", "zoom", "full screen", "abbrechen", "spater", "nein", "cancelar", "ahora no", "annuler", "plus tard", "annulla",
        "keep", "keep editing", "don t delete", "do not delete", "go back",
    ]
    /// Answers yes to what a dialog asks, without saying what.
    private static let agrees: Set<String> = ["apply", "ok got it", "yes please", "got it ok", "sure", "go ahead", "do it", "start", "run", "open anyway", "turn on", "turn off", "enable", "disable"]
    private static let looks: Set<String> = ["back", "forward", "general", "info", "details", "options", "advanced", "show all", "learn more", "open"]
    /// Not on web pages, where these mean something else.
    private static let losing: Set<String> = ["replace", "overwrite", "revert", "restart", "erase", "format", "eject all"]
    private static let losingTogether = ["don t save", "do not save", "force quit", "shut down", "log out", "move to trash", "move to bin", "empty trash", "nicht sichern", "no guardar", "quit and discard", "reset"]
    private static func isSeriousInApps(_ line: String, _ words: [String]) -> Bool {
        // "Replace all" in a search window is a change that Undo takes back.
        if line.hasPrefix("replace all") || line.hasPrefix("find and replace") || line == "format" || words.count > 6 { return false }
        return words.first.map(losing.contains) == true || losingTogether.contains { (" " + line + " ").contains(" " + $0 + " ") }
    }
}
