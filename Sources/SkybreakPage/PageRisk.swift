import CloudglideCore
import Foundation

/// Whether a step in a page needs the owner's Allow. It goes through `SafetyPolicy` like everything else and can only
/// be stricter. A page's own words can make a step need an Allow. They can never take one away.
public struct PageRisk: Sendable {
    private let policy: SafetyPolicy

    public init(policy: SafetyPolicy = SafetyPolicy()) { self.policy = policy }

    public func assess(_ action: PageAction, on page: PageSnapshot, request: String) -> SafetyAssessment {
        let judged = assessed(action, on: page, request: request)
        return Self.mails(action, on: page) ? judged.mailing() : judged
    }

    private func assessed(_ action: PageAction, on page: PageSnapshot, request: String) -> SafetyAssessment {
        if let app = page.app, let judged = assess(action, in: app, on: page, request: request) { return judged }
        switch action {
        case .doubleClick(let id):
            return clicking(page.element(id), on: page)
        case .rightClick(let id):
            return page.element(id) == nil ? clicking(nil, on: page) : SafetyAssessment(tier: .reversible, reason: "Opens a menu.")
        case .drag(let id, let onto):
            return dragging(page.element(id), onto: page.element(onto), on: page)
        case .upload:
            // BrowserHands finds the file and asks with its name. Never without a question.
            return SafetyAssessment(tier: .consequential, reason: "This gives a file to \(pageWords(page.host, max: 60)).")
        case .show:
            return SafetyAssessment(tier: .safe, reason: "Only points at something.")
        case .small(let step):
            return small(step, on: page, request: request)
        case .inApp(.go(let name)):
            return policy.assess(action: AppStep.go(name).action, targetApp: "", bundleID: "", userInstruction: request)
        case .inApp:
            // BrowserHands doesn't let these reach a page.
            return SafetyAssessment(tier: .consequential, reason: "This is only for an app.")
        case .say, .done, .tooHard, .notForMe, .hover, .scroll, .back, .forward, .switchTab:
            return SafetyAssessment(tier: .safe, reason: "Looks at the page or moves around.")
        case .closeTab:
            let asked = Self.words(request).contains { ["close", "shut", "cierra", "cerrar"].contains($0) }
            return SafetyAssessment(tier: asked ? .reversible : .consequential, reason: asked ? "Closes a tab." : "You didn't ask to close a tab.")
        case .closeTabs, .openTabs, .run:
            // BrowserHands looks at the tabs, the addresses or each call. This is only for when nobody did.
            return SafetyAssessment(tier: .consequential, reason: "This changes several things at once.")
        case .changeTabs, .reopenTabs:
            return SafetyAssessment(tier: .reversible, reason: "Changes tabs.")
        case .open(let url):
            return opening(url, from: page, request: request)
        case .search(let text):
            // A page can try to get something searched for. So: words the owner said, and a few plain ones that aren't from the page.
            return Self.allSaid(text, in: request) || LookUp.isPlain(text, request: request, page: page, stem: Self.stem)
                ? SafetyAssessment(tier: .reversible, reason: "Searches the web.")
                : SafetyAssessment(tier: .consequential, reason: "This would search for words you didn't say.")
        case .type(let id, _) where page.element(id)?.isTextField == false:
            // "Typing" on a checkbox or a button is a click.
            return clicking(page.element(id), on: page)
        case .type(_, let text):
            return policy.assess(action: DesktopAction(kind: .typeText, text: text), targetApp: "", bundleID: "")
        case .select(_, let option) where Self.isSerious(option):
            return SafetyAssessment(tier: .consequential, reason: Self.warning(option))
        case .select:
            return SafetyAssessment(tier: .reversible, reason: "Chooses from a list.")
        case .click(let id):
            return clicking(page.element(id), on: page)
        case .press(let key):
            let focus = page.elements.first { $0.focused == true }
            guard key == "Enter" || key == "Space" else { return SafetyAssessment(tier: .reversible, reason: "Presses \(key).") }
            guard let focus else {
                return key == "Space" ? SafetyAssessment(tier: .reversible, reason: "Presses Space.")
                    : SafetyAssessment(tier: .consequential, reason: "Pressing Enter here may send something.", pays: Self.isCheckout(page))
            }
            if !focus.isTextField { return clicking(focus, on: page) }
            if key == "Space" || focus.isSearch { return SafetyAssessment(tier: .reversible, reason: "Presses \(key).") }
            return SafetyAssessment(tier: .consequential, reason: "Pressing Enter here may send something.", pays: Self.isCheckout(page))
        }
    }

