import AppKit
import Foundation

/// The version before this one, for the few seconds until the new one runs. When a new one doesn't start, the old one notices
/// that and puts itself back. Once the new one is up, the old one is deleted.
public struct EarlierVersion: Sendable {
    public static let watchCommand = "watch-update"
    /// How long a new version has to say that it runs.
    public static let patience = 60.0

    let folder: URL
    let target: URL

    public init(folder: URL, target: URL) {
        self.folder = folder
        self.target = target
    }

    private var app: URL { folder.appendingPathComponent("Skybreak.app", isDirectory: true) }
    private func runs(_ build: Int) -> URL { folder.appendingPathComponent("runs-\(build)") }

    static func build(of app: URL) -> Int? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    /// Right after an update: `old` has just traded places with the new one.
    @discardableResult
    public func keep(_ old: URL) throws -> URL {
        try AppUpdateInstaller.clean(folder)
        try FileManager.default.moveItem(at: old, to: app)
        return app
    }

    /// Puts it back, with the same check as an update: same name, same certificate. The newer one takes its place in the folder.
    func putBack() throws -> Int {
        guard let build = Self.build(of: app) else { throw AppUpdateInstaller.Problem.notVerified }
        try AppUpdateInstaller.replace(target, with: app, build: build)
        return build
    }

    /// Said by a new version once it has been up for a few seconds.
    public func isRunning(_ build: Int) { if FileManager.default.fileExists(atPath: folder.path) { FileManager.default.createFile(atPath: runs(build).path, contents: Data()) } }

    /// The new one runs, so nothing of the old one is needed any more.
    public func forget() { try? FileManager.default.removeItem(at: folder) }

    /// The old version looks after the new one, from outside, because one that crashes can't help itself.
    public func startWatching(_ build: Int) {
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/MacOS/Skybreak")
        process.arguments = [Self.watchCommand, String(build), target.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// What that copy does. True when it put itself back.
    public static func watch(_ arguments: [String], running: URL, isUp: () -> Bool, patience: Double = Self.patience, sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        guard arguments.count == 2, let build = Int(arguments[0]) else { return false }
        let earlier = EarlierVersion(folder: running.deletingLastPathComponent(), target: URL(fileURLWithPath: arguments[1], isDirectory: true))
        // Only from the folder it is kept in, and only for the app it was replaced by.
        guard running.lastPathComponent == "Skybreak.app", Self.build(of: earlier.target) == build else { return false }
        var waited = 0.0, down = 0.0
        while waited < patience {
            if FileManager.default.fileExists(atPath: earlier.runs(build).path) { return false }
            sleep(1)
            waited += 1
            down = isUp() ? 0 : down + 1
            // It takes a moment between the two. Gone for longer means that it crashed.
            if down >= 15 { break }
        }
        // Still open but silent: it hangs at the start, or the Mac is just slow. Only a crash is certain enough.
        guard down >= 15, !FileManager.default.fileExists(atPath: earlier.runs(build).path) else { return false }
        return (try? earlier.putBack()) != nil
    }
}
