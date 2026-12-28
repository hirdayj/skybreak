import AppKit
import CloudglideCore
import CloudglideMacOS
import SwiftUI

/// The two shortcuts that work in every app, and changing them.
@MainActor public final class ShortcutChoice: ObservableObject {
    public enum Kind: String, Sendable { case talk = "talkShortcut", type = "typeShortcut" }

    @Published public private(set) var talk: Shortcut
    @Published public private(set) var type: Shortcut
    /// The next keys are taken as the new shortcut.
    @Published public private(set) var recording: Kind?
    @Published private(set) var problem: String?
    /// They have to be registered with macOS again.
    public var onChange: (() -> Void)?
    /// Meanwhile the old ones must not start anything.
    public var onRecording: ((Bool) -> Void)?
    private var monitor: Any?
    private let saved: UserDefaults

    init(saved: UserDefaults = .standard) {
        self.saved = saved
        func read(_ kind: Kind) -> Shortcut? { saved.data(forKey: kind.rawValue).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } }
        talk = read(.talk) ?? .talk
        type = read(.type) ?? .type
    }

    func current(_ kind: Kind) -> Shortcut { kind == .talk ? talk : type }
    func usual(_ kind: Kind) -> Shortcut { kind == .talk ? .talk : .type }

    func record(_ kind: Kind) {
        stop()
        problem = nil
        recording = kind
        onRecording?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Esc goes on to where it stops everything, and that ends this too.
            guard let self, let kind = self.recording, event.keyCode != 53 else { return event }
            self.take(Shortcut(key: event.keyCode, flags: event.modifierFlags.rawValue, letter: event.characters(byApplyingModifiers: []) ?? ""), for: kind)
            return nil
        }
    }

    /// One that can't be used says why, and the next one is waited for.
    func take(_ shortcut: Shortcut, for kind: Kind) {
        let other = current(kind == .talk ? .type : .talk)
        problem = shortcut.problem(besides: other)
        guard problem == nil else { return }
        set(shortcut, for: kind)
        stop()
    }

    func reset(_ kind: Kind) {
        stop()
        problem = nil
        set(usual(kind), for: kind)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        problem = nil
        onRecording?(false)
    }

    private func set(_ shortcut: Shortcut, for kind: Kind) {
        if kind == .talk { talk = shortcut } else { type = shortcut }
        if shortcut == usual(kind) { saved.removeObject(forKey: kind.rawValue) } else { saved.set(try? JSONEncoder().encode(shortcut), forKey: kind.rawValue) }
        onChange?()
    }
}

/// One shortcut in Settings. A click on the keys changes them.
struct ShortcutLine: View {
    @ObservedObject var choice: ShortcutChoice
    let kind: ShortcutChoice.Kind
    let title: String
    /// The keys that really work now. Nil when another app has them.
    let works: String?
    let note: String?

    var body: some View {
        let recording = choice.recording == kind
        Line(title: title, detail: recording ? choice.problem ?? "Press the new keys" : note, warns: recording && choice.problem != nil) {
            if recording {
                if choice.current(kind) != choice.usual(kind) { Button("Reset") { choice.reset(kind) }.windowButton(.link) }
                Button("Cancel", action: choice.stop).windowButton(.small)
            } else {
                let keys = works ?? choice.current(kind).shown
                Button { choice.record(kind) } label: { Text(keys).opacity(works == nil ? 0.45 : 1).frame(minWidth: 10) }
                    .windowButton(.small)
                    .help("Change")
                    .accessibilityLabel("Change the shortcut for \(title.lowercased()), now \(keys)")
            }
        }
        .onDisappear { if choice.recording == kind { choice.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in if choice.recording == kind { choice.stop() } }
    }
}

/// macOS keeps this one, so it is read again each time the page opens.
struct SoundsLine: View {
    @State private var on = SoundFeedback.shared.isEnabled

    var body: some View {
        Line(title: "Sounds", detail: "When it starts listening, stops and is done") {
            Switch(name: "Sounds", on: Binding(get: { on }, set: { on = $0; SoundFeedback.shared.isEnabled = $0 }))
        }
    }
}

struct LoginLine: View {
    @State private var on = false
    @State private var waits = false
    @State private var failed = false

    var body: some View {
        Line(title: "Open at login", detail: failed ? "macOS didn't allow it" : on && waits ? "Switch on Skybreak in System Settings" : nil, warns: failed || (on && waits)) {
            if on, waits { Button("Open settings") { LoginItem.openSettings() }.windowButton(.small) }
            Switch(name: "Open at login", on: Binding(get: { on }, set: { set($0) }))
        }
        .onAppear { look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
    }

    private func set(_ wanted: Bool) {
        do {
            try LoginItem.set(wanted)
            failed = false
        } catch { failed = true }
        look()
    }

    private func look() { (on, waits) = (LoginItem.isOn, LoginItem.waitsForOwner) }
}