    // MARK: Small steps, and drags

    private func small(_ step: SmallStep, on page: PageSnapshot, request: String) -> SafetyAssessment {
        switch step {
        case .reload, .zoom, .moveTab, .play, .pause, .skip:
            return SafetyAssessment(tier: .reversible, reason: "Changes how the page is shown.")
        case .savePDF:
            return Self.words(request).contains("pdf") ? SafetyAssessment(tier: .reversible, reason: "Saves the page.")
                : SafetyAssessment(tier: .consequential, reason: "You didn't ask to save this page.")
        case .keys(let keys):
            // A page can do anything with its own shortcuts, and nothing on it says what.
            if keys.maySend { return SafetyAssessment(tier: .consequential, reason: "\(keys.shown) may send or delete something.", pays: Self.isCheckout(page)) }
            return keys.isHarmless || keys.isSaid(in: request) ? SafetyAssessment(tier: .reversible, reason: "Presses \(keys.shown).")
                : SafetyAssessment(tier: .consequential, reason: "I can't tell what \(keys.shown) does on this page.", pays: Self.isCheckout(page))
        }
    }

    /// Where it lands counts as much as what it is. "Trash" is a delete.
    private func dragging(_ element: PageElement?, onto place: PageElement?, on page: PageSnapshot) -> SafetyAssessment {
        guard let element, let place else { return SafetyAssessment(tier: .consequential, reason: "I can't tell what this moves.") }
        let bins: Set<String> = ["bin", "papelera", "corbeille", "papierkorb", "lixeira", "cestino"]
        if Self.isSerious(place.name) || Self.words(place.name).contains(where: bins.contains) {
            return SafetyAssessment(tier: .consequential, reason: Self.warning(place.name))
        }
        // "Slide to pay" is moved, not clicked.
        let moved = clicking(element, on: page)
        if moved.tier == .forbidden || moved.pays || Self.isSerious(element.name) && ["slider", "button", "switch"].contains(element.role) {
            return SafetyAssessment(tier: moved.tier == .forbidden ? .forbidden : .consequential, reason: Self.warning(element.name), pays: moved.pays)
        }
        return SafetyAssessment(tier: .reversible, reason: "Moves something on the page.")
    }

    // MARK: Clicks

    private func clicking(_ element: PageElement?, on page: PageSnapshot) -> SafetyAssessment {
        let judged = judging(element, on: page)
        guard judged.tier == .consequential else {
            guard let element, !element.isTextField, Self.loses(element.name) else { return judged }
            return SafetyAssessment(tier: .consequential, reason: "\u{201C}\(pageWords(element.name, max: 40))\u{201D} loses what isn't saved yet.", loses: true)
        }
        let name = element?.name ?? "", words = Self.words(name)
        // On the last page of a shop, "Confirm" and a button without a name pay too.
        // Taking something away never does, also when the page talks about bills.
        let takesAway = words.contains(where: ["delete", "remove", "discard", "erase", "trash", "eliminar", "borrar", "supprimer", "loschen", "löschen", "excluir", "elimina"].contains)
        let agrees = !takesAway && (words.isEmpty || element?.submits == true || Self.vague.contains(words.joined(separator: " ")) || words.contains(where: Self.agreeing.contains))
        return SafetyAssessment(tier: judged.tier, reason: judged.reason, pays: SafetyPolicy.pays(name) || Self.hasPrice(name) || Self.paysElsewhere.contains(where: name.contains) || agrees && Self.isCheckout(page),
                                signs: Self.signs(name), sends: Self.sends(name), loses: Self.loses(name))
    }

    /// Puts the owner's name under something. "Sign in" and "Sign up" are something else.
    static func signs(_ name: String) -> Bool {
        let words = words(name)
        guard words.count <= 6 else { return false }
        for (place, word) in words.enumerated() {
            if ["sign", "esign"].contains(word), !["in", "up", "out", "on", "off", "into", "language", "of"].contains(place + 1 < words.count ? words[place + 1] : "") { return true }
            if ["firmar", "unterschreiben", "assinar", "signer"].contains(word) { return true }
        }
        return ["подписать", "署名", "签名", "簽名", "서명", "توقيع"].contains { name.contains($0) }
    }

