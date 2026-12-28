import AppKit
import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import SkybreakBrowser
import SwiftUI

/// Keeps Skybreak up to date by itself. Looks every hour, downloads and checks in the background, and restarts
/// only when nothing is going on, or when the owner says so.
@MainActor
public final class AppUpdates: ObservableObject {
    enum Stage: Equatable { case idle, checking, downloading(Int), ready(Int), restarting }

    @Published private(set) var stage: Stage = .idle
    @Published private(set) var problem: String?
    @Published private(set) var hasKey = false
    /// Only the owner's own copy, because its repo is private.
    @Published private(set) var needsKey = false
    @Published private(set) var checkedAt: Date?
    private(set) var notes: [String] = []
    @Published var keyInput = ""

    /// Nothing running, not listening, screen not shared, nothing half typed.
    var isQuiet: () -> Bool = { false }
    var say: (String) -> Void = { _ in }

    /// Only reads the code and the versions of the one repo the owner picks there.
    static let keyPage = URL(string: "https://github.com/settings/personal-access-tokens/new?name=Skybreak%20updates&description=Lets%20Skybreak%20download%20its%20new%20versions&expires_in=366&contents=read")!

    private let place = UpdatePlace(info: Bundle.main.infoDictionary)
    private let target = Bundle.main.bundleURL
    private(set) var build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    private let hasFixedSignature = Bundle.main.object(forInfoDictionaryKey: "SkybreakFixedSignature") as? String == "1"
    private let folder = BrowserInstaller.applicationSupport.appendingPathComponent("Skybreak/Update", isDirectory: true)
    private lazy var earlier = EarlierVersion(folder: folder.deletingLastPathComponent().appendingPathComponent("Earlier", isDirectory: true), target: target)
    /// For the pictures.
    func pretend(_ stage: Stage) { self.stage = stage }
    func pretend(version: String, build: Int) { self.version = version; self.build = build }
    private var staged: URL?
    /// A version that didn't get in or didn't start. Not downloaded again by itself, also not after a restart.
    private var skipped: Int {
        get { UserDefaults.standard.integer(forKey: "skippedBuild") }
        set { UserDefaults.standard.set(newValue, forKey: "skippedBuild") }
    }
    private var key: String?
    private var loop: Task<Void, Never>?
    private var job: Task<Void, Never>?

    public init() {}

    /// "0.2.0 alpha"
    private(set) var version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").replacingOccurrences(of: "-", with: " ")

    /// For the report somebody copies. Nowhere else is the build number seen: people only see the version.
    var versionLine: String { "Skybreak \(version)" + (build > 0 ? ", build \(build)" : "") }

    var line: String {
        let now = version.isEmpty ? "Built by hand" : version
        switch stage {
        case .checking: return now + ", looking for a newer one"
        case .downloading: return "Getting the update"
        case .ready: return "An update is ready. It installs itself when you're away."
        case .restarting: return "Restarting"
        case .idle: break
        }
        if let problem { return problem }
        if !hasFixedSignature { return now + ". It can't update itself." }
        if !AppUpdateInstaller.canReplace(target) { return "To get updates, move Skybreak to Applications." }
        if needsKey, !hasKey { return now + ". Updates need a GitHub key." }
        return now + (checkedAt == nil ? "" : ", up to date")
    }

    var canUpdate: Bool { hasFixedSignature && AppUpdateInstaller.canReplace(target) }

    func start() {
        guard loop == nil, Bundle.main.bundleIdentifier == "app.skybreak.desktop" else { return }
        let last = UserDefaults.standard.integer(forKey: "lastBuild")
        UserDefaults.standard.set(build, forKey: "lastBuild")
        if last > 0, build > last { say("Skybreak is updated.") }
        if last > build {
            // The version that watches a new one put itself back. The new one isn't tried again by itself.
            say("The update didn't start, so the version before it is back.")
            skipped = last
        }
        guard canUpdate else { return }
        Task { [earlier, build] in
            try? await Task.sleep(for: .seconds(5))
            earlier.isRunning(build)
            // The old one looks for that once a second, and is done then.
            try? await Task.sleep(for: .seconds(10))
            earlier.forget()
        }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if self?.place.asksForKey == true {
                let has = await Task.detached(priority: .utility) {
                    UpdateKey.moveOld()
                    return UpdateKey.exists()
                }.value
                self?.hasKey = has
            }
            // What a download left behind.
            if let folder = self?.folder { try? FileManager.default.removeItem(at: folder) }
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                if ticks % 120 == 0 { self.check(asked: false) }
                ticks += 1
                if case .ready = self.stage, self.isQuiet(), Self.macIsQuiet { self.restart(unasked: true) }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private static var macIsQuiet: Bool {
        let types: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged]
        return types.allSatisfy { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= 120 }
    }

