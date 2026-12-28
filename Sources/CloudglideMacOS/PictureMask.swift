import AppKit
import ApplicationServices
import CloudglideCore

/// What a picture of the screen may not show: password apps and the Mac's password windows, bank pages in a browser, and
/// password fields. They are painted black before anything else sees the picture. A bank page in front stops the picture.
/// Worked out from Freefall (`PasswordManagers.swift` and `SecureFieldMask.swift`, MIT).
public final class PictureMask: @unchecked Sendable {
    public static let shared = PictureMask()

    public struct Found: Sendable, Equatable {
        /// In points, from the top left of the main screen.
        public var hide: [CGRect] = []
        public var stop: SensitiveCaptureReason?
    }

    /// What the browser extension knows about the page in front. It sees more than Accessibility does.
    public struct Page: Sendable {
        public var address: String
        public var secret: [CGRect]
        /// Where the page is on the screen, when nothing but that page is wanted. The rest of the screen stays black.
        public var only: CGRect?
        public init(address: String, secret: [CGRect] = [], only: CGRect? = nil) { self.address = address; self.secret = secret; self.only = only }
    }

    private let lock = NSLock()
    private var addresses: [CGWindowID: (title: String, address: String?, at: Double)] = [:]
    private var fields: (pid: pid_t, window: CGRect, at: Double, places: [CGRect])?
    private var browsers: (at: Double, paths: Set<URL>)?

    struct Window { let id: CGWindowID, pid: pid_t, app: String, title: String, place: CGRect, layer: Int, solid: Bool }

    /// `most`: how old a look at the fields may be, in ms.
    func look(front: pid_t, page: Page? = nil, most: Double = 400) -> Found {
        var out = Found(hide: page?.secret ?? [])
        if let page, PrivateSites.isPrivate(address: page.address) { out.stop = .privatePage; return out }
        var above: [CGRect] = [], isFirst = true
        for window in Self.windows() {
            let app = NSRunningApplication(processIdentifier: window.pid), id = app?.bundleIdentifier ?? ""
            if PrivateSites.isVault(bundleID: id, app: window.app, window: window.title) {
                out.hide += Self.visible(window.place, above: above)
            } else if window.layer == 0, window.place.width > 200, let app, isBrowser(app) {
                let inFront = window.pid == front && isFirst
                if let address = address(of: window, fresh: inFront), PrivateSites.isPrivate(address: address) {
                    if inFront { out.stop = .privatePage; return out }
                    out.hide += Self.visible(window.place, above: above)
                }
            }
            if window.layer == 0, window.pid == front { isFirst = false }
            if window.layer == 0, window.solid { above.append(window.place) }
        }
        out.hide += secretFields(front, most: most)
        if let only = page?.only { out.hide += Self.around(only, front: front, windows: Self.windows()) }
        return out
    }

    /// Everything but the page, and what its own browser has open on top of it, such as a menu or a question.
    static func around(_ page: CGRect, front: pid_t, windows: [Window]) -> [CGRect] {
        let middle = CGPoint(x: page.midX, y: page.midY)
        let end = windows.firstIndex { $0.pid == front && $0.layer == 0 && $0.place.contains(middle) && $0.place.width >= page.width - 4 } ?? 0
        let onTop = windows[..<end]
        let everything = CGRect(x: -30_000, y: -30_000, width: 60_000, height: 60_000)
        return visible(everything, above: [page] + onTop.filter { $0.pid == front }.map(\.place)) + onTop.filter { $0.pid != front && $0.layer == 0 }.map(\.place)
    }

    // MARK: Windows

    /// Front to back. Skybreak's own are never in a picture, so they cover nothing.
    static func windows() -> [Window] {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != me,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let place = CGRect(dictionaryRepresentation: bounds as CFDictionary), place.width > 0, place.height > 0 else { return nil }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard alpha > 0.01 else { return nil }
            return Window(
                id: (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0, pid: pid, app: info[kCGWindowOwnerName as String] as? String ?? "",
                title: info[kCGWindowName as String] as? String ?? "", place: place, layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0, solid: alpha >= 1)
        }
    }

    /// The parts of `rect` that nothing covers.
    static func visible(_ rect: CGRect, above: [CGRect]) -> [CGRect] {
        var left = [rect]
        for cover in above {
            left = left.flatMap { part -> [CGRect] in
                let cut = part.intersection(cover)
                guard !cut.isNull, cut.width > 0, cut.height > 0 else { return [part] }
                return [
                    CGRect(x: part.minX, y: part.minY, width: part.width, height: cut.minY - part.minY),
                    CGRect(x: part.minX, y: cut.maxY, width: part.width, height: part.maxY - cut.maxY),
                    CGRect(x: part.minX, y: cut.minY, width: cut.minX - part.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: part.maxX - cut.maxX, height: cut.height),
                ].filter { $0.width > 0.5 && $0.height > 0.5 }
            }
            // Many small windows on top: the whole of it is simpler, and safe.
            if left.count > 40 { return [rect] }
        }
        return left
    }

