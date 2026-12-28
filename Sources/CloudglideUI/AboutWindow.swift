import AppKit
import SwiftUI

/// Who made Skybreak, and which version this is. Opens from the version in Settings. Esc closes it.
@MainActor enum AboutWindow {
    static let maker = "Hirday Josan"
    private static var open: NSWindow?

    static func show(_ version: String) {
        open?.close()
        let window = make(version)
        open = window
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    static func make(_ version: String) -> NSWindow {
        let host = FirstClick(rootView: Content(version: version) { open?.close(); open = nil })
        let size = host.fittingSize
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "About Skybreak"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.contentView = host
        window.setContentSize(size)
        return window
    }

    private struct Content: View {
        let version: String
        let close: @MainActor () -> Void

        var body: some View {
            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 17, style: .continuous).fill(Ink.dawn).frame(width: 76, height: 76)
                    .overlay { SkyMark().fill(.white).frame(width: 54, height: 54) }.accessibilityHidden(true)
                Text(verbatim: "Skybreak").font(.system(size: 20, weight: .semibold)).tracking(-0.3).padding(.top, 18).accessibilityAddTraits(.isHeader)
                Text(verbatim: "Break the sound barrier.").padding(.top, 2)
                Text(verbatim: version).font(.system(size: 11.5)).foregroundStyle(Ink.quiet).padding(.top, 4)
                Text(verbatim: "Made by " + AboutWindow.maker).fontWeight(.semibold).padding(.top, 20)
                Text(verbatim: "\u{00A9} 2026 " + AboutWindow.maker).font(.system(size: 11)).foregroundStyle(Ink.quiet).padding(.top, 6)
            }
            .font(.system(size: 13))
            .foregroundStyle(Ink.text)
            .textSelection(.enabled)
            .padding(EdgeInsets(top: 44, leading: 24, bottom: 32, trailing: 24))
            .frame(width: 300)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Ink.page.overlay { Button("Close", action: close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) } }
            .ignoresSafeArea()
        }
    }
}
