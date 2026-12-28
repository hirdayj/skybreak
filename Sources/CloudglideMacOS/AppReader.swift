import AppKit
import ApplicationServices
import CloudglideCore

/// One thing in an app, through Accessibility. Everything here has a time limit, so an app that hangs never holds Skybreak up.
/// Worked out from Freefall (`FreefallClient/AX.swift` and `FreefallCore/ElementContext.swift`, MIT).
struct AppThing: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }

    enum Answer { case value(CFTypeRef), nothing, failed }

    func ask(_ name: String) -> Answer {
        var out: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &out) {
        case .success: return out.map(Answer.value) ?? .nothing
        case .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported, .notImplemented: return .nothing
        default: return .failed
        }
    }
    func value(_ name: String) -> CFTypeRef? { if case .value(let value) = ask(name) { value } else { nil } }
    func text(_ name: String) -> String { ((value(name) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func thing(_ name: String) -> AppThing? { value(name).flatMap(Self.thing) }
    func things(_ name: String) -> [AppThing] { ((value(name) as? [AXUIElement]) ?? []).map(AppThing.init) }
    static func thing(_ value: CFTypeRef) -> AppThing? { CFGetTypeID(value) == AXUIElementGetTypeID() ? AppThing(value as! AXUIElement) : nil }

    /// Several at once, in one message to the app.
    func values(_ names: [String]) -> [CFTypeRef?]? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &out) == .success, let all = out as? [CFTypeRef], all.count == names.count else { return nil }
        return all.map { value in
            // An error comes back in the place of the value.
            CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError || value is NSNull ? nil : value
        }
    }

    var role: String { text(kAXRoleAttribute) }
    var subrole: String { text(kAXSubroleAttribute) }
    var parent: AppThing? { thing(kAXParentAttribute) }
    var children: [AppThing] { things(kAXChildrenAttribute) }
    var window: AppThing? { role == kAXWindowRole ? self : thing(kAXWindowAttribute) }
    var pid: pid_t { var out: pid_t = 0; return AXUIElementGetPid(element, &out) == .success ? out : 0 }

    /// In points, from the top left of the main screen.
    var place: CGRect? { Self.place(value(kAXPositionAttribute), value(kAXSizeAttribute)) }
    static func place(_ position: CFTypeRef?, _ size: CFTypeRef?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, area = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &area),
              point.x.isFinite, point.y.isFinite, area.width.isFinite, area.height.isFinite else { return nil }
        return CGRect(origin: point, size: area)
    }

    func limit(_ ms: Double) -> AppThing { AXUIElementSetMessagingTimeout(element, Float(ms / 1_000)); return self }

    static func app(_ pid: pid_t) -> AppThing { AppThing(AXUIElementCreateApplication(pid)).limit(AppReader.oneMs) }

    /// What people call it: its title, its description, the label next to it, or its hint.
    var name: String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] { let found = text(attribute); if !found.isEmpty { return found } }
        if let label = thing(kAXTitleUIElementAttribute) {
            let found = [label.text(kAXValueAttribute), label.text(kAXTitleAttribute)].first { !$0.isEmpty }
            if let found { return found }
        }
        let hint = [text(kAXPlaceholderValueAttribute), text(kAXHelpAttribute)].first { !$0.isEmpty } ?? ""
        if !hint.isEmpty { return hint }
        switch subrole {
        case "AXCloseButton": return "Close"
        case "AXMinimizeButton": return "Minimize"
        case "AXZoomButton": return "Zoom"
        case "AXFullScreenButton": return "Full screen"
        default: return ""
        }
    }
}

/// What a step would land on.
enum AppReader {
    /// For one question to an app, and for all of them together.
    static let oneMs = 80.0, allMs = 300.0

