import CloudglideCore
import Foundation

/// Who does a request.
public enum Lane: String, Codable, Sendable, Equatable {
    /// An exact command. No model.
    case instant
    /// The page as text, and the quick model.
    case page
    /// A screenshot, and the deeper model.
    case deep
}

/// Why. A fixed list, so that the timing log can never hold a word the owner said.
public enum RouteReason: String, Codable, Sendable, Equatable {
    case exactCommand = "exact command"
    case shortPageRequest = "short request on a page"
    case aboutTabs = "about tabs"
    case shortAppRequest = "short request in an app"
    case notInBrowser = "not in a browser"
    case noExtension = "no browser extension"
    case noQuickModel = "no quick model"
    case unreadablePage = "page can't be read"
    case needsPicture = "needs a picture"
    case bigTask = "big task"
    case otherApp = "names another app"
    case tooLong = "too long"
    case tooHard = "too hard for the quick model"
    case quickModelFailed = "quick model didn't answer"
    case twoFailures = "two steps failed"
    case notForMe = "not meant for it"
}

public struct Route: Sendable, Equatable {
    public let lane: Lane
    public let reason: RouteReason

    public init(_ lane: Lane, _ reason: RouteReason) {
        self.lane = lane
        self.reason = reason
    }
}

/// What is in front of the owner right now.
public struct RouteContext: Sendable, Equatable {
    public var browserInFront: Bool
    public var extensionConnected: Bool
    public var quickModelReady: Bool
    /// The front tab's address, when known.
    public var address: String
    /// A connected browser is open somewhere, also behind another app. That is enough for tabs.
    public var browserReachable: Bool
    /// The other apps that are open on this Mac, in small letters.
    public var openApps: [String]

    /// The window in front can be read as text, and other apps too.
    public var appsReadable: Bool

    public init(browserInFront: Bool, extensionConnected: Bool, quickModelReady: Bool, address: String = "", browserReachable: Bool? = nil, openApps: [String] = [], appsReadable: Bool = false) {
        self.browserInFront = browserInFront
        self.extensionConnected = extensionConnected
        self.quickModelReady = quickModelReady
        self.address = address
        self.browserReachable = browserReachable ?? extensionConnected
        self.openApps = openApps
        self.appsReadable = appsReadable
    }
}

/// Plain code decides, because asking a model to decide would add a wait to every request.
public enum LaneRouter {
    public static let mostWords = 20

    /// `triedInstant`: the exact command turned out not to be possible (no such app, no such button).
    public static func route(_ request: String, in context: RouteContext, triedInstant: Bool = false) -> Route {
        if !triedInstant, !Chore.isMultiStep(request), !EndOfJob.isOngoing(request), isExactCommand(request, in: context) { return Route(.instant, .exactCommand) }
        // Tabs need no page and no screenshot, whatever is in front.
        if context.browserReachable, TabTalk.isAboutTabs(request), !Chore.transfersText(request) {
            let words = PageRisk.words(request)
            if !words.contains(where: big.contains), words.count <= 60 { return context.quickModelReady ? Route(.page, .aboutTabs) : Route(.deep, .noQuickModel) }
        }
        // Whatever is in front has nothing to do with it, so how that has to be read doesn't matter.
        let away = LookUp.isAboutTheWorld(request) && context.quickModelReady
        // Without the extension, a browser is an app like any other.
        let onPage = context.browserInFront && context.extensionConnected
        if !onPage, !context.appsReadable { return Route(.deep, context.browserInFront ? .noExtension : .notInBrowser) }
        let all = PageRisk.words(request)
        // Words to type don't count: "reply saying ..." is one step, whatever the message says and however long it is.
        let words = all.firstIndex(where: startsDictation.contains).map { Array(all[...$0]) } ?? all
        let line = " " + words.joined(separator: " ") + " "
        // One script can do a long list of small things. Reading and judging many of them is still for the deeper model.
        let chore = Chore.sounds(request) && context.quickModelReady
        // Before the ones that need a picture: a big copy works on a page that draws itself too.
        if !away, Chore.isLong(words.joined(separator: " ")), context.quickModelReady { return Route(.deep, .bigTask) }
        if onPage, context.quickModelReady, PaintedWriting.takesWords(context.address), PaintedWriting.sounds(request) { return Route(.page, .shortPageRequest) }
        if away, words.count <= mostWords { return Route(.page, onPage ? .shortPageRequest : .shortAppRequest) }
        if onPage, PageSites.drawsItself(context.address) { return Route(.deep, .needsPicture) }
        if needsPicture(line, first: words.first ?? "") { return Route(.deep, .needsPicture) }
        if big.contains(where: { line.contains(" " + $0 + " ") }) { return Route(.deep, .bigTask) }
        // Another one than these is rare, and the quick model says so. When apps can be read, it goes there itself.
        if !context.appsReadable, context.openApps.contains(where: { line.contains(" in " + $0 + " ") || line.contains(" to " + $0 + " ") || line.contains(" from " + $0 + " ") || line.contains(" into " + $0 + " ") }) {
            return Route(.deep, .otherApp)
        }
        if !context.appsReadable, (line.contains(" my desktop ") || line.contains(" the desktop ") || line.contains(" system settings ")) { return Route(.deep, .otherApp) }
        if words.count > (chore ? 3 * mostWords : mostWords) { return Route(.deep, .tooLong) }
        guard context.quickModelReady else { return Route(.deep, .noQuickModel) }
        return Route(.page, onPage ? .shortPageRequest : .shortAppRequest)
    }