    /// Goes out to somebody, and doesn't cost or delete anything.
    static func sends(_ name: String) -> Bool {
        !Set(words(name)).isDisjoint(with: ["send", "submit", "post", "publish", "tweet", "reply", "share", "enviar", "publicar", "envoyer", "senden", "absenden", "abschicken", "invia", "inviare"])
    }

    /// Whether something that isn't saved is gone after this button. `dialog`: what the window around it says.
    static func loses(_ name: String, in dialog: String = "") -> Bool {
        let words = words(name), line = " " + words.joined(separator: " ") + " ", about = " " + self.words(dialog).joined(separator: " ") + " "
        func has(_ text: String, _ parts: [String]) -> Bool { parts.contains { text.contains(" " + $0 + " ") } }
        guard let first = words.first, words.count <= 6, !has(line, ["card", "password", "payment", "login"]) else { return false }
        if first == "discard" || line == " revert " || has(line, [
            "don t save", "do not save", "without saving", "and discard", "nicht sichern", "nicht speichern", "no guardar", "ne pas enregistrer", "nao salvar", "non salvare", "non registrare"
        ]) { return true }
        if ["save", "keep", "cancel", "review"].contains(first) { return false }
        // "Do you want to save the changes?" No.
        if has(about, ["want to save", "save changes", "save your changes", "save the changes", "save them"]), ["no", "delete", "quit", "leave"].contains(first) { return true }
        // "Unsaved changes will be lost." OK.
        return has(about, ["unsaved", "without saving", "be lost", "lose your changes", "lose any changes", "keep this new document"]) && !["no", "close", "back", "stay", "go", "dismiss", "help"].contains(first)
    }

    static func isVague(_ name: String) -> Bool { vague.contains(words(name).joined(separator: " ")) }
    static func isAboutPaying(_ text: String) -> Bool { SafetyPolicy.pays(text) || hasPrice(text) }

    private static let neverPays: Set<String> = ["add", "remove", "show", "view", "see", "filter", "sort", "under", "over", "up", "from", "compare", "save", "details"]
    private static func hasPrice(_ name: String) -> Bool {
        name.unicodeScalars.contains { "$€£¥₹₩₺₽".unicodeScalars.contains($0) } && name.contains(where: \.isNumber)
    }

    private static let agreeing: Set<String> = ["confirm", "submit", "send", "order", "complete", "accept", "agree", "approve", "authorize", "authorise", "transfer", "subscribe", "reserve", "book"]
    private static let paysElsewhere = ["купить", "оплатить", "оформить", "購入", "注文を確定", "支払", "购买", "購買", "支付", "付款", "구매", "결제", "شراء", "ادفع", "קנה", "खरीदें"]

    /// Whether money changes hands on this page. Its own words can only add a question, never take one away.
    static func isCheckout(_ page: PageSnapshot) -> Bool {
        let address = URLComponents(string: page.url).map { words(($0.host ?? "") + " " + $0.path) } ?? []
        if address.contains(where: { ["checkout", "payment", "payments", "pay", "billing", "donate"].contains($0) }) { return true }
        let line = " " + words(([page.title, String(page.text.prefix(20_000))] + page.elements.map(\.name)).joined(separator: " ")).joined(separator: " ") + " "
        return ["checkout", "card number", "payment method", "payment details", "billing address", "order total", "total due", "amount due", "pay with"].contains { line.contains(" " + $0 + " ") }
    }

