import AppKit
import SwiftUI

/// A small question in Skybreak's own look, for installing, updating and a new company.
@MainActor public enum SmallWindow {
    private struct Waiting {
        let number: Int, last: Int
        let heard: CheckedContinuation<Int, Never>
    }
    private static var waiting: Waiting?
    private static var count = 0

    /// Which button it was, counted from 0. Esc counts as the last one, and so does a newer question.
    ///
    /// The app goes on meanwhile. Holding it up with `runModal` from inside a click froze all of Skybreak: SwiftUI was still
    /// busy with that click, so the buttons of the question never got theirs.
    public static func ask(_ title: String, _ detail: String, notes: [String] = [], buttons: [String]) async -> Int {
        leave()
        count += 1
        let number = count
        let window = make(title, detail, notes: notes, buttons: buttons) { finish(number, $0) }
        window.level = .floating
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let answer = await withCheckedContinuation { (heard: CheckedContinuation<Int, Never>) in
            waiting = Waiting(number: number, last: buttons.count - 1, heard: heard)
        }
        window.orderOut(nil)
        return answer
    }

    private static func finish(_ number: Int, _ answer: Int) {
        guard let open = waiting, open.number == number else { return }
        waiting = nil
        open.heard.resume(returning: answer)
    }

    /// Takes the open question away, as if the last button was clicked. True when there was one.
    @discardableResult static func leave() -> Bool {
        guard let waiting else { return false }
        finish(waiting.number, waiting.last)
        return true
    }

    /// Only before the app runs. Everything waits for the answer, so never from a click.
    public static func askBeforeStart(_ title: String, _ detail: String, notes: [String] = [], buttons: [String]) -> Int {
        let window = make(title, detail, notes: notes, buttons: buttons) { NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: $0)) }
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        let answer = NSApp.runModal(for: window).rawValue
        window.orderOut(nil)
        return buttons.indices.contains(answer) ? answer : buttons.count - 1
    }

    static func make(_ title: String, _ detail: String, notes: [String] = [], buttons: [String], answer: @escaping @MainActor (Int) -> Void) -> NSWindow {
        let host = FirstClick(rootView: Content(title: title, detail: detail, notes: notes, buttons: buttons, answer: answer))
        let size = host.fittingSize
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.contentView = host
        // Again, because the title bar was added on top.
        window.setContentSize(size)
        return window
    }

    /// One click is enough, also when another app came to the front meanwhile.

    private struct Content: View {
        let title: String, detail: String, notes: [String], buttons: [String]
        let answer: @MainActor (Int) -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Ink.dawn).frame(width: 48, height: 48)
                        .overlay { SkyMark().fill(.white).frame(width: 34, height: 34) }.accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text(verbatim: detail).foregroundStyle(Ink.quiet)
                        ForEach(notes, id: \.self) { note in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle().fill(Ink.quiet).frame(width: 4, height: 4)
                                Text(verbatim: note)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Spacer()
                    // The one that goes on is at the right, and Return means it.
                    ForEach(Array(buttons.enumerated()).reversed(), id: \.offset) { place, name in
                        if place == 0 { Button(name) { answer(place) }.windowButton(.strong).keyboardShortcut(.defaultAction) }
                        else if place == buttons.count - 1 { Button(name) { answer(place) }.windowButton().keyboardShortcut(.cancelAction) }
                        else { Button(name) { answer(place) }.windowButton() }
                    }
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(Ink.text)
            .padding(20)
            .frame(width: 400)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Ink.page)
            .ignoresSafeArea()
        }
    }
}

/// The first click already counts, also while another app is in front. Without this macOS uses it up to wake the window.
final class FirstClick<Root: View>: NSHostingView<Root> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
