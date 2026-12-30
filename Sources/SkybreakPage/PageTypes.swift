import Foundation

/// One control on a web page, as the extension lists it. `id` is only good together with the page's `docID`.
public struct PageElement: Codable, Sendable, Equatable {
    public let id: String
    public let role: String
    public let name: String
    public var value: String?
    public var disabled: Bool?
    public var expanded: Bool?
    public var selected: Bool?
    public var focused: Bool?
    public var multiline: Bool?
    public var options: [String]?
    /// The row or card around it, when several controls share a name.
    public var context: String?
    /// Pressing it sends a form.
    public var submits: Bool?
    /// Only the action and Chrome's autofill state. Passwords are never listed.
    public var signIn: Bool?
    public var autofilled: Bool?
    /// "search" or "form", for a form's fields and its send button.
    public var form: String?
    /// Where a link goes. For scripts. It isn't in the list the model reads.
    public var href: String?
    /// `[x, y, width, height]`. Used only to keep the list in reading order, never to click.
    public var rect: [Double]?

    public init(
        id: String, role: String, name: String, value: String? = nil, disabled: Bool? = nil, expanded: Bool? = nil,
        selected: Bool? = nil, focused: Bool? = nil, multiline: Bool? = nil, options: [String]? = nil,
        context: String? = nil, submits: Bool? = nil, form: String? = nil, href: String? = nil, rect: [Double]? = nil
    ) {
        self.id = id
        self.role = role
        self.name = name
        self.value = value
        self.disabled = disabled
        self.expanded = expanded
        self.selected = selected
        self.focused = focused
        self.multiline = multiline
        self.options = options
        self.context = context
        self.submits = submits
        self.form = form
        self.href = href
        self.rect = rect
    }

    public var isTextField: Bool { ["textbox", "searchbox", "combobox", "spinbutton"].contains(role) }
    public var isSearch: Bool { role == "searchbox" || form == "search" }
}

public struct PageTab: Codable, Sendable, Equatable {
    public let id: Int
    public let title: String
    public let url: String
    /// The tab the owner is looking at.
    public let active: Bool
    /// In front in its own window, which may be behind another one.
    public var shown: Bool?
    public var windowId: Int?
    public var index: Int?
    public var groupId: Int?
    /// How long ago it was last in front.
    public var idleMs: Double?
    public var pinned: Bool?
    public var audible: Bool?
    public var muted: Bool?
    public var asleep: Bool?
    /// A bank or password site. Never named to a model.
    public var sensitive: Bool?

    public init(
        id: Int, title: String, url: String, active: Bool, shown: Bool? = nil, windowId: Int? = nil, index: Int? = nil, groupId: Int? = nil,
        idleMs: Double? = nil, pinned: Bool? = nil, audible: Bool? = nil, muted: Bool? = nil, asleep: Bool? = nil, sensitive: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.active = active
        self.shown = shown
        self.windowId = windowId
        self.index = index
        self.groupId = groupId
        self.idleMs = idleMs
        self.pinned = pinned
        self.audible = audible
        self.muted = muted
        self.asleep = asleep
        self.sensitive = sensitive
    }
}

/// One thing a site offers to agents (WebMCP).
public struct SiteOffer: Sendable, Equatable {
    public let name: String
    public let about: String

    public init(name: String, about: String) {
        self.name = name
        self.about = about
    }
}

/// Only the page, without the rest of the screen. Password and card fields are black in it.
public struct TabPicture: Sendable, Equatable {
    public let jpeg: Data
    /// In points of the picture.
    public let width: Int
    public let height: Int
    /// The part of the page it shows, in the page's own points. A place in the picture times `viewWidth / width` is a place on the page.
    public let viewWidth: Double
    public let viewHeight: Double
    public let tabID: Int
    public let docID: String

    public init(jpeg: Data, width: Int, height: Int, viewWidth: Double, viewHeight: Double, tabID: Int, docID: String) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
        self.tabID = tabID
        self.docID = docID
    }
}

public struct PageSnapshot: Sendable, Equatable {
    public let tabID: Int
    public let docID: String
    public let seq: Int
    public let url: String
    public let title: String
    public let elements: [PageElement]
    public let text: String
    /// Frames from other sites that could not be read.
    public let hiddenFrames: Int
    /// Most of what is in view is painted, as in a drawing app or a map.
    public let drawn: Bool
    public let readMs: Double
    /// Something in view says that it is still loading. What isn't there may still come.
    public var busy = false
    /// Where it is on the screen, when the browser said so.
    public var viewport: PageViewport?
    /// What the site says it offers to agents by itself. Its own words, so as little trusted as the rest of the page.
    public var offers: [SiteOffer] = []
    /// Who is signed in there, when the page says it. The page's own words too.
    public var account: String?
    /// Not a web page but the window of an app on this Mac.
    public var app: AppFacts?

    public init(
        tabID: Int, docID: String, seq: Int = 0, url: String, title: String, elements: [PageElement],
        text: String = "", hiddenFrames: Int = 0, drawn: Bool = false, readMs: Double = 0, viewport: PageViewport? = nil
    ) {
        self.tabID = tabID
        self.docID = docID
        self.seq = seq
        self.url = url
        self.title = title
        self.elements = elements
        self.text = text
        self.hiddenFrames = hiddenFrames
        self.drawn = drawn
        self.readMs = readMs
        self.viewport = viewport
    }

