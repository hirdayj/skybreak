import AppKit
import CloudglideCore

/// The real windows in a program of its own that quits while Settings is open. All of them close one after the other,
/// and each time the others are asked for their numbers, as in the app. That crashed it until build 169.
@MainActor public final class QuitsWithWindowsOpen: NSObject, NSApplicationDelegate {
    public nonisolated static let argument = "--made-up-quit"
    private let vm: CloudglideViewModel
    private var kept: [AnyObject] = []

    private init(_ vm: CloudglideViewModel) { self.vm = vm }

    public static func run(_ vm: CloudglideViewModel) {
        let app = NSApplication.shared, owner = QuitsWithWindowsOpen(vm)
        app.setActivationPolicy(.accessory)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let island = FloatingIslandWindowController(vm: vm), overlay = AnnotationOverlayController(), card = LongAnswerWindow(vm: vm), windows = SkybreakWindows(vm: vm)
        kept = [island, overlay, card, windows]
        island.show()
        windows.onChange = {
            // The bare number too, so that the test knows the bad moment really came.
            FileHandle.standardOutput.write(Data("\(island.panel.windowNumber)\n".utf8))
            _ = [island.windowID, island.backdropID, overlay.windowID, card.windowID] + windows.windowIDs
        }
        windows.show(.settings)
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            NSApp.terminate(nil)
        }
    }
}
