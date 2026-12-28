import AppKit
import CloudglideUI

/// Opening a disk image only mounts it. Offer an install before onboarding
/// so permissions and login setup belong to the copy that will be kept.
@MainActor
enum DiskImageInstall {
    static func openInstalledCopyIfRequested() -> Bool {
        let source = Bundle.main.bundleURL
        guard source.lastPathComponent == "Skybreak.app",
              source.path.hasPrefix("/Volumes/") || source.path.contains("/AppTranslocation/"),
              (try? source.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true else {
            return false
        }
        let fm = FileManager.default
        let destination = URL(fileURLWithPath: "/Applications/Skybreak.app", isDirectory: true)
        let exists = fm.fileExists(atPath: destination.path)
        let answer = exists
            ? SmallWindow.askBeforeStart("Skybreak is here already", "To replace it, quit it and drag this one into Applications.", buttons: ["Open it", "Run once", "Cancel"])
            : SmallWindow.askBeforeStart("Put Skybreak in Applications?", "It needs to be there to update itself.", buttons: ["Copy and open", "Run once", "Cancel"])
        switch answer {
        case 0: break
        case 1: return false
        default: return true
        }
        do {
            if !exists {
                let folder = destination.deletingLastPathComponent()
                    .appendingPathComponent(".cloudglide-install-" + UUID().uuidString)
                try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                                       attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: folder) }
                let stage = folder.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at: source, to: stage)
                try fm.moveItem(at: stage, to: destination)
            }
            guard Bundle(url: destination)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: "app.skybreak.desktop")
                .first(where: { $0.bundleURL?.standardizedFileURL == destination.standardizedFileURL }) {
                running.activate()
                return true
            }
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launch.arguments = ["-n", destination.path, "--args", "--after-restart",
                                String(ProcessInfo.processInfo.processIdentifier)]
            try launch.run()
            launch.waitUntilExit()
            guard launch.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
            return true
        } catch {
            _ = SmallWindow.askBeforeStart("That didn't work", "Drag Skybreak into Applications in Finder, then open it there.", buttons: ["OK"])
            return true
        }
    }
}