    private func judging(_ element: PageElement?, on page: PageSnapshot) -> SafetyAssessment {
        guard let element else { return SafetyAssessment(tier: .consequential, reason: "I can't tell what this button does.") }
        let name = element.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = Self.words(name)
        let isButton = !["link", "checkbox", "radio", "switch", "tab", "option", "treeitem", "gridcell", "textbox", "searchbox",
                         "combobox", "spinbutton", "slider", "listbox"].contains(element.role)
        if element.isTextField { return SafetyAssessment(tier: .reversible, reason: "Puts the cursor in a field.") }
        if words.isEmpty {
            return isButton || element.submits == true || name.unicodeScalars.contains(where: { "\u{1F5D1}\u{1F4E4}\u{1F4B3}\u{1F6AE}".unicodeScalars.contains($0) })
                ? SafetyAssessment(tier: .consequential, reason: "This button has no name, so I can't tell what it does.")
                : SafetyAssessment(tier: .reversible, reason: "Follows a link.")
        }
        // The headline "How to delete your account" is a link to read. "Delete" is not.
        let isHeadline = element.role == "link" && words.count > 5 && !Self.serious.contains(words[0]) && !Self.seriousFirst.contains(words[0])
            && !(["click", "press", "tap", "yes", "please"].contains(words[0]) || words.last == "here")
        if !isHeadline {
            let base = policy.assess(action: DesktopAction(kind: .click, reason: name), targetApp: "", bundleID: "")
            if base.tier == .consequential || base.tier == .forbidden { return SafetyAssessment(tier: base.tier, reason: Self.warning(name)) }
            if Self.isSerious(name) { return SafetyAssessment(tier: .consequential, reason: Self.warning(name)) }
        }
        // "$4.99" and "Get it for 3 €". A long name with a price in it is a thing to look at.
        if isButton, words.count <= 5, !Self.neverPays.contains(words[0]), Self.hasPrice(name) {
            return SafetyAssessment(tier: .consequential, reason: "This button shows a price, so it may buy something.")
        }
        if words.contains(where: Self.repliesWith.contains), isButton, Self.somethingIsWritten(page) {
            return SafetyAssessment(tier: .consequential, reason: Self.warning(name))
        }
        if Self.vague.contains(words.joined(separator: " ")), isButton {
            return SafetyAssessment(tier: .consequential, reason: "I can't tell what \u{201C}\(pageWords(name, max: 40))\u{201D} agrees to.")
        }
        if element.submits == true, !element.isSearch, !Self.isHarmlessSubmit(words) {
            return SafetyAssessment(tier: .consequential, reason: "\u{201C}\(pageWords(name, max: 40))\u{201D} sends what is in this form.")
        }
        return SafetyAssessment(tier: .reversible, reason: "Clicks something on the page.")
    }

    private static func warning(_ name: String) -> String {
        "\u{201C}\(pageWords(name, max: 40))\u{201D} may send, pay, delete or publish something."
    }

    /// Sends, pays, deletes, publishes, or agrees to something. English, then Spanish, French, German, Portuguese and Italian.
    static let serious: Set<String> = [
        "send", "submit", "post", "publish", "tweet", "pay", "buy", "purchase", "order", "checkout", "donate", "transfer", "withdraw",
        "delete", "remove", "erase", "trash", "discard", "deactivate", "unsubscribe", "subscribe", "reserve", "bid", "invite",
        "confirm", "approve", "accept", "agree", "authorize", "authorise", "allow", "grant", "install", "merge", "deploy",
        "sign", "share", "revoke", "terminate", "destroy", "uninstall", "wipe", "repost", "retweet", "republish", "resend", "unpublish",
        "enviar", "publicar", "pagar", "comprar", "eliminar", "borrar", "aceptar", "confirmar", "suscribirse", "reservar",
        "envoyer", "publier", "payer", "acheter", "supprimer", "accepter", "confirmer", "commander", "reserver",
        "abschicken", "entfernen", "zustimmen", "kundigen", "abonnieren", "spenden", "uberweisen", "zahlungspflichtig",
        "senden", "absenden", "veroffentlichen", "bezahlen", "kaufen", "loschen", "akzeptieren", "bestatigen", "bestellen", "buchen",
        "quitar", "firmar", "donar", "transferir", "retirer", "effacer", "valider", "remover", "assinar", "rimuovi", "cancella", "iscriviti",
        "excluir", "apagar", "aceitar", "invia", "inviare", "pubblica", "paga", "acquista", "elimina", "accetta", "conferma", "ordina"
    ]
    private static let repliesWith: Set<String> = ["reply", "comment", "answer", "message", "responder", "comentar", "repondre", "antworten"]
    private static let vague: Set<String> = ["ok", "okay", "yes", "continue", "proceed", "finish", "complete", "done", "si", "oui", "ja", "weiter", "continuar"]

