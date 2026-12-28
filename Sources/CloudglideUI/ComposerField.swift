import AppKit
import SwiftUI

/// A plain-text editor with native selection, input methods and undo.
struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    let submit: () -> Void
    let dismiss: () -> Void

    static let width: CGFloat = 258, size: CGFloat = 14

    static func height(_ text: String) -> CGFloat {
        let lines = (text + "\u{200B}" as NSString).boundingRect(
            with: NSSize(width: Self.width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: Self.size)])
        return min(112, max(26, ceil(lines.height) + 8))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// macOS takes a while to get its very first text field ready. Done once in advance, so that the island doesn't stand still for it.
    @MainActor static func warmUp() {
        guard !isWarm else { return }
        isWarm = true
        let (scroll, input) = make()
        let window = NSWindow(contentRect: scroll.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        input.string = "Skybreak"
        window.makeFirstResponder(input)
        _ = input.inputContext
        scroll.layoutSubtreeIfNeeded()
        if let picture = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) { scroll.cacheDisplay(in: scroll.bounds, to: picture) }
        window.makeFirstResponder(nil)
    }
    @MainActor private static var isWarm = false

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, input) = Self.make()
        input.delegate = context.coordinator
        return scroll
    }

    @MainActor private static func make() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 26))
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let input = NSTextView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 26))
        input.drawsBackground = false
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainerInset = NSSize(width: 0, height: 4)
        input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.containerSize = NSSize(width: Self.width, height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.minSize = NSSize(width: 0, height: 26)
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.font = .systemFont(ofSize: Self.size)
        input.textColor = .white
        input.insertionPointColor = .white
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.setAccessibilityLabel("Message Skybreak")
        input.setAccessibilityHelp("Return sends. Shift Return inserts a new line. Escape closes the editor.")
        scroll.documentView = input
        return (scroll, input)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.owner = self
        guard let input = scroll.documentView as? NSTextView else { return }
        if !input.hasMarkedText(), input.string != text {
            input.string = text
            input.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
        guard !context.coordinator.requestedFocus else { return }
        context.coordinator.requestedFocus = true
        DispatchQueue.main.async { [weak input] in
            // The first one to get the keys as soon as the window has them, which can be a moment later.
            guard let input, let window = input.window else { return }
            window.makeFirstResponder(input)
            input.scrollRangeToVisible(input.selectedRange())
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: ComposerField
        var requestedFocus = false
        init(_ owner: ComposerField) { self.owner = owner }

        func textDidChange(_ notification: Notification) {
            if let input = notification.object as? NSTextView { owner.text = input.string }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else { owner.submit() }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                owner.dismiss()
                return true
            default: return false
            }
        }
    }
}
