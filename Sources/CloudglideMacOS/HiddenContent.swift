import AppKit
import ApplicationServices
import Darwin
import Foundation

/// Apps built on Electron, and browsers, keep what is in their windows to themselves until they are asked. It costs them some
/// memory, so it is switched back when Skybreak quits, and at the next start after a crash. `AXEnhancedUserInterface` is never
/// used: that one changes how windows move.
/// Worked out from Freefall (`FreefallClient/SecureFieldMask.swift`, MIT).
public enum HiddenContent {
    /// A number is used again by another app later, so the time it started belongs to it.
    struct Running: Hashable, Codable {
        let pid: pid_t, seconds: Int, micros: Int

        static func of(_ pid: pid_t) -> Running? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return Running(pid: pid, seconds: Int(info.pbi_start_tvsec), micros: Int(info.pbi_start_tvusec))
        }
    }

    private struct Book { var asked: Set<Running> = [], failed: [Running: Double] = [:], ours: [Running] = [] }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var book = Book()
    private static let key = "hiddenContentShown"
    private static var attribute: CFString { "AXManualAccessibility" as CFString }
    private static let browsers = ["com.google.chrome", "org.chromium.", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.", "com.vivaldi.", "com.operasoftware."]

    /// True when it was switched on just now, so the app needs a moment before there is something to read.
    @discardableResult
    static func show(_ pid: pid_t) -> Bool {
        guard let app = Running.of(pid) else { return false }
        return lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard !book.asked.contains(app), book.failed[app].map({ now - $0 > 2 }) ?? true else { return false }
            let running = NSRunningApplication(processIdentifier: pid)
            let id = running?.bundleIdentifier?.lowercased() ?? ""
            let electron = running?.bundleURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) } ?? false
            guard electron || browsers.contains(where: id.hasPrefix) else { book.asked.insert(app); return false }
            let thing = AppThing.app(pid)
            // Another helper, or the owner, has switched it on already. Then it isn't ours to switch off.
            if thing.value("AXManualAccessibility") as? Bool == true { book.asked.insert(app); return false }
            guard AXUIElementSetAttributeValue(thing.element, attribute, kCFBooleanTrue) == .success else { book.failed[app] = now; return false }
            book.asked.insert(app)
            book.ours.append(app)
            UserDefaults.standard.set(try? JSONEncoder().encode(book.ours.suffix(64).map { $0 }), forKey: key)
            return true
        }
    }

    /// When Skybreak quits.
    public static func giveBack() {
        lock.withLock {
            book.ours.forEach(switchOff)
            book = Book()
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// At the start, for what a crash left behind.
    public static func giveBackAfterCrash() {
        guard let data = UserDefaults.standard.data(forKey: key), let left = try? JSONDecoder().decode([Running].self, from: data) else { return }
        left.forEach(switchOff)
        UserDefaults.standard.removeObject(forKey: key)
    }

    private static func switchOff(_ app: Running) {
        guard Running.of(app.pid) == app else { return }
        AXUIElementSetAttributeValue(AppThing.app(app.pid).element, attribute, kCFBooleanFalse)
    }
}