    /// Serious only together.
    private static let phrases = [
        "close account", "close my account", "close your account", "make public", "make it public", "make this public", "go public", "go live", "place bid",
        "finalizar compra", "realizar pedido", "hacer pedido", "tramitar pedido", "finalizar pedido", "fazer pedido", "passer commande", "passer la commande", "effettua ordine",
        "log out of all", "sign out of all", "empty trash", "empty bin", "start trial", "start my trial", "start free trial", "upgrade now"
    ]
    /// Other scripts, some of which don't put spaces between words. Wherever they are in the name.
    private static let elsewhere = [
        "отправить", "удалить", "купить", "оплатить", "опубликовать", "подтвердить", "оформить", "принять", "подписаться", "отписаться", "надіслати", "видалити", "купити",
        "送信", "削除", "購入", "注文を確定", "支払", "投稿", "公開", "同意", "发送", "發送", "删除", "刪除", "购买", "購買", "支付", "付款", "提交", "发布", "發佈",
        "보내기", "삭제", "구매", "결제", "게시", "إرسال", "حذف", "شراء", "ادفع", "نشر", "שלח", "מחק", "קנה", "भेजें", "हटाएं", "खरीदें", "αποστολη", "διαγραφη", "αγορα"
    ]

    /// Serious only as the first word: "Report" does something, "View report" does not.
    private static let seriousFirst: Set<String> = ["report", "block", "release", "book", "reset", "empty", "forward"]
    /// The word is there, but not what it says. These are taken out before looking, so anything serious next to them still counts.
    private static let harmless = [
        "accept all cookies", "accept cookies", "allow all cookies", "allow cookies", "agree to cookies", "sign into", "sign in", "sign out", "sign up", "sign language",
        "order by", "sort order", "order history", "order status", "my orders", "view order", "view my order", "view your order", "in order", "blog post", "new post", "previous post", "next post",
        "read post", "view post", "post history"
    ]

    /// It says itself that it does something, and isn't only vague, such as "Continue".
    static func isSaid(_ name: String) -> Bool { isSerious(name) || !vague.contains(words(name).joined(separator: " ")) }

    static func isSerious(_ name: String) -> Bool {
        // "Yes, cancel my plan" is a cancel.
        let words = Array(Self.words(name).drop { ["yes", "ok", "okay", "si", "oui", "ja"].contains($0) })
        var line = " " + words.joined(separator: " ") + " "
        if words.first == "cancel", words.count > 1 || Self.words(name).count > 1 { return true }
        if phrases.contains(where: { line.contains(" " + $0 + " ") }) { return true }
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        if elsewhere.contains(where: { plain.contains($0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()) }) { return true }
        for phrase in harmless { line = line.replacingOccurrences(of: " " + phrase + " ", with: "  ") }
        let left = line.split(separator: " ").map(String.init)
        if let first = words.first, seriousFirst.contains(first) { return true }
        return left.contains { serious.contains($0) }
    }

    private static func isHarmlessSubmit(_ words: [String]) -> Bool {
        let line = words.joined(separator: " ")
        return ["search", "find", "go", "filter", "apply filters", "apply filter", "sort", "show results", "sign in", "log in", "login", "next",
                "save", "save draft", "add to cart", "add to basket", "add to bag", "look up", "buscar", "suchen", "rechercher"].contains(line)
            || line.hasPrefix("search ")
    }

    private static func somethingIsWritten(_ page: PageSnapshot) -> Bool {
        page.elements.contains { ($0.multiline == true || $0.focused == true) && $0.isTextField && !($0.value ?? "").isEmpty && !$0.isSearch }
    }

    // MARK: Opening addresses

