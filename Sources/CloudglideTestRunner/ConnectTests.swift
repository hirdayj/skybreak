import AppKit
import ApplicationServices
import CloudglideCore
import CloudglideMacOS
import Foundation
import SkybreakBrowser

/// "Connect it for me", in each real browser on this Mac, with an empty profile in a folder of its own. The owner's own browser, its
/// profile and its windows aren't touched. Only when it is asked for.
var connectTests: [(String, () async throws -> Void)] {
    let files = FileManager.default, cache = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/ms-playwright")
    var apps = [URL(fileURLWithPath: "/Applications/Google Chrome.app"), URL(fileURLWithPath: "/Applications/Brave Browser.app"), URL(fileURLWithPath: "/Applications/Microsoft Edge.app")]
    for folder in ((try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path > $1.path }) where folder.lastPathComponent.hasPrefix("chromium-") {
        for inside in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            apps += ((try? files.contentsOfDirectory(at: inside, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" }.prefix(1)
        }
    }
    let here = apps.filter { files.fileExists(atPath: $0.path) }
    print("Browsers here: \(here.map(\.lastPathComponent))")
    return here.map { app in ("Connects \(app.deletingPathExtension().lastPathComponent) by itself", { try await connects(app) }) }
}

private func connects(_ app: URL) async throws {
    guard AXIsProcessTrusted() else { throw TestFailure(message: "this Mac doesn't let the tests use Accessibility") }
    let files = FileManager.default
    // Short, because a socket's path has to fit in 103 bytes.
    let folder = URL(fileURLWithPath: "/tmp/skybreak-connect-" + UUID().uuidString.prefix(6)), profile = folder.appendingPathComponent("profile")
    let hosts = profile.appendingPathComponent("NativeMessagingHosts"), socket = folder.appendingPathComponent("s.sock").path
    try files.createDirectory(at: hosts, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    // With a space in it, as the real one has.
    let ours = folder.appendingPathComponent("Browser extension")
    try files.copyItem(at: URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("browser-extension/extension"), to: ours)
    let host = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("skybreak-browser-host").path
    try BrowserInstaller.manifest(hostPath: host).write(to: hosts.appendingPathComponent(BrowserBridgeProtocol.hostName + ".json"))
    let bridge = BrowserBridge()
    try bridge.start(socketPath: socket)
    defer { bridge.stop() }

    let settings = NSWorkspace.OpenConfiguration()
    settings.createsNewApplicationInstance = true
    settings.addsToRecentItems = false
    settings.arguments = ["--user-data-dir=" + profile.path, "--no-first-run", "--no-default-browser-check", "about:blank"]
    settings.environment = ["SKYBREAK_BROWSER_SOCKET": socket]
    let browser = try await NSWorkspace.shared.openApplication(at: app, configuration: settings)
    defer { browser.forceTerminate() }
    let pid = browser.processIdentifier
    for _ in 0..<100 {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, browser.isFinishedLaunching { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    try await Task.sleep(for: .seconds(1.5))
    let pointer = CGEvent(source: nil)?.location ?? .zero
    let start = MonotonicClock.nowMs()
    do {
        try await ExtensionConnector(input: MacOSInputController()).connect(pid, folder: ours) { print(String(format: "   %@ at %.0f ms", "\($0)", MonotonicClock.nowMs() - start)) }
    } catch let stuck as ExtensionConnector.Stuck { throw TestFailure(message: "stuck at \(stuck.step): \(stuck.detail). \(screenState())") }
    for _ in 0..<100 {
        if !bridge.browserNames().isEmpty { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    try expect(!bridge.browserNames().isEmpty, "the folder was picked, and the extension never answered")
    print(String(format: "   connected as %@ at %.0f ms", bridge.browserNames().joined(separator: ", "), MonotonicClock.nowMs() - start))
    // By hand it only looks: how far the owner is, and where the switch is for "Show me".
    ExtensionConnector.reads(pid, true)
    defer { ExtensionConnector.reads(pid, false) }
    var seen = ExtensionConnector.seen(pid)
    for _ in 0..<50 where !seen.page {
        try await Task.sleep(for: .milliseconds(100))
        seen = ExtensionConnector.seen(pid)
    }
    try expect(seen.page && seen.developer, "it doesn't see that Developer mode is on: \(seen)")
    let screens = ScreenCaptureService.enumerateDisplays().map { CGRect(x: $0.cgBounds.x, y: $0.cgBounds.y, width: $0.cgBounds.width, height: $0.cgBounds.height) }
    try expect(seen.place.map { place in place.width > 10 && place.height > 5 && screens.contains { $0.contains(place) } } == true, "the switch isn't on the screen: \(String(describing: seen.place))")
    if let now = CGEvent(source: nil)?.location { try expect(hypot(now.x - pointer.x, now.y - pointer.y) < 3, "the pointer moved") }
}
