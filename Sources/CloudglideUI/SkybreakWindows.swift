import AppKit
import Combine
import CloudglideCore
import SwiftUI

public enum SkybreakWindow: Sendable { case setup, settings }

extension NSWindow {
    /// To leave it out of pictures of the screen. A closed window has the number -1, and making that an id crashes the app.
    /// While the app quits, all of them close one after the other. 0 is no window.
    var pictureID: CGWindowID { CGWindowID(exactly: windowNumber) ?? 0 }
}

/// Setup and Settings, as ordinary windows, light and dark.
///
/// The agent never sees them: they are left out of its pictures of the screen. So while it works, clicks go through them
/// to what it did see. Without that, a click meant for a page could land on "Act without asking".
@MainActor public final class SkybreakWindows: NSObject, NSWindowDelegate {
    private let vm: CloudglideViewModel
    private var windows: [SkybreakWindow: NSWindow] = [:]
    private var watching: AnyCancellable?
    private var before: NSRunningApplication?
    /// Where the setup was before it moved out of the way.
    private var place: NSPoint?
    /// A window came or went.
    public var onChange: (() -> Void)?
    public var windowIDs: [CGWindowID] { windows.values.map(\.pictureID) }
    public var isShowing: Bool { windows.values.contains(where: \.isVisible) }

    public init(vm: CloudglideViewModel) {
        self.vm = vm
        super.init()
        vm.onShowWindow = { [weak self] in self?.show($0) }
        vm.onCloseWindow = { [weak self] in self?.windows[$0]?.close() }
        vm.onSetupBeside = { [weak self] in self?.setupBeside($0) }
        vm.onStepAside = { [weak self] in self?.stepAside() ?? false }
        watching = vm.$state.sink { [weak self] state in
            let working = switch state {
            case .thinking, .acting, .verifying, .awaitingConfirmation: true
            default: false
            }
            self?.windows.values.forEach { $0.ignoresMouseEvents = working }
        }
    }

    public func show(_ kind: SkybreakWindow) {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { before = front }
        let window = windows[kind] ?? make(kind)
        windows[kind] = window
        window.ignoresMouseEvents = vm.islandIsBusy
        window.level = .normal
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        onChange?()
    }

    func window(_ kind: SkybreakWindow) -> NSWindow? { windows[kind] }

    private func make(_ kind: SkybreakWindow) -> NSWindow {
        let size = kind == .setup ? SetupView.size : SettingsView.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = kind == .setup ? "Set up Skybreak" : "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.delegate = self
        let host = kind == .setup ? NSHostingView(rootView: AnyView(SetupView(vm: vm))) : NSHostingView(rootView: AnyView(SettingsView(vm: vm)))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        window.center()
        return window
    }

    /// A request is about the app the owner was in, not about this window. True when the focus had to go back first.
    private func stepAside() -> Bool {
        let asked = SmallWindow.leave()
        guard NSApp.isActive, asked || windows.values.contains(where: \.isVisible) else { return false }
        windows[.settings]?.orderOut(nil)
        // Setup stays in view, so that the first request can be followed there.
        windows[.setup]?.level = .floating
        if let before, !before.isTerminated { before.activate() } else { NSApp.deactivate() }
        return true
    }

    /// In the corner and above the other app, so that its steps can be read while they are done there.
    private func setupBeside(_ on: Bool) {
        guard let window = windows[.setup], window.isVisible, on != (place != nil), let area = (window.screen ?? .main)?.visibleFrame else { return }
        let to = on ? NSPoint(x: area.maxX - window.frame.width - 16, y: area.minY + 16) : place ?? window.frame.origin
        place = on ? window.frame.origin : nil
        window.level = on ? .floating : .normal
        window.setFrame(NSRect(origin: to, size: window.frame.size), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        guard !on else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Back from signing in somewhere else, such as in Terminal.
    public func windowDidBecomeKey(_ notification: Notification) {
        if vm.hasCheckedDiagnostics, !vm.agentIsReady { Task { await vm.refreshDiagnostics() } }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window == windows[.setup] {
            place = nil
            vm.connecting.stop()
            if vm.showingWelcome { vm.showingWelcome = false }
        }
        // Built again next time, so nothing half typed stays behind.
        windows = windows.filter { $0.value != window }
        onChange?()
        if let before, !before.isTerminated { before.activate() }
    }
}