    private static let startsDictation: Set<String> = ["saying", "says", "write", "type"]

    static func isExactCommand(_ request: String, in context: RouteContext) -> Bool {
        if PageCommand.target(in: request) != nil || UndoBook.isAsked(request) || DayTime.answer(to: request) != nil || MacCommand.parse(request) != nil { return true }
        // A tab can be shown from any app, not only with the browser in front.
        if context.browserReachable, TabCommand.parse(request) != nil || PageCommand.parse(request)?.isTab == true { return true }
        if let open = OpenRequest.parse(request) {
            if open.place != nil || open.newTab { return true }
            // Cloudglide's own rules leave out every name with "YouTube" in it. Here it is a name like any other.
            if context.browserReachable, LocalIntent.parse(request) == nil, !PageRisk.words(request).contains(where: { counting.contains($0) || $0 == "tab" }) { return true }
        }
        if case .launch = LocalIntent.parse(request) {
            let words = PageRisk.words(request)
            // "The first video" is on the page. It is not an app.
            return words.count <= 7 && !words.contains("tab") && !words.contains("and") && !words.contains(where: counting.contains)
        }
        // A head start only. Any other site is searched through its own field the first time, and just as fast after that.
        if case .youtube = LocalIntent.parse(request) { return !(LocalIntent.parse(request)?.requiresVisualContinuation(for: request) ?? false) }
        if context.browserInFront && context.extensionConnected || context.appsReadable, PageCommand.parse(request)?.isClick == true { return true }
        let desktop = DesktopRequest.parse(request)
        // "Double click here", "scroll three pages", "press command shift T": in any app. Before a button with that name.
        switch desktop {
        case .findInPage, .shortcut: break
        default: if let hand = HandCommand.parse(request) { return !hand.needsCare }
        }
        switch desktop {
        case .findInPage, .shortcut: return true
        case .scroll: return context.browserInFront && context.extensionConnected
        case .click: return context.browserInFront && context.extensionConnected || context.appsReadable
        default: break
        }
        // From another app: the web, or a site by its name.
        if context.browserReachable, !context.browserInFront, PageCommand.lookUp(request) != nil || OpenRequest.visit(request) != nil { return true }
        return context.browserInFront && context.extensionConnected && PageCommand.parse(request) != nil
    }

    private static let counting: Set<String> = ["first", "second", "third", "fourth", "fifth", "last", "next", "previous", "top", "bottom"]

    /// These need plans, or several sites one after another. "All my" and "one by one" don't: a list is one script.
    private static let big = [
        "research", "compare", "comparison", "summarize all", "go through my", "go through all", "go through every", "several sites", "different sites",
        "plan a", "plan my", "figure out", "investiga", "compara"
    ]
    /// Always about how something looks, or where it is.
    private static let looks = [
        "looks like", "look like", "draw", "circle", "highlight", "point at", "point to", "screenshot", "dibuja", "what color", "what colour", "which color", "which colour"
    ]
    /// "Open the first video" is a link like any other. "What is in this video" is not.
    private static let pictures = ["image", "images", "picture", "pictures", "photo", "photos", "chart", "graph", "diagram", "color", "colour", "video", "logo", "map", "imagen"]
    private static let asksAbout: Set<String> = ["what", "what's", "whats", "is", "are", "does", "do", "who", "describe", "explain", "how", "which", "save", "read"]

    private static func needsPicture(_ line: String, first: String) -> Bool {
        if looks.contains(where: { line.contains(" " + $0 + " ") }) { return true }
        // "How do I add a picture here?" is about the buttons, and those can be shown.
        if ["how do i", "how can i", "show me how", "how to"].contains(where: { line.contains(" " + $0 + " ") }) { return false }
        return asksAbout.contains(first) && pictures.contains { line.contains(" " + $0 + " ") }
    }
}