    public func element(_ id: String) -> PageElement? { elements.first { $0.id == id } }

    public var host: String {
        let host = URL(string: url)?.host?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func replacing(_ element: PageElement) -> PageSnapshot {
        var page = PageSnapshot(tabID: tabID, docID: docID, seq: seq, url: url, title: title, elements: elements.map { $0.id == element.id ? element : $0 },
                                text: text, hiddenFrames: hiddenFrames, drawn: drawn, readMs: readMs, viewport: viewport)
        page.offers = offers
        page.account = account
        page.app = app
        page.busy = busy
        return page
    }

    /// Only what a web page would know. For the rules of a page, when an app shows one.
    var withoutApp: PageSnapshot {
        var page = self
        page.app = nil
        return page
    }

    /// Whether a second look shows the same. Where the cursor is doesn't count.
    func looksLike(_ other: PageSnapshot) -> Bool { text == other.text && showsTheSame(as: other) }

    /// The same without the text, which isn't always read.
    func showsTheSame(as other: PageSnapshot) -> Bool {
        func plain(_ element: PageElement) -> PageElement {
            var element = element
            element.focused = nil
            element.rect = nil
            return element
        }
        return tabID == other.tabID && docID == other.docID && url == other.url && title == other.title && app?.dialog == other.app?.dialog && elements.map(plain) == other.elements.map(plain)
    }

    /// Pages drawn as one picture, or that give the extension nothing to work with.
    public var needsPicture: Bool {
        if PageSites.drawsItself(url) { return true }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        // Charts between a lot of words are not what a page is about.
        // Few words and few buttons can still be all there is, as on a page that says "Click to start".
        return drawn && words < 1_500 || elements.count < 3 && words < 80 && (words == 0 || hiddenFrames > 0)
    }

    /// This page with the cursor in another field, and what was typed there, until the next read shows the real thing.
    func withCursor(in id: String, typed: String? = nil) -> PageSnapshot {
        let now = elements.map { element in
            var element = element
            element.focused = element.id == id ? true : nil
            if element.id == id, let typed { element.value = String(typed.prefix(200)) }
            return element
        }
        var page = PageSnapshot(tabID: tabID, docID: docID, seq: seq, url: url, title: title, elements: now, text: text, hiddenFrames: hiddenFrames, drawn: drawn, readMs: readMs, viewport: viewport)
        page.offers = offers
        page.account = account
        page.app = app
        page.busy = busy
        return page
    }

    /// This page after a read that only listed what changed.
    public func updated(
        seq: Int, url: String? = nil, title: String, changed: [PageElement], removed: [String], text: String?, hiddenFrames: Int, drawn: Bool = false, readMs: Double, viewport: PageViewport? = nil
    ) -> PageSnapshot {
        let gone = Set(removed)
        var byID = [String: PageElement](uniqueKeysWithValues: elements.filter { !gone.contains($0.id) }.map { ($0.id, $0) })
        for element in changed { byID[element.id] = element }
        let sorted = byID.values.sorted { a, b in
            let ka = Self.order(a), kb = Self.order(b)
            return ka.0 != kb.0 ? ka.0 < kb.0 : (ka.1 != kb.1 ? ka.1 < kb.1 : a.id < b.id)
        }
        var page = PageSnapshot(
            tabID: tabID, docID: docID, seq: seq, url: url ?? self.url, title: title, elements: sorted, text: text ?? self.text,
            hiddenFrames: hiddenFrames, drawn: drawn, readMs: readMs, viewport: viewport ?? self.viewport)
        page.offers = offers
        page.account = account
        page.app = app
        page.busy = busy
        return page
    }

    private static func order(_ element: PageElement) -> (Double, Double) {
        guard let rect = element.rect, rect.count == 4 else { return (.infinity, 0) }
        return ((rect[1] / 12).rounded(), rect[0])
    }
}

public enum PageSites {
    /// Documents, sheets, drawings and maps. Their content is painted, so there are no buttons to list. Any site like that is
    /// noticed from the page itself (`PageSnapshot.drawn`). For these few, that look is saved.
    public static func drawsItself(_ address: String) -> Bool {
        guard let url = URL(string: address), let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        if host == "docs.google.com" {
            // An open document is drawn. The list of documents is an ordinary page.
            return path.contains("/d/")
        }
        if host.hasPrefix("maps.google.") || (host.contains("google.") && path.hasPrefix("/maps")) { return true }
        return ["figma.com", "miro.com", "canva.com", "excalidraw.com", "tldraw.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// A page's own words, made safe to put in a prompt or on one line of the screen.
public func pageWords(_ text: String, max: Int) -> String {
    var out = ""
    var space = false
    var count = 0
    for scalar in text.unicodeScalars {
        if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
            space = !out.isEmpty
            continue
        }
        if count >= max { return out + "…" }
        if space { out += " "; space = false; count += 1 }
        switch scalar {
        case "<": out += "‹"
        case ">": out += "›"
        default: out.unicodeScalars.append(scalar)
        }
        count += 1
    }
    return out
}
