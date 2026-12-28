import AppKit
import CloudglideCore
import CloudglideMacOS
import SkybreakBrowser
import SwiftUI

/// The three steps to connect a browser, in the setup. "Connect it for me" does them, or the owner does and it sees how far they are.
@MainActor final class BrowserConnecting: ObservableObject {
    /// How many of the three are done.
    @Published var done = 0
    @Published var byItself = false
    @Published var byHand = false
    /// It got stuck. The owner goes on by hand from there.
    @Published private(set) var failed = false
    private var job: Task<Void, Never>?
    private var browser: pid_t?

    func connect(_ web: WebPages, with input: MacOSInputController) {
        guard !byItself, let app = WebPages.forExtension else { return }
        end()
        (done, byItself, failed) = (0, true, false)
        job = Task { [weak self] in
            var worked = false
            do {
                let running = try await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
                for _ in 0..<80 where !running.isFinishedLaunching { try await Task.sleep(for: .milliseconds(100)) }
                try await ExtensionConnector(input: input).connect(running.processIdentifier, folder: BrowserInstaller.extensionFolder()) { [weak self] in self?.done = $0.rawValue }
                for _ in 0..<100 where web.connected.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
                worked = !web.connected.isEmpty
            } catch {}
            guard let self, !Task.isCancelled else { return }
            (byItself, failed, byHand) = (false, !worked, !worked)
        }
    }

    /// By the button, Esc, or because the window closes. What is done stays done.
    func stop() {
        guard byItself || browser != nil else { return }
        if byItself { byHand = true }
        end()
    }

    /// The first step by hand. After that it looks how far they are, when it may.
    func open(_ web: WebPages, sees: Bool) {
        end()
        byHand = true
        web.openExtensionsPage()
        // It can't look, so the click counts.
        guard sees, let app = WebPages.forExtension.flatMap({ Bundle(url: $0)?.bundleIdentifier }) else { done = max(done, 1); return }
        job = Task { [weak self] in
            while !Task.isCancelled, web.connected.isEmpty {
                if let self, browser == nil, let pid = NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.processIdentifier {
                    browser = pid
                    ExtensionConnector.reads(pid, true)
                }
                if let pid = self?.browser {
                    let now = await Task.detached { ExtensionConnector.seen(pid) }.value
                    guard !Task.isCancelled else { return }
                    if now.page { self?.done = now.developer ? 2 : 1 }
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
            if !Task.isCancelled { self?.end() }
        }
    }

    /// Where the switch is, for the light on it.
    func developerSwitch() async -> CGRect? {
        guard let browser else { return nil }
        NSRunningApplication(processIdentifier: browser)?.activate()
        return await Task.detached { ExtensionConnector.seen(browser).place }.value
    }

    private func end() {
        job?.cancel()
        job = nil
        byItself = false
        if let browser { ExtensionConnector.reads(browser, false) }
        browser = nil
    }
}

extension CloudglideViewModel {
    /// The rest of the screen gets darker, and this stays bright.
    func light(_ box: CGRect) {
        guard let screen = ScreenCaptureService.enumerateDisplays().first(where: { $0.cgBounds.minX <= box.midX && box.midX < $0.cgBounds.maxX && $0.cgBounds.minY <= box.midY && box.midY < $0.cgBounds.maxY }) else { return }
        let place = Rect2D(x: box.minX - screen.cgBounds.minX, y: box.minY - screen.cgBounds.minY, width: box.width, height: box.height)
        onAnnotationsChanged?([ScreenAnnotation(kind: .highlightBox, rect: place)], screen, (Int(screen.cgBounds.width), Int(screen.cgBounds.height)))
    }
}

/// One card with the three things to do, as pictures side by side.
struct ConnectTiles: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var web: WebPages
    @ObservedObject var connecting: BrowserConnecting
    private var done: Int { web.connected.isEmpty ? connecting.done : 3 }
    private var sees: Bool { vm.permissions.accessibility }

    var body: some View {
        SetupTiles(count: 3) { index in
            VStack(spacing: 10) {
                picture(index).frame(height: 58)
                HStack(spacing: 8) {
                    StepMark(kind: done > index ? .done : .number(index + 1))
                    Text(["Open this page", "Developer mode", "Add Skybreak"][index]).font(.system(size: 13.5, weight: .medium)).fixedSize()
                }
                if connecting.byHand, web.connected.isEmpty { button(index).frame(height: 28) }
            }
            .padding(.top, 20).padding(.bottom, 16)
            .opacity(done >= index || (!sees && done > 0) ? 1 : 0.5)
        }
    }

    @ViewBuilder private func picture(_ index: Int) -> some View {
        switch index {
        case 0:
            Text(verbatim: "chrome://extensions").font(.system(size: 12.5)).foregroundStyle(Color(white: 0.13)).fixedSize()
                .padding(.horizontal, 10).frame(height: 28).background(RoundedRectangle(cornerRadius: 9).fill(Color(red: 0.914, green: 0.933, blue: 0.965)))
        case 1:
            Capsule().fill(done > 1 ? Color(red: 0.102, green: 0.451, blue: 0.91) : Color(white: 0.78)).frame(width: 42, height: 23)
                .overlay(alignment: done > 1 ? .trailing : .leading) { Circle().fill(.white).frame(width: 17, height: 17).padding(3) }
        default: Image(systemName: "folder.fill").font(.system(size: 34)).foregroundStyle(Color(red: 0.5, green: 0.74, blue: 0.95))
        }
    }

    @ViewBuilder private func button(_ index: Int) -> some View {
        switch index {
        case 0 where done == 0:
            Button("Copy and open") {
                connecting.open(web, sees: sees)
                vm.onSetupBeside?(true)
            }
            .windowButton(.strong)
        case 1 where done == 1 && sees:
            Button("Show me") { Task { if let place = await connecting.developerSwitch() { vm.light(place) } } }.windowButton(.strong)
        case 2 where done == 2 || (done == 1 && !sees): Button("Show folder", action: web.showExtensionFolder).windowButton(.strong)
        default: Color.clear
        }
    }

    /// One line below the card, only for what a picture can't say.
    static func hint(_ connecting: BrowserConnecting, sees: Bool) -> String? {
        guard connecting.byHand else { return nil }
        let next = switch connecting.done {
        case 0: "Paste the address in Chrome and press Return."
        case 1 where sees: "Developer mode is at the top right of that page."
        case 1: "Switch it on at the top right. Then drag the folder onto the page."
        default: "Drag the folder onto the page."
        }
        return (connecting.failed ? "That didn't work. Go on by hand. " : "") + next
    }
}