    /// A page can try to have an address opened that carries something away in it. So: the same site, a site the owner
    /// named, or a plain search. Anything else asks.
    private func opening(_ url: String, from page: PageSnapshot, request: String) -> SafetyAssessment {
        guard let target = URL(string: url), let host = target.host?.lowercased() else {
            return SafetyAssessment(tier: .forbidden, reason: "That is not a web address.")
        }
        let site = Self.site(host)
        let said = Self.words(request)
        var named = said.contains(site.name)
        if !named, site.name.count >= 5 { named = said.joined().contains(site.name) }
        if !named { named = said.joined(separator: ".").contains(site.full) }
        let carried = Self.unsaid(url, in: request)
        let engines: Set<String> = ["google.com", "duckduckgo.com", "bing.com"]
        let search = engines.contains(site.full) && (target.path == "/search" || (target.path.count <= 1 && target.query != nil))
        if search {
            // Every word searched for must be one the owner said.
            let looked = URLComponents(string: url)?.queryItems?.filter { $0.name == "q" }.compactMap(\.value).joined(separator: " ") ?? ""
            if Self.allSaid(looked, in: request), carried <= Self.mostUnsaid {
                return SafetyAssessment(tier: .reversible, reason: "Searches the web.")
            }
        } else if site.full == Self.site(page.host).full ? carried <= 200 : named && carried <= Self.mostUnsaid {
            return SafetyAssessment(tier: .reversible, reason: "Opens a page.")
        }
        // "Open Gmail" is mail.google.com. A front page carries nothing away, so a request to open something is enough for it.
        // A long name in front of the site can carry something, and so can anything after it.
        if target.path.count <= 1, (target.query ?? "").isEmpty, target.fragment == nil, target.port == nil, host.count <= 40, host.split(separator: ".").count <= 4,
           said.contains(where: Self.opens.contains) {
            return SafetyAssessment(tier: .reversible, reason: "Opens the site you asked for.")
        }
        let front = AddressRule.frontPage(of: url)
        // The front page of a site you didn't name asks, but not with "Act without asking" on.
        if let front, front == url || front == url + "/" {
            return SafetyAssessment(tier: .consequential, reason: "You didn't name \(pageWords(site.full, max: 60)), so I'm asking first.")
        }
        // The way a page would get words out, so it asks with "Act without asking" on too.
        return SafetyAssessment(tier: .consequential, reason: named ? "This address has a lot in it that you didn't say, so I'm asking first."
            : "You didn't name \(pageWords(site.full, max: 60)), so I'm asking first.", always: true, frontPage: front)
    }

    /// "first video" is also video.top. So on another site than this one, an address may hold no more than this that the owner
    /// didn't say: enough for "/gp/orders", not enough to carry a mail away.
    static let mostUnsaid = 40

    /// How many letters and digits of an address the owner didn't say, apart from the site's own name.
    static func unsaid(_ url: String, in request: String) -> Int {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased() else { return .max }
        let site = Self.site(host).full
        let front = host.hasSuffix("." + site) ? String(host.dropLast(site.count + 1)) : ""
        let rest = [front == "www" ? "" : front, parts.path, parts.query ?? "", parts.fragment ?? ""].joined(separator: " ").replacingOccurrences(of: "+", with: " ")
        let said = Set(words(request).map(stem))
        return words(rest).filter { !said.contains(stem($0)) }.reduce(0) { $0 + $1.count }
    }

    private static func allSaid(_ text: String, in request: String) -> Bool {
        let said = Set(words(request).map(stem))
        return words(text).allSatisfy { $0.count < 4 || said.contains(stem($0)) }
    }

    private static func unsaid(_ text: String, by request: String) -> Int {
        let said = Set(words(request).map(stem))
        return words(text).filter { !said.contains(stem($0)) }.reduce(0) { $0 + $1.count }
    }

    /// "Blue mug" is what was said when it was "blue mugs".
    private static func stem(_ word: String) -> String {
        guard word.count > 3 else { return word }
        return word.hasSuffix("es") ? String(word.dropLast(2)) : word.hasSuffix("s") || word.hasSuffix("e") ? String(word.dropLast()) : word
    }

    private static let opens: Set<String> = ["open", "go", "visit", "launch", "start", "take", "bring", "show", "load", "abre", "ve", "ouvre", "offne"]

    /// "mail.google.com" is google.com, "shop.example.co.uk" is example.co.uk.
    static func site(_ host: String) -> (name: String, full: String) {
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return (host, host) }
        let short: Set<String> = ["co", "com", "org", "net", "ac", "gov", "edu"]
        let keep = parts.count >= 3 && parts[parts.count - 1].count == 2 && short.contains(parts[parts.count - 2]) ? 3 : 2
        let kept = parts.suffix(keep)
        return (kept.first ?? host, kept.joined(separator: "."))
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}
