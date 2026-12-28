import AppKit
import CloudglideCore
import Combine
import SwiftUI

/// The real island in a program of its own, so that a test can click it. It writes down what each click did.
/// No microphone: without a voice on the Mac, talking only says so.
@MainActor public final class IslandClicks: NSObject, NSApplicationDelegate {
    public nonisolated static let argument = "--made-up-island"
    /// How long the button is down, and what has to come of it.
    /// `again`: a second click so many milliseconds after it.
    public nonisolated static let clicks: [(name: String, beside: Bool, hold: Int, again: Int?, does: String)] = [
        ("a quick click on the S", false, 40, nil, "talk"), ("a click on the S", false, 120, nil, "talk"), ("a slow click on the S", false, 250, nil, "talk"),
        ("letting go too early", false, 600, nil, ""), ("holding the S", false, 1_150, nil, "stops asking"), ("a click on the S after that", false, 120, nil, "talk"),
        ("holding it again", false, 1_150, nil, "asks"), ("two quick clicks on the S", false, 60, 90, "type"), ("the microphone", true, 120, nil, "talk")
    ]
    private let vm: CloudglideViewModel
    private var island: FloatingIslandWindowController?
    private var watching: [AnyCancellable] = []
    /// To compare with. If this one doesn't hear a click either, it isn't the island.
    private var ordinary: NSWindow?

    private init(_ vm: CloudglideViewModel) { self.vm = vm }

    public static func run(_ vm: CloudglideViewModel) {
        let app = NSApplication.shared, owner = IslandClicks(vm)
        app.setActivationPolicy(.accessory)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }

    private func say(_ words: String) { FileHandle.standardOutput.write(Data((words + "\n").utf8)) }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        vm.setIslandPosition(.topCenter)
        let island = FloatingIslandWindowController(vm: vm)
        self.island = island
        island.show()
        vm.$ambientToast.dropFirst().sink { [weak self] toast in
            guard toast != nil else { return }
            self?.say("talk")
            // The card about the voice lies over the S.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.vm.dismissToast()
            }
        }.store(in: &watching)
        vm.$isExpanded.dropFirst().sink { [weak self] open in
            guard open else { return }
            self?.say("type")
            // Closed again, for the next click.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.vm.collapseComposer()
            }
        }.store(in: &watching)
        vm.$actsWithoutAsking.dropFirst().sink { [weak self] on in self?.say(on ? "stops asking" : "asks") }.store(in: &watching)
        // Lines with a # only say what arrived, for when a click does nothing.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            let at = event.locationInWindow
            self?.say("# \(event.type == .leftMouseDown ? "down" : "up") at \(Int(at.x)) \(Int(at.y)) in \(event.window.map { "\(type(of: $0))" } ?? "no window")")
            return event
        }
        // Nothing is clicked: how much it takes when nobody does anything, and while a step is shown.
        if ProcessInfo.processInfo.environment["SKYBREAK_CLICK_INSIDE"] == "rest" {
            Task {
                vm.showsParticles = true
                say("resting")
                try? await Task.sleep(for: .seconds(18))
                vm.state = .acting(label: "Looking for blue mugs")
                say("working")
                try? await Task.sleep(for: .seconds(18))
                vm.state = .idle
                vm.showsParticles = false
                // Only for this run.
                UserDefaults.standard.removeObject(forKey: Particles.key)
                say("plain")
            }
            return
        }
        if ProcessInfo.processInfo.environment["SKYBREAK_CLICK_INSIDE"] == "keys" {
            Task { await keys(island.panel) }
            return
        }
        let side = IslandShape(vm, hovering: true).width / 2 - 22
        Task {
            if ProcessInfo.processInfo.environment["SKYBREAK_CLICK_INSIDE"] == "1" { return await clickInside(island.panel, side: side) }
            await show(island.panel, side: side)
        }
    }

    /// Says where it is, and whether macOS would give it a click there: other windows may lie above without taking any.
    private func show(_ panel: NSPanel, side: CGFloat) async {
        vm.hovered = true
        try? await Task.sleep(for: .milliseconds(700))
        let middle = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        say("place \(Int(middle.x)) \(Int((NSScreen.screens.first?.frame.height ?? 0) - middle.y)) \(Int(side)) \(panel.windowNumber)")
        let gets = [0, side].allSatisfy { NSWindow.windowNumber(at: NSPoint(x: middle.x + $0, y: middle.y), belowWindowWithWindowNumber: 0) == panel.windowNumber }
        say("a click goes to \(gets ? "the island" : "something else")")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.orderFrontRegardless()
        ordinary = window
        say("ordinary \(Int(window.frame.midX)) \(Int((NSScreen.screens.first?.frame.height ?? 0) - window.frame.midY)) 0 \(window.windowNumber)")
        say("there")
        while !Task.isCancelled {
            vm.hovered = true
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Who gets what is typed, while the line is open and after it. Another program asks macOS whose the keys are, and a letter is handed to
    /// the window that has them.
    private func keys(_ panel: NSPanel) async {
        guard !CloudglideViewModel.ownerIsAway() else { say("nobody types behind a locked screen"); return say("end") }
        watching = []
        try? await Task.sleep(for: .milliseconds(900))
        for _ in 1...2 {
            vm.openComposer()
            try? await Task.sleep(for: .milliseconds(700))
            if !panel.isKeyWindow {
                // Sometimes macOS gives them to no window that nobody clicked. Then this says nothing about the island.
                let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(700))
                let gets = window.isKeyWindow
                window.close()
                if !gets { say("nobody gets the keys here, not even an ordinary window"); return say("end") }
            }
            say("open")
            try? await Task.sleep(for: .milliseconds(500))
            if let key = NSApp.keyWindow, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: key.windowNumber,
                                                                      context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7) { key.sendEvent(event) }
            try? await Task.sleep(for: .milliseconds(200))
            say("typed \(vm.composerText)")
            vm.composerText = ""
            vm.collapseComposer()
            try? await Task.sleep(for: .milliseconds(700))
            say("closed")
            try? await Task.sleep(for: .milliseconds(500))
        }
        say("end")
    }

    /// The same clicks without a mouse, handed to the window. This also works behind a locked screen.
    private func clickInside(_ panel: NSPanel, side: CGFloat) async {
        vm.hovered = true
        try? await Task.sleep(for: .milliseconds(700))
        for (name, x, hold, again) in Self.clicks.map({ ($0.name, $0.beside ? side : 0, $0.hold, $0.again) }) {
            func send(_ type: NSEvent.EventType) {
                let spot = NSPoint(x: panel.frame.width / 2 + x, y: panel.frame.height / 2)
                guard let event = NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
                panel.sendEvent(event)
            }
            say("> \(name)")
            send(.leftMouseDown)
            try? await Task.sleep(for: .milliseconds(hold))
            send(.leftMouseUp)
            if let again {
                try? await Task.sleep(for: .milliseconds(again))
                send(.leftMouseDown)
                try? await Task.sleep(for: .milliseconds(hold))
                send(.leftMouseUp)
            }
            try? await Task.sleep(for: .milliseconds(900))
            vm.hovered = true
        }
        say("end")
    }
}
