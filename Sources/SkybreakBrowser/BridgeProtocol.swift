// From Benson by Kenvero (MIT), see THIRD_PARTY.md. Changed for Skybreak.
import Foundation
import SkybreakPage

/// The messages between the app and the browser extension, version 1 (browser-extension/PROTOCOL.md).
public enum BrowserBridgeProtocol {
    public static let version = 1
    /// Also in the extension's `connectNative` call.
    public static let hostName = "app.skybreak.browser"
    /// The small program inside Skybreak.app/Contents/Helpers that the browser starts.
    public static let hostExecutableName = "skybreak-browser-host"
    /// Fixed by the `key` in browser-extension/extension/manifest.json.
    public static let extensionID = "gmlihccfkikioapjodbndmjflbihkeja"
    public static var origin: String { "chrome-extension://\(extensionID)/" }

    public static func isAllowedOrigin(_ origin: String) -> Bool { origin == self.origin }
}

public enum BridgeMethod: String, Sendable {
    case hello, state, snapshot, pageChange, click, type, select, scroll, hover, press
    case tabs, switchTab, closeTab, back, forward, reload, waitSettled, openTab, search, visited
    case readText, focus, navigate, inspect
    // Many tabs in one call.
    case closeTabs, openTabs, setTabs, readTabs, unsavedTabs
    // Through Chrome's debugger connection.
    case evaluate, watch, realKeys, picture, letGo
    case outline, pasteSpot, paste, copyAll
    // What is only asked for now and then.
    case guide, filePart, upload, drag, reloadTab, zoom, moveTab, media, keys, pdf
}

public enum BridgeErrorCode: String, Sendable, CaseIterable {
    case badRequest = "bad_request"
    case unknownMethod = "unknown_method"
    case noTab = "no_tab"
    case restrictedPage = "restricted_page"
    case sensitiveSite = "sensitive_site"
    case incognito
    case staleElement = "stale_element"
    case notVisible = "not_visible"
    case disabled
    case passwordField = "password_field"
    case notEditable = "not_editable"
    case notFound = "not_found"
    case unsupported
    case navigated
    case timeout
    case `internal`
    /// Something typed on the page would be lost. Nothing was done.
    case wouldLose = "would_lose"
    /// The owner clicked "Cancel" on Chrome's own bar. That is a stop.
    case canceled
    /// The page has a question of its own on the screen, "Leave site?", and answers nothing until the owner does.
    case pageAsks = "page_asks"
    // From the app itself, never from the extension.
    case notConnected = "not_connected"
    /// The connection ended while the browser still had the request.
    case lostConnection = "lost_connection"
    case invalidResponse = "invalid_response"
    case unknown
}

public struct BrowserBridgeError: Error, Sendable, Equatable {
    public let code: BridgeErrorCode
    /// For the log while testing. It can hold the page's own words, so it is never shown and never sent to a model.
    public let message: String

    public init(_ code: BridgeErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }
}

// MARK: Envelope

struct BridgeRequest: Encodable {
    let v = BrowserBridgeProtocol.version
    let id: Int
    let method: String
    let params: BridgeParams
    private enum CodingKeys: String, CodingKey { case v, id, method, params }
}

/// Just enough of any message to pass it on.
struct BridgeHeader: Decodable {
    let id: Int?
    let ok: Bool?
    let event: String?
}

struct BridgeErrorInfo: Decodable {
    let code: String
    let message: String?
}

struct BridgeResponse<Result: Decodable>: Decodable {
    let ok: Bool
    let result: Result?
    let error: BridgeErrorInfo?
}

public struct BridgeEvent<Payload: Codable>: Codable {
    public let v: Int
    public let event: String
    public let data: Payload

    public init(event: String, data: Payload) {
        v = BrowserBridgeProtocol.version
        self.event = event
        self.data = data
    }
}

/// The host's first message to the app on each connection (`event: "host"`).
public struct HostHello: Codable, Sendable, Equatable {
    public let name: String
    public let version: String
    /// `chrome-extension://<id>/`, as the browser passed it to the host.
    public let origin: String
    public let browserPID: Int32
    public let pid: Int32
}

/// Host to extension (`event: "skybreak"`): whether the app is there.
public struct AppStatus: Codable, Sendable, Equatable {
    public let connected: Bool
}

// MARK: Requests and answers

