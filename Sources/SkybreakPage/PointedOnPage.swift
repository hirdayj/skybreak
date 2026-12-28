import CloudglideCore
import Foundation

/// Where the page is on the screen, as the browser says it. Lengths of the page are in the page's own pixels.
public struct PageViewport: Codable, Sendable, Equatable {
    public var width: Double
    public var height: Double
    /// The browser's own zoom. 1 when it isn't known.
    public var zoom: Double?
    public var screenX: Double?
    public var screenY: Double?
    public var outerWidth: Double?
    public var outerHeight: Double?

    public init(width: Double, height: Double, zoom: Double? = nil, screenX: Double? = nil, screenY: Double? = nil, outerWidth: Double? = nil, outerHeight: Double? = nil) {
        self.width = width
        self.height = height
        self.zoom = zoom
        self.screenX = screenX
        self.screenY = screenY
        self.outerWidth = outerWidth
        self.outerHeight = outerHeight
    }

    /// Where a part of the page is on the screen, `[x, y, width, height]`. Nil when that isn't known.
    public func onScreen(_ part: [Double]? = nil) -> [Double]? {
        guard let screenX, let screenY, let outerHeight, width > 0, height > 0, (part ?? []).isEmpty || part?.count == 4 else { return nil }
        let zoom = zoom ?? 1, part = part?.count == 4 ? part! : [0, 0, width, height]
        guard (0.2...6).contains(zoom) else { return nil }
        return [screenX + part[0] * zoom, screenY + max(0, outerHeight - height * zoom) + part[1] * zoom, part[2] * zoom, part[3] * zoom]
    }

    /// Whether the page fills its window under the usual bars. With a panel beside it or below it, where it starts is a guess.
    public var isPlain: Bool {
        guard let outerWidth, let outerHeight else { return false }
        let zoom = zoom ?? 1
        return abs(outerWidth - width * zoom) <= 18 && (50...170).contains(outerHeight - height * zoom)
    }

    /// A point on the screen as a point on the page. Nil when it is on the bars of the browser or beside the page.
    public func point(x: Double, y: Double) -> (x: Double, y: Double)? {
        guard let screenX, let screenY, let outerHeight, width > 0, height > 0 else { return nil }
        let zoom = zoom ?? 1
        guard (0.2...6).contains(zoom) else { return nil }
        // The bars are above the page. Below it a window on the Mac has nothing.
        let top = screenY + max(0, outerHeight - height * zoom)
        let onPage = (x: (x - screenX) / zoom, y: (y - top) / zoom)
        return onPage.x >= 0 && onPage.y >= 0 && onPage.x < width && onPage.y < height ? onPage : nil
    }
}

extension PageSnapshot {
    /// The control at a point on the page: the smallest one that holds it.
    public func element(atX x: Double, y: Double) -> PageElement? {
        func holds(_ rect: [Double]) -> Bool { rect.count == 4 && x >= rect[0] && y >= rect[1] && x <= rect[0] + rect[2] && y <= rect[1] + rect[3] }
        return elements.filter { $0.rect.map(holds) ?? false }.min { a, b in
            let one = a.rect ?? [], other = b.rect ?? []
            return one[2] * one[3] < other[2] * other[3]
        }
    }

    /// The control that was under the pointer. Nil when the pointer was somewhere else, or on plain text.
    public func element(under pointed: PointedAt) -> PageElement? {
        // What it was when they began to speak, also when the page has scrolled since.
        if let had = pointed.element, let id = had.id, let same = elements.first(where: { $0.id == id && $0.role == had.role && $0.name == had.name }) { return same }
        // It is gone by now. Something else in that place isn't what they meant.
        if pointed.element?.id != nil { return nil }
        // The places in an app are places on the screen already.
        if app != nil { return element(atX: pointed.x, y: pointed.y) }
        return viewport?.point(x: pointed.x, y: pointed.y).flatMap { element(atX: $0.x, y: $0.y) }
    }
}

extension QuickPromptBuilder {
    /// Said on the person's side of the prompt, and only with an id: the element's name is in the list of controls, inside the page's own part.
    static func pointed(_ id: String?) -> String {
        id.map { "When they began to speak, the pointer was on \($0). Words like \"this\", \"that\" and \"here\" mean that one.\n" } ?? ""
    }
}