    func check(asked: Bool = true) {
        guard job == nil, canUpdate, stage != .restarting else { return }
        let ready: Int = if case .ready(let build) = stage { build } else { 0 }
        if ready == 0 { stage = .checking }
        if asked { skipped = 0 }
        job = Task { [weak self, place, build, target, folder, skipped, hasKey, saved = key] in
            var found = 0
            var key: String?
            defer { self?.job = nil }
            do {
                var newest: UpdateFeed?
                do {
                    newest = try await AppUpdateInstaller.check(place, key: nil, running: max(build, ready))
                    self?.needsKey = false
                } catch AppUpdateInstaller.Problem.needsKey where place.asksForKey {
                    self?.needsKey = true
                    // Read once, and kept in memory until Skybreak quits.
                    if hasKey, saved == nil { key = await Task.detached(priority: .utility) { UpdateKey.load() }.value } else { key = saved }
                    guard let key else {
                        if ready == 0 { self?.stage = .idle }
                        return
                    }
                    self?.key = key
                    newest = try await AppUpdateInstaller.check(place, key: key, running: max(build, ready))
                }
                guard let update = newest else {
                    self?.checkedAt = Date()
                    self?.problem = nil
                    if ready == 0 { self?.stage = .idle }
                    return
                }
                if update.build == skipped {
                    if ready == 0 { self?.stage = .idle }
                    return
                }
                found = update.build
                self?.staged = nil
                self?.stage = .downloading(update.build)
                let app = try await Task.detached(priority: .utility) { [key] in
                    try await AppUpdateInstaller.download(update, key: key, target: target, folder: folder)
                }.value
                self?.checkedAt = Date()
                self?.problem = nil
                self?.staged = app
                self?.notes = update.notes
                self?.stage = .ready(update.build)
                self?.say("A new version is ready. Settings, General.")
            } catch {
                guard !Task.isCancelled else {
                    if self?.staged == nil { self?.stage = .idle }
                    return
                }
                self?.problem = Self.words(error)
                if let problem = error as? AppUpdateInstaller.Problem, problem == .notVerified || problem == .otherSignature { self?.skipped = found }
                if self?.staged == nil { self?.stage = .idle }
            }
        }
    }

    static func words(_ error: any Error) -> String {
        switch error as? AppUpdateInstaller.Problem {
        case .keyRefused?: return "GitHub doesn't accept the key. Make a new one, and pick skybreak-staging."
        case .notVerified?: return "The download wasn't right, so it was thrown away."
        case .otherSignature?: return "The new version has another signature. Download it by hand this once."
        case .notInApplications?: return "Move Skybreak to your Applications folder to get updates."
        case .cantReplace?: return "macOS didn't let Skybreak replace itself. The new version is in Finder. Quit Skybreak, then drag it to Applications."
        case .needsKey?, .offline?, nil: return "Couldn't reach GitHub. It tries again within the hour."
        }
    }

    func restart(unasked: Bool = false) {
        guard case .ready(let build) = stage, let staged else { return }
        stage = .restarting
        do {
            try AppUpdateInstaller.replace(target, with: staged, build: build)
        } catch {
            problem = Self.words(error)
            stage = .idle
            skipped = build
            if error as? AppUpdateInstaller.Problem == .cantReplace { NSWorkspace.shared.activateFileViewerSelecting([staged]) }
            self.staged = nil
            if !unasked { didNotWork() }
            return
        }
        // It was the version in use until now, so it goes back if the new one doesn't start.
        let kept = (try? earlier.keep(staged)) ?? staged
        relaunch(build, activates: !unasked) { [self] in
            // The new one doesn't open, so the old one goes back.
            AppUpdateInstaller.swap(kept, target)
            self.staged = nil
            skipped = build
            stage = .idle
            problem = "The new version didn't open, so I kept this one."
            if !unasked { didNotWork() }
        }
    }

    private func relaunch(_ build: Int, activates: Bool, failed: @escaping @MainActor () -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = activates
        config.arguments = ["gui", "--after-restart", String(ProcessInfo.processInfo.processIdentifier)]
        Task { [target, earlier] in
            do {
                _ = try await NSWorkspace.shared.openApplication(at: target, configuration: config)
                earlier.startWatching(build)
                terminateAfterRelaunch()
            } catch { failed() }
        }
    }

    private func didNotWork() {
        Task { _ = await SmallWindow.ask("The update didn't work", "The version before it is back. Nothing was lost.", buttons: ["OK"]) }
    }

    // MARK: The key

    func openKeyPage() { NSWorkspace.shared.open(Self.keyPage) }

    func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard UpdateKey.isPlausible(key), UpdateKey.save(key) else {
            problem = "That doesn't look like a GitHub key."
            return
        }
        keyInput = ""
        self.key = key
        hasKey = true
        problem = nil
        check()
    }

    func removeKey() {
        job?.cancel()
        UpdateKey.delete()
        key = nil
        hasKey = false
        problem = nil
    }
}
