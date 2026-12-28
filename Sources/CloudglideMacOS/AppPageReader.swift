import AppKit
import ApplicationServices
import CloudglideCore
import SkybreakPage

/// Reads the window of an app as a page: its controls in reading order, its text, its menus. What is open on top comes first,
/// and what a dialog covers is left out, like for the person in front of the screen.
/// What counts as open on top was worked out from Freefall (`FreefallClient/LiveSupport.swift`, MIT).
struct AppPageReader {
    static let mostControls = 200, mostThings = 4_000

    struct Held {
        let thing: AppThing
        let element: PageElement
        /// As macOS calls it.
        let role: String
        let target: StepTarget
    }

    struct Found {
        var held: [Held] = []
        var text = ""
        var dialog = ""
        /// It ended because of the time, so something may be missing.
        var cut = false
        /// A web page in it says its address.
        var address = ""
        /// Part of the window is painted, and nothing there says what it is.
        var painted = 0.0
        var secure = false
    }

    private static let asked: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXEnabledAttribute, kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXPlaceholderValueAttribute, kAXExpandedAttribute, kAXHelpAttribute, kAXTitleUIElementAttribute, kAXFocusedAttribute, kAXChildrenAttribute,
    ]

    private struct Facts {
        let role, subrole, title, about, hint, help: String
        let value: CFTypeRef?
        let enabled: Bool
        let selected, expanded: Bool?
        let focused: Bool
        let place: CGRect?
        let label: AppThing?
        let children: [AppThing]

        init?(_ thing: AppThing) {
            guard let all = thing.limit(AppReader.oneMs).values(AppPageReader.asked), let role = all[0] as? String else { return nil }
            func text(_ at: Int) -> String { ((all[at] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            self.role = role
            subrole = text(1); title = text(2); about = text(3); hint = text(9); help = text(11)
            value = all[4]
            enabled = all[5] as? Bool ?? true
            selected = all[6] as? Bool
            place = AppThing.place(all[7], all[8])
            expanded = all[10] as? Bool
            label = all[12].flatMap(AppThing.thing)
            focused = all[13] as? Bool ?? false
            children = ((all[14] as? [AXUIElement]) ?? []).map(AppThing.init)
        }

        /// Its own name, without looking anywhere else.
        var name: String { [title, about].first { !$0.isEmpty } ?? "" }
        var words: String {
            if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return ""
        }
    }

    private struct Around {
        var name = ""
        var shown: CGRect
        var inRow = false
    }

    let window: AppThing?
    let app: AppThing
    let focus: AppThing?
    /// How many letters of text somebody wants.
    let letters: Int
    /// The number a thing had before, so that a plan stays good after the next look.
    let number: (AppThing) -> String

    /// What lies on top of the window: menus that are open, sheets, dialogs, popovers.
    static func onTop(app: AppThing, window: AppThing?) -> [AppThing] {
        var out: [AppThing] = []
        func add(_ thing: AppThing) {
            let role = thing.limit(AppReader.oneMs).role
            guard role == "AXMenu" || role == "AXPopover" || AppRole.isDialog(role: role, subrole: role == "AXWindow" ? thing.subrole : "") else { return }
            guard let place = thing.place, place.width > 1, place.height > 1, !out.contains(where: { CFEqual($0.element, thing.element) }) else { return }
            out.append(thing)
        }
        // Menus of a right click and of a list hang off the app or off their button.
        app.children.forEach(add)
        if let bar = app.thing(kAXMenuBarAttribute) {
            for item in bar.children where item.limit(AppReader.oneMs).value(kAXSelectedAttribute) as? Bool == true { item.children.forEach(add) }
        }
        if let window { window.children.forEach(add) }
        var up = app.thing(kAXFocusedUIElementAttribute)
        for _ in 0..<12 {
            guard let thing = up?.limit(AppReader.oneMs) else { break }
            let role = thing.role
            if role == "AXApplication" || role == "AXWindow" { break }
            add(thing)
            up = thing.parent
        }
        return out
    }

    func read(until end: Double) -> Found {
        var found = Found()
        let top = Self.onTop(app: app, window: window)
        // A sheet or a menu stops everything behind it. A popover doesn't.
        let stops = top.contains { let role = $0.role; return role == "AXMenu" || AppRole.isDialog(role: role, subrole: "") }
        let itself = window.map { AppRole.isDialog(role: $0.role, subrole: $0.subrole) || $0.value(kAXModalAttribute) as? Bool == true } ?? false
        if let box = top.first(where: { AppRole.isDialog(role: $0.role, subrole: "") }) ?? (itself ? window : nil) {
            found.dialog = String((AppReader.dialog(box, until: min(end, MonotonicClock.nowMs() + 80)).nonEmpty ?? "It has no words").prefix(600))
        }
        for box in top { walk(box, into: &found, until: end) }
        if !stops, let window { walk(window, into: &found, until: end, leaving: top) }
        return found
    }

    private static let buttons: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXTab", "AXMenuItem", "AXDisclosureTriangle", "AXSwitch", "AXColorWell", "AXDockItem"]
    private static let fields: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField", "AXDateTimeArea"]
    private static let sliders: Set<String> = ["AXSlider", "AXIncrementor", "AXStepper"]
    private static let lists: Set<String> = ["AXTable", "AXOutline", "AXList", "AXGrid"]
    private static let skipped: Set<String> = ["AXScrollBar", "AXMenuBar", "AXSplitter", "AXGrowArea", "AXRuler", "AXMatte", "AXColumn", "AXValueIndicator"]

    private func walk(_ start: AppThing, into found: inout Found, until end: Double, leaving out: [AppThing] = []) {
        guard let whole = start.place else { return }
        var stack: [(AppThing, Around)] = [(start, Around(shown: whole))]
        var seen = 0, lines: [String] = [], count = found.text.count
        /// The last words that were read, which are often the label of the next field.
        var last: (text: String, place: CGRect)?
        func say(_ text: String, _ place: CGRect?) {
            if let place { last = (text, place) }
            guard count < letters, !text.isEmpty else { return }
            lines.append(text)
            count += text.count + 1
        }
        while let (thing, around) = stack.popLast() {
            seen += 1
            if found.held.count >= Self.mostControls || seen > Self.mostThings || MonotonicClock.nowMs() > end { found.cut = true; break }
            if !out.isEmpty, out.contains(where: { CFEqual($0.element, thing.element) }) { continue }
            guard let facts = Facts(thing), !Self.skipped.contains(facts.role) else { continue }
            let secure = facts.subrole == kAXSecureTextFieldSubrole || facts.role == kAXSecureTextFieldSubrole
            if secure { found.secure = true }
            // Without a place it isn't on the screen, such as a closed menu.
            var shown = around.shown
            if let place = facts.place, facts.role != "AXApplication" {
                if place.width < 1 || place.height < 1 { if facts.children.isEmpty { continue } } else {
                    let part = place.intersection(around.shown)
                    if part.isNull || part.width < 1 || part.height < 1 { continue }
                    if ["AXScrollArea", "AXWebArea", "AXWindow", "AXSheet"].contains(facts.role) { shown = part }
                }
            } else if facts.role == "AXMenu" { continue }
            if facts.role == "AXWebArea", found.address.isEmpty, let address = thing.value(kAXURLAttribute) as? URL, ["http", "https"].contains(address.scheme) { found.address = address.absoluteString }

            // The name of a file can be a field, because it can be written over. Until somebody does, it stands for the file.
            if facts.role == "AXTextField", !facts.focused, !secure, let name = facts.words.nonEmpty, thing.actions.contains("AXOpen") {
                if !around.inRow {
                    hold(thing, facts, role: "row", name: name, around, secure: false, to: &found)
                    say(name, facts.place)
                }
                continue
            }

            var inside = Around(name: around.name, shown: shown, inRow: around.inRow)
            var children = facts.children
            switch facts.role {
            case _ where Self.buttons.contains(facts.role) || Self.fields.contains(facts.role) || Self.sliders.contains(facts.role) || secure:
                add(thing, facts, around, near: last, secure: secure, to: &found, until: end)
                // A button has nothing more in it, and what is in a field is its value.
                if facts.role == "AXTextArea", !secure { say(String(facts.words.prefix(max(0, letters - count))), nil) }
                continue
            case "AXStaticText", "AXHeading":
                let words = facts.words.nonEmpty ?? facts.name
                say(words, facts.place)
                continue
            case "AXImage", "AXCanvas":
                if let place = facts.place, facts.name.isEmpty { found.painted += Double(place.width * place.height) / max(1, Double(whole.width * whole.height)) }
                // A picture that can be pressed is a button to everybody.
                if !facts.name.isEmpty, pressable(thing) { add(thing, facts, around, near: nil, secure: false, to: &found, until: end); continue }
                // A file or an album among others isn't pressed but chosen and opened, like a row of a list.
                if let name = facts.name.nonEmpty ?? thing.text("AXFilename").nonEmpty, thing.actions.contains("AXOpen") || thing.canSet(kAXSelectedAttribute) {
                    hold(thing, facts, role: "row", name: name, around, secure: false, to: &found)
                    say(name, facts.place)
                }
                continue
            case "AXRow", "AXOutlineRow":
                let words = facts.name.nonEmpty ?? cells(of: thing, facts, until: end).filter { !$0.isEmpty }.joined(separator: " | ")
                guard !words.isEmpty || !children.isEmpty else { continue }
                hold(thing, facts, role: AppRole.name(role: facts.role, subrole: facts.subrole), name: words, around, secure: false, to: &found)
                say(words, nil)
                inside.inRow = true
                inside.name = String(words.prefix(80))
            case "AXCell":
                // In a sheet each cell is a place to write. In a list the row says it all.
                let words = facts.words.nonEmpty ?? facts.name
                if !around.inRow || facts.children.isEmpty, thing.canSet(kAXValueAttribute) || !words.isEmpty || !around.inRow {
                    hold(thing, facts, role: "cell", name: [facts.name, facts.words].filter { !$0.isEmpty }.joined(separator: ": "), around, secure: false, to: &found)
                    if !around.inRow { say(words, nil) }
                }
            case _ where Self.lists.contains(facts.role):
                // Only what is in view. A list can have a hundred thousand rows.
                let rows = thing.things(kAXVisibleRowsAttribute)
                if !rows.isEmpty { children = rows } else if children.count > 60 { children = Array((thing.things(kAXVisibleChildrenAttribute).nonEmpty ?? children).prefix(60)) }
                hold(thing, facts, role: "table", name: facts.name.nonEmpty ?? around.name, around, secure: false, to: &found, extra: size(of: thing))
                if !facts.name.isEmpty { inside.name = facts.name }
            default:
                if !facts.name.isEmpty, !["AXWindow", "AXApplication", "AXScrollArea"].contains(facts.role) {
                    inside.name = facts.name
                    // A box of a web app that only listens to clicks.
                    if facts.children.isEmpty { if pressable(thing) { add(thing, facts, around, near: nil, secure: false, to: &found, until: end) } else { say(facts.name, facts.place) } }
                }
            }
            for child in children.reversed() { stack.append((child, inside)) }
        }
        found.text += (found.text.isEmpty || lines.isEmpty ? "" : "\n") + lines.joined(separator: "\n")
    }

    private func pressable(_ thing: AppThing) -> Bool { thing.actions.contains(kAXPressAction) }

    private func size(of list: AppThing) -> String? {
        let rows = (list.value(kAXRowCountAttribute) as? Int) ?? list.count(kAXRowsAttribute)
        guard let rows, rows > 0 else { return nil }
        let columns = (list.value(kAXColumnCountAttribute) as? Int) ?? list.count(kAXColumnsAttribute) ?? 0
        return "\(rows) row\(rows == 1 ? "" : "s")" + (columns > 1 ? ", \(columns) columns" : "")
    }

    /// The words of each cell in a row.
    func cells(of row: AppThing, until end: Double) -> [String] {
        guard let facts = Facts(row) else { return [] }
        return cells(of: row, facts, until: end)
    }

    private func cells(of row: AppThing, _ facts: Facts, until end: Double) -> [String] {
        facts.children.map { cell in
            guard MonotonicClock.nowMs() < end, let its = Facts(cell) else { return "" }
            if its.subrole == kAXSecureTextFieldSubrole { return "" }
            if let own = its.words.nonEmpty ?? its.name.nonEmpty { return own }
            return Self.inside(its.children, until: end)
        }
    }

    private static func inside(_ things: [AppThing], until end: Double) -> String {
        var out: [String] = [], queue = things, seen = 0
        while !queue.isEmpty, seen < 24, MonotonicClock.nowMs() < end {
            seen += 1
            guard let facts = Facts(queue.removeFirst()), facts.subrole != kAXSecureTextFieldSubrole else { continue }
            if let words = facts.words.nonEmpty ?? facts.name.nonEmpty { out.append(words) } else { queue += facts.children }
        }
        return out.joined(separator: " ")
    }

    private func add(_ thing: AppThing, _ facts: Facts, _ around: Around, near: (text: String, place: CGRect)?, secure: Bool, to found: inout Found, until end: Double) {
        var name = facts.name
        if name.isEmpty, let label = facts.label { name = label.text(kAXValueAttribute).nonEmpty ?? label.text(kAXTitleAttribute) }
        // The words left of a field, or just above it, are its name for everybody who looks at it.
        let isField = Self.fields.contains(facts.role) || Self.sliders.contains(facts.role) || facts.role == "AXPopUpButton" || secure
        if name.isEmpty, isField, let near, let place = facts.place {
            let left = near.place.maxX <= place.minX + 4 && abs(near.place.midY - place.midY) < max(14, near.place.height) && place.minX - near.place.maxX < 260
            let above = near.place.maxY <= place.minY + 4 && place.minY - near.place.maxY < 26 && near.place.minX < place.maxX && near.place.maxX > place.minX
            if left || above { name = near.text.trimmingCharacters(in: CharacterSet(charactersIn: ": ")) }
        }
        if name.isEmpty { name = facts.hint.nonEmpty ?? facts.help }
        if name.isEmpty {
            switch facts.subrole {
            case "AXCloseButton": name = "Close"
            case "AXMinimizeButton": name = "Minimize"
            case "AXZoomButton", "AXFullScreenButton": name = "Full screen"
            default: if !isField { name = Self.inside(facts.children, until: min(end, MonotonicClock.nowMs() + 30)) }
            }
        }
        guard !name.isEmpty || isField || facts.role == "AXCheckBox" || facts.role == "AXRadioButton" else { return }
        let role: String
        switch facts.role {
        case "AXPopUpButton", "AXComboBox": role = "combobox"
        case "AXDateTimeArea": role = "textbox"
        case "AXColorWell": role = "button"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField", _ where Self.buttons.contains(facts.role) || Self.sliders.contains(facts.role): role = AppRole.name(role: facts.role, subrole: facts.subrole)
        default: role = secure ? "textbox" : "button"
        }
        hold(thing, facts, role: role, name: name, around, secure: secure, to: &found)
    }

    private func hold(_ thing: AppThing, _ facts: Facts, role: String, name: String, _ around: Around, secure: Bool, to found: inout Found, extra: String? = nil) {
        let isFocus = facts.focused || focus.map { CFEqual($0.element, thing.element) } ?? false
        let onOff = ["checkbox", "radio", "switch"].contains(role)
        var value: String?
        if secure { value = nil } else if onOff { value = nil } else if let number = facts.value as? NSNumber, role == "slider" { value = number.stringValue } else if AppRole.fields.contains(role) { value = facts.words.nonEmpty.map { String($0.prefix(200)) } }
        let place = facts.place
        let element = PageElement(
            id: number(thing), role: role, name: String(name.prefix(200)), value: extra ?? value, disabled: facts.enabled ? nil : true, expanded: facts.expanded,
            selected: onOff ? (facts.value as? NSNumber)?.intValue == 1 : facts.selected == true ? true : nil, focused: isFocus ? true : nil, multiline: facts.role == "AXTextArea" ? true : nil,
            context: around.name.isEmpty || around.name == name ? nil : String(around.name.prefix(80)), rect: place.map { [$0.minX, $0.minY, $0.width, $0.height] })
        let whole = window?.place
        let fills = place.map { place in whole.map { place.width >= $0.width * 0.5 && place.height >= $0.height * 0.45 } ?? false } ?? false
        let target = StepTarget(
            role: role == "table" ? "list" : role == "row" ? "row" : facts.role == "AXPopUpButton" ? "button" : AppRole.name(role: facts.role, subrole: facts.subrole), name: String(name.prefix(200)), dialog: found.dialog,
            around: String(around.name.prefix(120)), secure: secure, multiline: facts.role == "AXTextArea", hasText: value?.isEmpty == false,
            document: AppRole.fields.contains(role) && (fills || !(window?.text(kAXDocumentAttribute).isEmpty ?? true)), place: place.map { Rect2D(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) })
        found.held.append(Held(thing: thing, element: element, role: facts.role, target: target))
    }

    /// What somebody would see of it, to compare with a later look. Nil when the time ran out, because then a part is missing.
    static func seen(_ found: Found) -> Int? {
        guard !found.cut else { return nil }
        var all = Hasher()
        all.combine(found.text)
        for held in found.held {
            let one = held.element
            all.combine([one.role, one.name, one.value ?? ""])
            all.combine([one.disabled, one.expanded, one.selected])
        }
        return all.finalize()
    }

    /// The same words as when it was listed, for the look just before a step.
    static func same(_ held: Held) -> Bool {
        guard let now = Facts(held.thing), now.role == held.role else { return false }
        // A thing that moved while a list scrolls is still the same thing, because it is kept by itself and not by its place.
        let name = now.name
        return name.isEmpty || held.element.name.isEmpty || held.element.name.hasPrefix(String(name.prefix(200))) || held.element.name.contains(name) || AppRole.fields.contains(held.element.role)
    }
    static func isEnabled(_ thing: AppThing) -> Bool { thing.value(kAXEnabledAttribute) as? Bool ?? true }
}

extension AppThing {
    var actions: [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success ? (names as? [String]) ?? [] : []
    }
    func canSet(_ name: String) -> Bool {
        var can = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &can) == .success && can.boolValue
    }
    func set(_ name: String, _ value: CFTypeRef) -> Bool { AXUIElementSetAttributeValue(element, name as CFString, value) == .success }
    func count(_ name: String) -> Int? {
        var count: CFIndex = 0
        return AXUIElementGetAttributeValueCount(element, name as CFString, &count) == .success ? count : nil
    }
    func things(_ name: String, from: Int, most: Int) -> [AppThing] {
        var out: CFArray?
        guard AXUIElementCopyAttributeValues(element, name as CFString, from, most, &out) == .success else { return [] }
        return ((out as? [AXUIElement]) ?? []).map(AppThing.init)
    }
}

extension Array { var nonEmpty: [Element]? { isEmpty ? nil : self } }

/// The menu bar as a list. Any item can be chosen by its name without opening the menu, which reaches almost everything an app can do.
enum AppMenus {
    struct Item { let thing: AppThing; let title: String; let enabled: Bool; let inside: Bool }

    static func plain(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: "\u{2026}", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func items(in menu: AppThing) -> [Item] {
        menu.children.compactMap { thing in
            guard let all = thing.limit(AppReader.oneMs).values([kAXTitleAttribute, kAXEnabledAttribute, kAXChildrenAttribute]), let title = all[0] as? String, !title.isEmpty else { return nil }
            return Item(thing: thing, title: title, enabled: all[1] as? Bool ?? true, inside: (all[2] as? [AXUIElement])?.isEmpty == false)
        }
    }
    private static func bar(_ app: AppThing) -> [Item] { app.thing(kAXMenuBarAttribute).map { items(in: $0) } ?? [] }
    private static func submenu(_ item: Item) -> AppThing? { item.thing.children.first }

    /// One line for each menu, without the Apple menu, which belongs to the Mac.
    static func list(_ app: AppThing, until end: Double) -> [String] {
        var out: [String] = []
        for menu in bar(app).dropFirst() {
            guard MonotonicClock.nowMs() < end, let inside = submenu(menu) else { break }
            let names = items(in: inside).prefix(30).map { ($0.title.count > 40 ? String($0.title.prefix(40)) + "\u{2026}" : $0.title) + ($0.inside ? " >" : "") }
            if !names.isEmpty { out.append("\(menu.title): " + names.joined(separator: ", ")) }
        }
        return out
    }

    enum Outcome { case item(Item), missing(String), off(String) }

    static func find(_ path: [String], in app: AppThing) -> Outcome {
        var level = Array(bar(app).dropFirst())
        for (at, name) in path.enumerated() {
            let wanted = plain(name)
            guard let item = level.first(where: { plain($0.title) == wanted }) ?? only(level.filter { plain($0.title).hasPrefix(wanted) }) else {
                return .missing(level.prefix(40).map(\.title).joined(separator: ", "))
            }
            if at == path.count - 1 {
                if item.inside { return .missing((submenu(item).map { items(in: $0) } ?? []).prefix(40).map(\.title).joined(separator: ", ")) }
                return item.enabled ? .item(item) : .off(item.title)
            }
            guard let inside = submenu(item) else { return .missing("") }
            level = items(in: inside)
        }
        return .missing("")
    }
    private static func only(_ items: [Item]) -> Item? { items.count == 1 ? items[0] : nil }
}
