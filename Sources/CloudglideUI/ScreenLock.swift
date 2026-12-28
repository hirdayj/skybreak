import AppKit
import CloudglideCore
import CoreGraphics
import SkybreakPage

/// While the Mac is locked, or somebody else is at it, nobody is there who could be meant: no app can be read, and whoever talks isn't
/// known to be the owner. So the microphone is off and nothing new starts. Both come back by themselves.
extension CloudglideViewModel {
    static func ownerIsAway() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session["kCGSSessionOnConsoleKey"] as? Bool == false
    }

    func watchTheLock() {
        let mac = NSWorkspace.shared.notificationCenter, lock = DistributedNotificationCenter.default()
        let both: [(NotificationCenter, Notification.Name, Notification.Name)] = [
            (mac, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification),
            (lock, Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"))
        ]
        for (center, away, back) in both {
            center.addObserver(forName: away, object: nil, queue: .main) { [weak self] _ in Task { @MainActor [weak self] in self?.ownerLeft() } }
            center.addObserver(forName: back, object: nil, queue: .main) { [weak self] _ in Task { @MainActor [weak self] in self?.ownerCameBack() } }
        }
    }

    /// What uses the screen waits. A page in Chrome doesn't need it, so that goes on to its end.
    package func ownerLeft() {
        ownerUsedTheMac()
        hearing.noMic = true
        if micAway() { listensWhenBack = true }
    }

    package func ownerCameBack() {
        guard listensWhenBack else { return }
        listensWhenBack = false
        // It has been a while, so with a wake word it waits for that.
        if wakes { restFromStart() } else { micBack() }
    }

    /// Whatever starts now would fail at the lock, one after the other.
    func keepsUntilBack() -> Bool {
        guard ownerAway() else { return false }
        keepForLater("Paused", goesOnAlone: true)
        return true
    }
}