    private static let pressed: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTab", "AXMenuItem", "AXMenuBarItem", "AXDisclosureTriangle", "AXDockItem", "AXSwitch",
    ]

    /// The control under a point. `.failed` when an app doesn't answer, so that it asks.
    static func target(at point: CGPoint, front: pid_t) -> StepTarget {
        guard AXIsProcessTrusted() else { return StepTarget(read: .failed) }
        var found: AXUIElement?
        let everything = AppThing(AXUIElementCreateSystemWide()).limit(oneMs * 2)
        switch AXUIElementCopyElementAtPosition(everything.element, Float(point.x), Float(point.y), &found) {
        case .success: break
        case .noValue, .notImplemented, .attributeUnsupported: return StepTarget(read: .nothing)
        default: return StepTarget(read: .failed)
        }
        guard let found else { return StepTarget(read: .nothing) }
        return read(AppThing(found).limit(oneMs), at: point)
    }

    /// What has the focus, for keys and typing.
    static func focused(front: pid_t) -> StepTarget {
        guard AXIsProcessTrusted() else { return StepTarget(read: .failed) }
        if let thing = focus(front: front) { return read(thing, at: nil) }
        // "Nothing has it" is an answer. No answer isn't.
        if front > 0, case .failed = AppThing.app(front).ask(kAXFocusedUIElementAttribute) { return StepTarget(read: .failed) }
        return StepTarget(read: .nothing)
    }

    static func focus(front: pid_t) -> AppThing? {
        let app = AppThing.app(front)
        guard front > 0, var thing = app.thing(kAXFocusedUIElementAttribute)?.limit(oneMs) else {
            // A password window of the Mac itself has the focus without being in front.
            return AppThing(AXUIElementCreateSystemWide()).limit(oneMs).thing(kAXFocusedUIElementAttribute)?.limit(oneMs)
        }
        // A browser often says that the whole page has it.
        if thing.role == "AXWebArea", let inner = thing.thing(kAXFocusedUIElementAttribute)?.limit(oneMs) { thing = inner }
        return thing
    }

    private static func read(_ start: AppThing, at point: CGPoint?) -> StepTarget {
        let end = MonotonicClock.nowMs() + allMs
        func late() -> Bool { MonotonicClock.nowMs() > end }
        guard case .value(let first) = start.ask(kAXRoleAttribute), let role = first as? String else { return StepTarget(read: .failed) }
        var thing = start, itsRole = role
        // The words or the picture inside a button are often what is under the point.
        if point != nil, !pressed.contains(role) {
            var up = start
            for _ in 0..<4 {
                guard !late(), let parent = up.parent?.limit(oneMs) else { break }
                let above = parent.role
                if pressed.contains(above) { thing = parent; itsRole = above; break }
                if ["AXWindow", "AXSheet", "AXWebArea", "AXScrollArea", "AXApplication"].contains(above) { break }
                up = parent
            }
        }
        let subrole = thing.subrole, kind = AppRole.name(role: itsRole, subrole: subrole)
        var target = StepTarget(role: kind, name: String(thing.name.prefix(200)))
        target.secure = subrole == kAXSecureTextFieldSubrole || itsRole == kAXSecureTextFieldSubrole
        target.place = thing.place.map { Rect2D(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
        if target.name.isEmpty, !AppRole.fields.contains(kind) {
            target.name = String((thing.text(kAXValueAttribute).nonEmpty ?? words(in: thing, until: end, most: 6)).prefix(200))
        }
        if AppRole.fields.contains(kind), !target.secure {
            target.hasText = !thing.text(kAXValueAttribute).isEmpty
            target.multiline = itsRole == kAXTextAreaRole
        }
        // What is around it, and whether that is a dialog.
        var around = thing
        for _ in 0..<14 {
            guard !late(), let parent = around.parent?.limit(oneMs) else { break }
            let above = parent.role
            if AppRole.isDialog(role: above, subrole: parent.subrole) || above == "AXWindow" && parent.value(kAXModalAttribute) as? Bool == true {
                target.dialog = String(dialog(parent, until: end).prefix(600))
                target.defaultButton = parent.thing(kAXDefaultButtonAttribute)?.name ?? ""
                break
            }
            if above == "AXWindow" {
                target.defaultButton = parent.thing(kAXDefaultButtonAttribute)?.name ?? ""
                target.document = !parent.text(kAXDocumentAttribute).isEmpty || fills(target.place, parent.place)
                break
            }
            if target.around.isEmpty, ["AXGroup", "AXRow", "AXCell", "AXTable", "AXList", "AXScrollArea", "AXToolbar", "AXWebArea"].contains(above) {
                let name = parent.name
                if !name.isEmpty, name != target.name { target.around = String(name.prefix(120)) }
                else if above == "AXRow" || above == "AXCell" { target.around = String(words(in: parent, until: end, most: 8).prefix(120)) }
            }
            around = parent
        }
        return target
    }

    /// A field that takes most of its window is a page to write on.
    private static func fills(_ field: Rect2D?, _ window: CGRect?) -> Bool {
        guard let field, let window, window.width > 0, window.height > 0 else { return false }
        return field.width >= window.width * 0.5 && field.height >= window.height * 0.45
    }

    static func dialog(_ box: AppThing, until end: Double) -> String {
        [box.name, words(in: box, until: end, most: 24)].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Texts inside, without what is in fields.
    static func words(in thing: AppThing, until end: Double, most: Int) -> String {
        var out: [String] = [], queue = thing.children, seen = 0
        while !queue.isEmpty, out.count < most, seen < 80, MonotonicClock.nowMs() < end {
            let next = queue.removeFirst().limit(oneMs)
            seen += 1
            switch next.role {
            case "AXStaticText", "AXHeading":
                if let text = next.text(kAXValueAttribute).nonEmpty ?? next.text(kAXTitleAttribute).nonEmpty { out.append(text) }
            case "AXTextField", "AXTextArea", "AXButton", "AXPopUpButton", "AXCheckBox", "AXMenuButton": break
            default: queue += next.children
            }
        }
        return out.joined(separator: "\n")
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