    // MARK: Browsers

    /// Every app that says it opens web pages.
    private func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let path = app.bundleURL?.standardizedFileURL else { return false }
        let now = MonotonicClock.nowMs()
        let known = lock.withLock { browsers.flatMap { now - $0.at < 60_000 ? $0.paths : nil } }
        if let known { return known.contains(path) }
        let paths = Set((URL(string: "https://example.com").map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? []).map(\.standardizedFileURL))
        lock.withLock { browsers = (now, paths) }
        return paths.contains(path)
    }

    private func address(of window: Window, fresh: Bool) -> String? {
        let now = MonotonicClock.nowMs()
        if let known = lock.withLock({ addresses[window.id] }), known.title == window.title, now - known.at < (fresh ? 250 : 4_000) { return known.address }
        let found = Self.readAddress(window)
        lock.withLock {
            if addresses.count > 60 { addresses = [:] }
            addresses[window.id] = (window.title, found, now)
        }
        return found
    }

    /// The page's own address, else what the address field shows.
    static func readAddress(_ window: Window) -> String? {
        let end = MonotonicClock.nowMs() + 150
        let app = AppThing.app(window.pid)
        let its = app.things(kAXWindowsAttribute).first { thing in
            guard let place = thing.limit(AppReader.oneMs).place else { return false }
            return abs(place.minX - window.place.minX) < 3 && abs(place.minY - window.place.minY) < 3 && abs(place.width - window.place.width) < 3
        }
        guard let its else { return nil }
        let document = its.text(kAXDocumentAttribute)
        if document.hasPrefix("http") { return document }
        var queue = [its], seen = 0, shown: String?
        while !queue.isEmpty, seen < 220, MonotonicClock.nowMs() < end {
            let thing = queue.removeFirst().limit(AppReader.oneMs)
            seen += 1
            switch thing.role {
            case "AXWebArea":
                if let url = thing.value(kAXURLAttribute) { return (url as? URL)?.absoluteString ?? url as? String }
            case "AXTextField", "AXComboBox", "AXSearchField":
                if shown == nil, thing.subrole != kAXSecureTextFieldSubrole { shown = PrivateSites.host(in: thing.text(kAXValueAttribute)) }
            case "AXStaticText", "AXButton", "AXImage", "AXMenuButton", "AXPopUpButton": break
            default: queue += thing.children
            }
        }
        return shown
    }

    // MARK: Password fields

    private func secretFields(_ pid: pid_t, most: Double) -> [CGRect] {
        guard pid > 0, AXIsProcessTrusted() else { return [] }
        let window = AppThing.app(pid).thing(kAXFocusedWindowAttribute)?.place ?? .zero, now = MonotonicClock.nowMs()
        if let known = lock.withLock({ fields }), known.pid == pid, known.window == window, now - known.at < most { return known.places }
        let found = Self.scan(pid)
        lock.withLock { fields = (pid, window, MonotonicClock.nowMs(), found) }
        return found
    }

    /// Up to 1500 things or 0.3 s. A field further down than that, or one an app doesn't tell about, is not found.
    static func scan(_ pid: pid_t) -> [CGRect] {
        let end = MonotonicClock.nowMs() + AppReader.allMs
        var queue = AppThing.app(pid).things(kAXWindowsAttribute), seen = 0, out: [CGRect] = []
        while !queue.isEmpty, seen < 1_500, MonotonicClock.nowMs() < end {
            let thing = queue.removeFirst().limit(AppReader.oneMs)
            seen += 1
            guard let all = thing.values([kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute]) else { continue }
            if all[1] as? String == kAXSecureTextFieldSubrole || all[0] as? String == kAXSecureTextFieldSubrole {
                if let place = AppThing.place(all[2], all[3]), place.width > 0 { out.append(place.insetBy(dx: -2, dy: -2)) }
                continue
            }
            queue += ((all[4] as? [AXUIElement]) ?? []).map(AppThing.init)
        }
        return out
    }

    // MARK: Painting

    /// Black where nothing may be seen. The same picture when there is nothing to hide, so it costs nothing then.
    static func paint(_ image: CGImage, hide: [CGRect], display: Rect2D) -> CGImage? {
        let screen = CGRect(x: display.x, y: display.y, width: display.width, height: display.height)
        let places = hide.map { $0.intersection(screen) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        guard !places.isEmpty else { return image }
        guard screen.width > 0, screen.height > 0, let canvas = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let across = CGFloat(image.width) / screen.width, down = CGFloat(image.height) / screen.height
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        canvas.setFillColor(CGColor(gray: 0, alpha: 1))
        for place in places {
            // The canvas counts from the bottom.
            canvas.fill(CGRect(x: (place.minX - screen.minX) * across, y: CGFloat(image.height) - (place.maxY - screen.minY) * down, width: place.width * across, height: place.height * down).integral)
        }
        return canvas.makeImage()
    }
}
