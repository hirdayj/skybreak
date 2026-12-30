import Foundation
import SkybreakPage

/// The page lane's browser, through the extension.
public actor ExtensionPageBrowser: PageBrowser {
    public static let mostElements = 200

    private let connection: BrowserConnection
    private var last: (page: PageSnapshot, textChars: Int)?
    private var secret: [[Double]] = []

    init(_ connection: BrowserConnection) { self.connection = connection }

    /// The page as it was read last, without asking the browser again.
    public var newest: PageSnapshot? { last?.page }

    /// The front tab's address, to choose the lane before anything is read.
    public func address() async -> String { await front().address }

    /// The front tab of the window that was used last. `isInFront`: no other window has the keyboard, as far as the browser knows.
    public func front() async -> (address: String, title: String, isInFront: Bool) {
        guard let now = try? await connection.request(.state, BridgeParams(), as: WireState.self, timeout: 0.4) else { return ("", "", true) }
        return (now.tab.url, now.tab.title, now.window.focused)
    }

    /// For a picture of the screen: the address, what may not be seen in it and where the page itself is. In points on the screen.
    /// Nil when the browser doesn't answer in time. Then the picture is still checked through Accessibility.
    public func privacy() async -> (address: String, secret: [[Double]], page: [Double]?)? {
        let address = await address()
        // A page that may not be read has its address, and that stops the picture.
        guard let page = try? await read(textChars: 0) else { return address.isEmpty ? nil : (address, [], nil) }
        let place = page.viewport
        return (page.url, secret.compactMap { place?.onScreen($0) }, place?.isPlain == true ? place?.onScreen() : nil)
    }

    public func read(textChars: Int) async throws -> PageSnapshot { try await read(textChars: textChars, tab: nil) }
    public func read(tab: Int, textChars: Int) async throws -> PageSnapshot { try await read(textChars: textChars, tab: tab) }

    public func pageChanged(since page: PageSnapshot, waitMs: Int) async -> Bool? {
        guard page.tabID >= 0, page.seq > 0 else { return nil }
        struct Signal: Decodable, Sendable { let changed: Bool }
        var params = onTab(page)
        params.docId = page.docID
        params.since = .init(docId: page.docID, seq: page.seq)
        params.waitMs = max(0, min(500, waitMs))
        let reply = try? await connection.request(.pageChange, params, as: Signal.self, timeout: 1.1)
        return reply?.changed
    }

    private func read(textChars: Int, tab: Int?) async throws -> PageSnapshot {
        var params = BridgeParams()
        params.tabId = tab
        params.maxElements = Self.mostElements
        params.textChars = textChars
        if let last, last.textChars == textChars, tab == nil || tab == last.page.tabID { params.since = .init(docId: last.page.docID, seq: last.page.seq) }
        let start = DispatchTime.now().uptimeNanoseconds
        let wire: WirePage
        do {
            wire = try await connection.request(.snapshot, params, as: WirePage.self, timeout: 4)
        } catch let error as BrowserBridgeError {
            throw Self.reading(error)
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        var page: PageSnapshot
        if wire.delta == true {
            guard let last, last.page.docID == wire.docId else { throw PageBrowserError.stale }
            page = last.page.updated(seq: wire.seq ?? 0, url: wire.url, title: wire.title, changed: wire.elements, removed: wire.removed ?? [],
                                     text: wire.text, hiddenFrames: wire.opaqueFrames?.count ?? 0, drawn: wire.drawn ?? false, readMs: ms, viewport: wire.place)
        } else {
            page = PageSnapshot(tabID: wire.tab.id, docID: wire.docId, seq: wire.seq ?? 0, url: wire.url, title: wire.title,
                                elements: wire.elements, text: wire.text ?? "", hiddenFrames: wire.opaqueFrames?.count ?? 0, drawn: wire.drawn ?? false, readMs: ms, viewport: wire.place)
        }
        page.busy = wire.busy ?? false
        page.account = wire.account
        secret = wire.secureRects ?? []
        page.offers = (wire.webmcpTools ?? []).prefix(20).compactMap { offer in
            guard let name = offer.name, !name.isEmpty else { return nil }
            return SiteOffer(name: name, about: offer.description ?? "")
        }
        last = (page, textChars)
        return page
    }

    /// All of them. `TabList.open` leaves out bank and password tabs: not even their names go to a model.
    public func tabList() async throws -> TabList {
        let wire = try await tabCall(.tabs, BridgeParams(), as: WireTabs.self, timeout: 1.5)
        return TabList(wire.tabs.map(\.tab), privateTabs: wire.privateTabs ?? 0)
    }

    /// Where the owner usually goes for this name, as the address bar would fill it in. Nil when they hardly ever do, and from an older extension.
    /// It never takes longer than `atMost` seconds: opening something mustn't wait for it.
    public func usualPlace(of name: String, atMost: Double) async -> String? {
        var params = BridgeParams()
        params.name = name
        guard let found = try? await tabCall(.visited, params, as: WireVisited.self, timeout: atMost).url, let url = URL(string: found), ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return found
    }

    public func closeTabs(_ ids: [Int]) async throws -> ClosedTabs {
        var params = BridgeParams()
        params.tabIds = ids
        return try await tabCall(.closeTabs, params, as: ClosedTabs.self, acts: true)
    }

    public func closeTabsLosing(_ ids: [Int]) async throws -> ClosedTabs {
        var params = BridgeParams()
        params.tabIds = ids
        params.leave = true
        return try await tabCall(.closeTabs, params, as: ClosedTabs.self, acts: true)
    }

    // MARK: What is only asked for now and then

    /// Only the page, never the rest of the screen. Password and card fields are black in it, and so are other sites' frames
    /// that take text. Chrome shows its bar while this goes on, because it goes through the debugger connection.
    public func picture(tab: Int?) async throws -> TabPicture {
        var params = BridgeParams()
        params.tabId = tab
        do {
            let wire = try await connection.request(.picture, params, as: WirePicture.self, timeout: 8)
            guard let jpeg = Data(base64Encoded: wire.image), !jpeg.isEmpty else { throw PageBrowserError.unavailable }
            return TabPicture(jpeg: jpeg, width: wire.width, height: wire.height, viewWidth: wire.viewWidth, viewHeight: wire.viewHeight, tabID: wire.tabId, docID: wire.docId)
        } catch let error as BrowserBridgeError {
            throw Self.reading(error)
        }
    }

    public func guide(_ id: String?, text: String, number: Int, on page: PageSnapshot) async throws -> GuideState {
        var params = onTab(page)
        if let id {
            params.point(at: id, on: page)
            params.text = text
            params.number = number
        } else { params.again = true }
        params.waitMs = 500
        do {
            let now = params
            let wire = try await stoppable { [connection] in try await connection.request(.guide, now, as: WireGuide.self, timeout: 5) }
            switch wire.state {
            case "waiting": return .waiting
            case "clicked": return .clicked(leaving: wire.leaving ?? false)
            default: return .off
            }
        } catch let error as BrowserBridgeError {
            // Nothing was done, so nothing is unsure.
            throw error.code == .navigated ? PageBrowserError.stale : Self.acting(error)
        }
    }

    public func guideOff(on page: PageSnapshot) async {
        var params = onTab(page)
        params.off = true
        _ = try? await connection.request(.guide, params, as: WireGuide.self, timeout: 2)
    }

    public func upload(_ file: UploadFile, into id: String, on page: PageSnapshot) async throws -> PageEffect {
        let name = UUID().uuidString.lowercased(), pieces = file.pieces
        do {
            for (index, piece) in pieces.enumerated() {
                try Task.checkCancellation()
                var params = BridgeParams()
                params.file = name
                params.part = index
                params.of = pieces.count
                params.data = piece
                _ = try await connection.request(.filePart, params, as: WireNothing.self, timeout: 5)
            }
            try Task.checkCancellation()
        } catch let error as BrowserBridgeError {
            // Not in the page yet.
            throw Self.reading(error)
        }
        var params = onTab(page)
        params.point(at: id, on: page)
        params.file = name
        params.fileName = file.name
        params.fileType = file.type
        do {
            let result = try await connection.request(.upload, params, as: ActionResult.self, timeout: 10)
            return PageEffect(changed: result.mutated, newPage: result.leaving == true)
        } catch let error as BrowserBridgeError {
            if error.code == .unsupported { throw PageBrowserError.refused("nothing there takes a file. Click the button that adds one first, or choose another place") }
            throw Self.acting(error)
        }
    }

    private func savePDF(_ params: BridgeParams) async throws -> PageEffect {
        let wire: WirePDF
        do { wire = try await connection.request(.pdf, params, as: WirePDF.self, timeout: 28) } catch let error as BrowserBridgeError {
            if error.code == .passwordField { throw PageBrowserError.refused("a page isn't saved while a password or card number is filled in") }
            if error.code == .unsupported { throw PageBrowserError.refused("the browser couldn't make a PDF of this page") }
            throw Self.reading(error)
        }
        guard let data = Data(base64Encoded: wire.data), let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            throw PageBrowserError.refused("the browser gave no PDF")
        }
        do { _ = try SavedPage.write(data, title: wire.title, to: folder) } catch let error as PageBrowserError { throw error } catch {
            throw PageBrowserError.refused("the PDF couldn't be saved in Downloads")
        }
        return PageEffect(changed: true)
    }

    private func small(_ step: SmallStep, _ given: BridgeParams) async throws -> PageEffect {
        var params = given
        switch step {
        case .reload:
            _ = try await ask(.reloadTab, params)
            return PageEffect(changed: true, newPage: true)
        case .zoom(let zoom):
            params.to = zoom.word
            return PageEffect(changed: try await ask(.zoom, params).mutated)
        case .moveTab(let place):
            params.to = place.rawValue
            return PageEffect(changed: try await ask(.moveTab, params).mutated)
        case .play, .pause:
            params.step = step == .play ? "play" : "pause"
            return PageEffect(changed: try await ask(.media, params).mutated)
        case .skip(let seconds):
            params.step = "skip"
            params.seconds = seconds
            return PageEffect(changed: try await ask(.media, params).mutated)
        case .keys(let keys):
            params.key = keys.keys
            _ = try await ask(.keys, params)
            return PageEffect()
        case .savePDF: return try await savePDF(params)
        }
    }

    public func openTabs(_ tabs: [ClosedTab], front: Bool) async throws -> [Int] {
        var params = BridgeParams()
        params.tabId = tabs.first?.beside
        params.tabs = tabs
        params.active = front
        return try await tabCall(.openTabs, params, as: WireTabIDs.self, acts: true).tabIds
    }

    /// A tab or a window of its own, also when that site is open already: the owner asked for a new one.
    public func openFresh(_ url: String, window: Bool) async throws {
        var params = BridgeParams()
        params.url = url
        params.newWindow = window ? true : nil
        do { _ = try await ask(.openTab, params) } catch let error as BrowserBridgeError { throw Self.acting(error) }
    }

    public func changeTabs(_ ids: [Int], _ change: TabChange) async throws -> [Int] {
        var params = BridgeParams()
        params.tabIds = ids
        params.change = change.rawValue
        return try await tabCall(.setTabs, params, as: WireTabIDs.self, acts: true).tabIds
    }

    public func readTabs(_ ids: [Int], maxChars: Int) async throws -> [TabText] {
        var params = BridgeParams()
        params.tabIds = ids
        params.maxChars = maxChars
        return try await tabCall(.readTabs, params, as: WireTabTexts.self).pages
    }

    public func unsavedTabs(_ ids: [Int]) async throws -> TypedText {
        var params = BridgeParams()
        params.tabIds = ids
        params.timeoutMs = 300
        let answer = try await tabCall(.unsavedTabs, params, as: WireTabIDs.self, timeout: 1)
        return TypedText(tabs: answer.tabIds, unchecked: answer.unchecked ?? [])
    }

    public func realClick(_ id: String, on page: PageSnapshot) async throws -> PageEffect {
        var params = BridgeParams()
        if page.tabID >= 0 { params.tabId = page.tabID }
        params.point(at: id, on: page)
        params.real = true
        do {
            return Self.effect(try await ask(.click, params))
        } catch let error as BrowserBridgeError {
            if error.code == .navigated { return PageEffect(changed: true, newPage: true) }
            throw Self.acting(error)
        }
    }

    private static func effect(_ result: ActionResult) -> PageEffect {
        PageEffect(changed: result.openedTabId != nil ? true : result.mutated, newPage: result.openedTabId != nil || result.leaving == true, tab: result.openedTabId)
    }

    public func evaluate(_ code: String, on page: PageSnapshot, readOnly: Bool) async throws -> PageScript {
        var params = BridgeParams()
        if page.tabID >= 0 { params.tabId = page.tabID }
        if !page.docID.isEmpty { params.docId = page.docID }
        params.code = code
        params.readOnly = readOnly
        params.timeoutMs = 3_000
        do {
            let answer = try await stoppable { [connection, params] in try await connection.request(.evaluate, params, as: WireScript.self, timeout: readOnly ? 5 : 30) }
            return PageScript(changes: answer.changes ?? false, value: answer.value, error: answer.error, left: answer.left ?? false)
        } catch let error as BrowserBridgeError {
            if error.code == .passwordField { throw PageBrowserError.refused("scripts never touch passwords, sign-ins or saved data, and don't run while a password or card number is filled in") }
            throw readOnly ? Self.reading(error) : Self.acting(error)
        }
    }

    /// Ends what is still going on in the page when the task is stopped. The browser then answers right away.
    private func stoppable<Result: Sendable>(_ work: @Sendable () async throws -> Result) async throws -> Result {
        try await withTaskCancellationHandler { try await work() } onCancel: { [connection] in
            Task { _ = try? await connection.request(.letGo, BridgeParams(), as: WireNothing.self, timeout: 2) }
        }
    }

    public func watch(_ stretch: WatchStretch, on page: PageSnapshot) async throws -> WatchAnswer {
        var params = BridgeParams()
        if page.tabID >= 0 { params.tabId = page.tabID }
        params.code = stretch.code
        params.host = stretch.host
        params.memory = stretch.memory
        params.sign = stretch.sign
        params.allowed = stretch.allowed
        params.times = stretch.times
        params.timeoutMs = stretch.forMs
        params.slow = stretch.slow
        do {
            return try await stoppable { [connection, params] in try await connection.request(.watch, params, as: WatchAnswer.self, timeout: Double(stretch.forMs) / 1_000 + 4.5) }
        } catch let error as BrowserBridgeError {
            if error.code == .passwordField { throw PageBrowserError.refused("scripts never touch passwords, sign-ins or saved data, and don't run while a password or card number is filled in") }
            if error.code == .unsupported { throw PageBrowserError.refused("the browser didn't let Skybreak connect to this tab") }
            throw Self.acting(error)
        }
    }

    public func outline(tab: Int?, maxChars: Int) async throws -> String {
        var params = BridgeParams()
        params.tabId = tab
        params.maxChars = maxChars
        return try await tabCall(.outline, params, as: WireOutline.self, timeout: 3).text
    }

    private func onTab(_ page: PageSnapshot) -> BridgeParams {
        var params = BridgeParams()
        if page.tabID >= 0 { params.tabId = page.tabID }
        return params
    }

    private func clip<Result: Decodable & Sendable>(_ method: BridgeMethod, _ params: BridgeParams, as type: Result.Type, timeout: Double) async throws -> Result {
        do {
            return try await stoppable { [connection] in try await connection.request(method, params, as: type, timeout: timeout) }
        } catch let error as BrowserBridgeError {
            switch error.code {
            case .passwordField: throw PageBrowserError.refused("nothing is pasted or copied while a password or card number is filled in")
            case .notEditable: throw PageBrowserError.refused("there is no big field or editor on this page to paste into. Click the place where it should go first")
            case .unsupported: throw PageBrowserError.refused("the browser didn't let Skybreak connect to this tab")
            default: throw method == .pasteSpot ? Self.reading(error) : Self.acting(error)
            }
        }
    }
    public func pasteSpot(on page: PageSnapshot) async throws -> PasteSpot {
        var params = onTab(page)
        params.docId = page.docID
        return try await clip(.pasteSpot, params, as: PasteSpot.self, timeout: 5)
    }
    public func paste(ends: [String], on page: PageSnapshot) async throws -> Pasted {
        var params = onTab(page)
        params.docId = page.docID
        params.ends = ends
        return try await clip(.paste, params, as: Pasted.self, timeout: 24)
    }
    public func copyAll(on page: PageSnapshot) async throws { _ = try await clip(.copyAll, onTab(page), as: WireNothing.self, timeout: 5) }

    /// `acts`: it changes something, so no clear answer means that it may have happened.
    private func tabCall<Result: Decodable & Sendable>(
        _ method: BridgeMethod, _ params: BridgeParams, as type: Result.Type, acts: Bool = false, timeout: Double = 5
    ) async throws -> Result {
        do {
            return try await connection.request(method, params, as: type, timeout: timeout)
        } catch let error as BrowserBridgeError {
            throw acts ? Self.acting(error) : Self.reading(error)
        }
    }

    public func perform(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect { try await perform(action, on: page, leave: nil) }
    public func performLosing(_ action: PageAction, on page: PageSnapshot) async throws -> PageEffect { try await perform(action, on: page, leave: true) }

    /// `leave`: the owner said yes to losing what is typed on the page.
    private func perform(_ action: PageAction, on page: PageSnapshot, leave: Bool?) async throws -> PageEffect {
        var params = BridgeParams()
        params.leave = leave
        if page.tabID >= 0 { params.tabId = page.tabID }
        if let id = action.elementID {
            params.point(at: id, on: page)
        }
        do {
            switch action {
            case .click:
                return Self.effect(try await ask(.click, params))
            case .doubleClick:
                params.count = 2
                return Self.effect(try await ask(.click, params))
            case .rightClick:
                params.button = "right"
                return Self.effect(try await ask(.click, params))
            case .drag(_, let onto):
                params.to = onto
                params.toName = page.element(onto)?.name
                params.toContext = page.element(onto)?.context
                return Self.effect(try await ask(.drag, params))
            case .small(let step):
                return try await small(step, params)
            case .type(_, let text):
                params.text = text
                let result = try await ask(.type, params)
                if !text.isEmpty, result.length == 0 { throw PageBrowserError.refused("the field stayed empty") }
                if result.cut == true, let length = result.length { throw PageBrowserError.refused("it takes only \(length) letters, and the first \(length) are in it now") }
                return PageEffect(changed: true, newPage: result.leaving == true)
            case .select(_, let option):
                params.option = option
                return PageEffect(changed: true, newPage: try await ask(.select, params).leaving == true)
            case .hover:
                return PageEffect(changed: try await ask(.hover, params).mutated)
            case .scroll(let dx, let dy):
                params.dx = dx
                params.dy = dy
                return PageEffect(changed: try await ask(.scroll, params).moved)
            case .press(let key):
                params.key = key.lowercased()
                // Enter and Space do what is under the cursor, so it must still be where it was seen.
                if key == "Enter" || key == "Space", let focus = page.elements.first(where: { $0.focused == true }) {
                    params.point(at: focus.id, on: page)
                    params.focused = true
                }
                let result = try await ask(.press, params)
                return PageEffect(changed: result.submitted == true || result.typed == true ? true : result.mutated, newPage: result.submitted == true || result.leaving == true)
            case .open(let url):
                // In a tab of its own, so the page the owner was on stays. The site's own tab comes forward when it is open.
                // The owner may be in another window by now. It comes where the job is.
                params = BridgeParams()
                if page.tabID >= 0 { params.tabId = page.tabID }
                params.url = url
                params.reuseHost = (URL(string: url)?.path.count ?? 0) <= 1 && URL(string: url)?.query == nil
                return PageEffect(changed: true, newPage: true, tab: try await ask(.openTab, params).tabId)
            case .search(let text):
                params = BridgeParams()
                if page.tabID >= 0 { params.tabId = page.tabID }
                params.text = text
                return PageEffect(changed: true, newPage: true, tab: try await ask(.search, params).tabId)
            case .back, .forward:
                return PageEffect(changed: try await ask(action == .back ? .back : .forward, params).mutated, newPage: true)
            case .switchTab(let id), .closeTab(let id):
                params = BridgeParams()
                params.tabId = id
                if case .switchTab = action {
                    _ = try await ask(.switchTab, params)
                    // The tab is in front in its window now. The browser may still be behind another app, and then nobody sees it.
                    connection.comesForward()
                } else { _ = try await ask(.closeTab, params) }
                return PageEffect(changed: true, newPage: true)
            // BrowserHands uses the calls above for these.
            case .closeTabs, .openTabs, .changeTabs, .reopenTabs, .upload, .show, .inApp, .run, .say, .done, .tooHard, .notForMe:
                return PageEffect()
            }
        } catch let error as BrowserBridgeError {
            if error.code == .navigated {
                switch action {
                // The page left while it was answering: that is what the click or Enter did.
                case .click, .doubleClick, .drag, .press, .select, .small(.keys): return PageEffect(changed: true, newPage: true)
                default: throw PageBrowserError.stale
                }
            }
            throw Self.acting(error)
        }
    }

    public func settle() async { await settle(nil, timeoutMs: 4_000) }
    public func settle(tab: Int) async { await settle(tab, timeoutMs: 4_000) }

    private func settle(_ tab: Int?, timeoutMs: Int) async {
        var params = BridgeParams()
        params.tabId = tab
        params.timeoutMs = timeoutMs
        params.quietMs = 100
        // A page that never stops moving is ready anyway.
        params.busyMs = 600
        params.early = true
        _ = try? await connection.request(.waitSettled, params, as: ActionResult.self, timeout: Double(timeoutMs) / 1_000 + 0.5)
    }

    private func ask(_ method: BridgeMethod, _ params: BridgeParams) async throws -> ActionResult {
        try await connection.request(method, params, as: ActionResult.self, timeout: 5.5)
    }

    static func reading(_ error: BrowserBridgeError) -> PageBrowserError {
        switch error.code {
        case .sensitiveSite: return .sensitiveSite
        case .staleElement: return .stale
        case .pageAsks: return .pageAsks
        default: return .unavailable
        }
    }

    /// Fixed words, never the page's own: these go to the model and on screen.
    static func acting(_ error: BrowserBridgeError) -> PageBrowserError {
        switch error.code {
        case .staleElement, .navigated: return .stale
        case .sensitiveSite: return .sensitiveSite
        case .wouldLose: return .wouldLose
        case .pageAsks: return .pageAsks
        case .restrictedPage, .incognito, .noTab, .notConnected, .unknownMethod, .canceled: return .unavailable
        case .notVisible: return .refused("something is in front of it")
        case .disabled: return .refused("it is turned off")
        case .passwordField: return .refused("I never use password or card fields")
        case .notEditable: return .refused("it does not take text")
        case .notFound: return .refused("there is nothing like that here")
        case .unsupported: return .refused("a page step can't do that one")
        case .badRequest: return .refused("the browser did not understand that step")
        case .timeout, .internal, .lostConnection, .invalidResponse, .unknown: return .unsure
        }
    }
}

extension BridgeParams {
    /// This control, as the app was shown it.
    mutating func point(at id: String, on page: PageSnapshot) {
        self.id = id
        docId = page.docID
        name = page.element(id)?.name
        context = page.element(id)?.context
    }
}
