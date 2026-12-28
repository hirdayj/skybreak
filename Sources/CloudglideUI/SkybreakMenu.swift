import AppKit
import CloudglideCore
import SwiftUI

/// The menu in the menu bar, look B in design/menu-states.html: the dawn on top says how things are, then only what is needed now.
/// What isn't here is on the island (talk, type) or in Settings (its place, the Dock icon, setting up again).
@MainActor public final class SkybreakMenu: NSObject, NSMenuDelegate {
    public let menu = NSMenu(title: "Skybreak")
    private let vm: CloudglideViewModel
    /// The menu next to the Apple has no pictures and switches, as in every other app.
    private let plain: Bool
    private let island: (shown: () -> Bool, show: () -> Void)
    private let quit: () -> Void
    private var status: MenuStatus

    public init(_ vm: CloudglideViewModel, plain: Bool = false, island: (shown: () -> Bool, show: () -> Void), quit: @escaping () -> Void) {
        self.vm = vm
        self.plain = plain
        self.island = island
        self.quit = quit
        status = MenuStatus(vm)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        fill()
    }

    public func menuWillOpen(_ menu: NSMenu) { fill() }

    /// Put together each time it opens, so a line that isn't needed isn't there.
    private func fill() {
        status = MenuStatus(vm)
        menu.removeAllItems()
        if plain {
            let top = add(status.title, #selector(openStatus))
            if #available(macOS 14.4, *) { top.subtitle = status.detail } else { top.toolTip = status.detail }
        } else {
            let top = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            top.view = Self.fitted(NSHostingView(rootView: MenuSky(vm: vm)))
            menu.addItem(top)
        }
        if vm.islandIsBusy {
            let stop = add("Stop", #selector(stopIt))
            // Only shown here. In the app's own menu it would take Esc away from every window.
            if !plain { stop.keyEquivalent = "\u{1b}"; stop.keyEquivalentModifierMask = [] }
        }
        if let fix = status.fix { add(fix, #selector(openStatus), badge: "Fix") }
        if let update = vm.updates.readyLine { add(update, #selector(showUpdate), badge: "Restart") }
        if menu.items.count > 1 || plain { menu.addItem(.separator()) }
        if plain {
            add(MenuSwitch.Which.always.rawValue, #selector(flipAlways)).state = vm.alwaysListens ? .on : .off
            add(MenuSwitch.Which.bypass.rawValue, #selector(flipAsking)).state = vm.actsWithoutAsking ? .on : .off
        } else {
            for (which, action) in [(MenuSwitch.Which.always, #selector(flipAlways)), (.bypass, #selector(flipAsking))] {
                let line = NSMenuItem(title: which.rawValue, action: action, keyEquivalent: "")
                line.target = self
                line.view = Self.fitted(MenuSwitch(which, vm: vm))
                menu.addItem(line)
            }
        }
        if let agents = agents() {
            let line = add("Agent", nil, badge: vm.activeAgentDisplayName)
            line.submenu = agents
        }
        menu.addItem(.separator())
        add(island.shown() ? "Hide the island" : "Show the island", #selector(flipIsland), key: "g")
        add("Settings", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        add("Quit Skybreak", #selector(quitApp), key: "q")
    }

    /// Only those that would work right away. The rest is in Settings.
    private func agents() -> NSMenu? {
        let ready = vm.readyAgents
        guard !ready.isEmpty else { return nil }
        let list = NSMenu(title: "Agent")
        list.autoenablesItems = false
        for agent in ready {
            let item = NSMenuItem(title: agent.title, action: #selector(pickAgent), keyEquivalent: "")
            item.target = self
            item.representedObject = [agent.id, agent.model]
            item.state = agent.id == vm.selectedProviderID ? .on : .off
            list.addItem(item)
        }
        list.addItem(.separator())
        let more = NSMenuItem(title: "More in Settings", action: #selector(openAgents), keyEquivalent: "")
        more.target = self
        list.addItem(more)
        return list
    }

    static let width: CGFloat = 270

    private static func fitted(_ view: NSView) -> NSView {
        view.frame = NSRect(x: 0, y: 0, width: width, height: view.fittingSize.height)
        view.autoresizingMask = [.width]
        return view
    }

    @discardableResult private func add(_ title: String, _ action: Selector?, key: String = "", badge: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let badge { item.badge = NSMenuItemBadge(string: badge) }
        // macOS puts a gear before "Settings" by itself, and then that one line stands further in than the rest.
        // Before macOS 27 it stays away once the line had a picture that was taken off.
        item.image = NSImage()
        item.image = nil
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
        #endif
        menu.addItem(item)
        return item
    }

    @objc private func openStatus() {
        island.show()
        switch status.opens {
        case .setup: vm.openWelcome()
        case .settings(let tab): vm.openSettings(tab: tab)
        }
    }

    @objc private func pickAgent(_ item: NSMenuItem) {
        guard let picked = item.representedObject as? [String], picked.count == 2, picked[0] != vm.selectedProviderID else { return }
        vm.pickAgent(id: picked[0], model: picked[1])
    }

    @objc private func showUpdate() { vm.updates.showReady() }
    @objc private func flipAlways() { vm.alwaysListens.toggle() }
    @objc private func stopIt() { vm.stopOrPause() }
    @objc private func flipAsking() { vm.setActsWithoutAsking(!vm.actsWithoutAsking) }
    @objc private func flipIsland() { if island.shown() { vm.hideToBackground() } else { island.show() } }
    @objc private func openSettings() {
        island.show()
        vm.openSettings()
    }
    @objc private func openAgents() {
        island.show()
        vm.openSettings(tab: .models)
    }
    @objc private func quitApp() { quit() }
}

/// The top of the menu. It goes along while the menu is open.
struct MenuSky: View {
    @ObservedObject var vm: CloudglideViewModel

    var body: some View {
        let now = MenuStatus(vm)
        HStack(spacing: 11) {
            SkyMark().fill(.white).frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(now.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(now.detail).font(.system(size: 12)).opacity(0.92).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 11)
        .frame(width: SkybreakMenu.width - 10)
        .background(Ink.lowDawn, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 5).padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A line of the menu with a switch. The menu stays open, so that one sees it move. The whole line is the button.
final class MenuSwitch: NSView {
    enum Which: String { case always = "Always listening", bypass = "Bypass permissions" }
    private let vm: CloudglideViewModel
    private let which: Which
    private var isOn: Bool { which == .always ? vm.alwaysListens : vm.actsWithoutAsking }

    init(_ which: Which, vm: CloudglideViewModel) {
        self.vm = vm
        self.which = which
        super.init(frame: .zero)
        let face = NSHostingView(rootView: Face(vm: vm, which: which))
        face.translatesAutoresizingMaskIntoConstraints = false
        addSubview(face)
        NSLayoutConstraint.activate([face.leadingAnchor.constraint(equalTo: leadingAnchor), face.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     face.topAnchor.constraint(equalTo: topAnchor), face.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { flip() } }
    private func flip() { if which == .always { vm.alwaysListens.toggle() } else { vm.setActsWithoutAsking(!vm.actsWithoutAsking) } }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .switch }
    override func accessibilityLabel() -> String? { which.rawValue }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityPerformPress() -> Bool {
        flip()
        return true
    }

    private struct Face: View {
        @ObservedObject var vm: CloudglideViewModel
        let which: Which
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let on = which == .always ? vm.alwaysListens : vm.actsWithoutAsking
            HStack {
                // As strong as the lines macOS draws around it.
                Text(which.rawValue).font(.system(size: 13)).foregroundStyle(scheme == .dark ? Color.white : .black)
                Spacer()
                Capsule().fill(.primary.opacity(0.2))
                    .overlay {
                        // Bypassing has the light of the island while it doesn't ask.
                        Capsule().fill(which == .always ? AnyShapeStyle(Ink.blue) : AnyShapeStyle(LinearGradient(colors: [Color(red: 0.37, green: 0.55, blue: 0.92), Color(red: 0.93, green: 0.60, blue: 0.41)], startPoint: .leading, endPoint: .trailing))).opacity(on ? 1 : 0)
                    }
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2) }
                    .frame(width: 30, height: 18)
                    .animation(reduced ? nil : .smooth(duration: 0.2), value: on)
            }
            .padding(.horizontal, 15).frame(width: SkybreakMenu.width, height: 28)
        }
    }
}