/// Every field any request takes. Those left out are not sent.
public struct BridgeParams: Encodable, Sendable {
    public struct Since: Encodable, Sendable {
        let docId: String
        let seq: Int
    }
    var app: String?
    var appVersion: String?
    var `protocol`: Int?
    var tabId: Int?
    var id: String?
    var docId: String?
    /// What the app was shown there. The page does nothing when it is something else by now.
    var name: String?
    var context: String?
    /// `press` with an `id`: only while the cursor is still there.
    var focused: Bool?
    var text: String?
    var option: String?
    var key: String?
    var dx: Double?
    var dy: Double?
    var maxElements: Int?
    var textChars: Int?
    var since: Since?
    var timeoutMs: Int?
    var quietMs: Int?
    var url: String?
    var reuseHost: Bool?
    var newWindow: Bool?
    /// `waitSettled`: don't wait for pictures and trackers.
    var early: Bool?
    var busyMs: Int?
    var tabIds: [Int]?
    var tabs: [ClosedTab]?
    var active: Bool?
    var change: String?
    var maxChars: Int?
    var code: String?
    var readOnly: Bool?
    // `watch`: see `WatchStretch`.
    var host: String?
    var memory: String?
    var sign: String?
    var allowed: [String]?
    var times: Int?
    var slow: Bool?
    var ends: [String]?
    /// A real click, because the page took no notice of the first.
    var real: Bool?
    /// 2 for a double click.
    var count: Int?
    /// "right" for the menu of a thing.
    var button: String?
    /// The owner said yes to losing what is typed.
    var leave: Bool?
    /// Where a drag goes, and what the app was shown there. For the small steps, the direction.
    var to: String?
    var toName: String?
    var toContext: String?
    // `guide`
    var number: Int?
    var waitMs: Int?
    var again: Bool?
    var off: Bool?
    // A file, in pieces.
    var file: String?
    var part: Int?
    var of: Int?
    var data: String?
    var fileName: String?
    var fileType: String?
    // `media`
    var step: String?
    var seconds: Double?

    public init() {}
}

struct HelloResult: Decodable, Sendable {
    struct ExtensionInfo: Decodable, Sendable { let version: String }
    struct BrowserInfo: Decodable, Sendable { let name: String }
    let `protocol`: Int
    let `extension`: ExtensionInfo
    let browser: BrowserInfo
}

struct WireTab: Decodable, Sendable {
    let id: Int
    let url: String
    let title: String
    let active: Bool?
    let sensitive: Bool?
    let shown: Bool?
    let windowId: Int?
    let index: Int?
    let groupId: Int?
    let idleMs: Double?
    let pinned: Bool?
    let audible: Bool?
    let muted: Bool?
    let asleep: Bool?

    var tab: PageTab {
        PageTab(id: id, title: title, url: url, active: active ?? false, shown: shown, windowId: windowId, index: index, groupId: groupId,
                idleMs: idleMs, pinned: pinned, audible: audible, muted: muted, asleep: asleep, sensitive: sensitive)
    }
}

struct WireTabs: Decodable, Sendable {
    let tabs: [WireTab]
    let privateTabs: Int?
}

struct WireTabIDs: Decodable, Sendable {
    let tabIds: [Int]
    let unchecked: [Int]?
}
struct WireTabTexts: Decodable, Sendable { let pages: [TabText] }
struct WireVisited: Decodable, Sendable { let url: String? }
struct WireOutline: Decodable, Sendable { let text: String }
/// Nothing in it matters.
struct WireNothing: Decodable, Sendable {}
struct WireScript: Decodable, Sendable {
    let changes: Bool?
    let value: String?
    let error: String?
    /// It ran, and the page left before it could answer.
    let left: Bool?
}

struct WireState: Decodable, Sendable {
    struct Window: Decodable, Sendable { let focused: Bool }
    let tab: WireTab
    let window: Window
}

struct WirePage: Decodable, Sendable {
    let tab: WireTab
    let docId: String
    let url: String
    let title: String
    let elements: [PageElement]
    let opaqueFrames: [[Double]]?
    /// Where password and card fields are, in the page's own pixels.
    let secureRects: [[Double]]?
    /// Most of what is in view is painted.
    let drawn: Bool?
    /// Something in view says that it is still loading.
    let busy: Bool?
    let text: String?
    let seq: Int?
    /// Only what changed since the read named in `since`.
    let delta: Bool?
    let removed: [String]?
    let viewport: PageViewport?
    let zoom: Double?
    /// What the site says it offers to agents. Its own words.
    let webmcpTools: [WireOffer]?
    /// Who is signed in there, when the page says it.
    let account: String?

    /// Where the page is on the screen, with the zoom that comes beside it.
    var place: PageViewport? {
        var place = viewport
        if let zoom { place?.zoom = zoom }
        return place
    }
}

struct WireOffer: Decodable, Sendable {
    let name: String?
    let description: String?
}

struct WirePicture: Decodable, Sendable {
    let tabId: Int
    let docId: String
    let image: String
    let width: Int
    let height: Int
    let viewWidth: Double
    let viewHeight: Double
}

struct WireGuide: Decodable, Sendable {
    let state: String
    let leaving: Bool?
}

struct WirePDF: Decodable, Sendable {
    let data: String
    let title: String
}

struct ActionResult: Decodable, Sendable {
    let mutated: Bool?
    let moved: Bool?
    let submitted: Bool?
    let typed: Bool?
    let openedTabId: Int?
    let tabId: Int?
    /// The page is on its way out, so the next look has to wait for the new one.
    let leaving: Bool?
    let length: Int?
    /// The field takes no more than what is in it now.
    let cut: Bool?
    let selected: String?
    let navigated: Bool?
}
