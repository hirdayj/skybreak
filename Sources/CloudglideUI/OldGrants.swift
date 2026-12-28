import CloudglideMacOS
import Foundation
import SkybreakPage

/// A switch that looks on in System Settings but belongs to the version before the update.
@MainActor final class OldGrants {
    private static let place = "grantsByBuild"
    private let saved: UserDefaults
    private var memory: GrantMemory

    init(saved: UserDefaults = .standard) {
        self.saved = saved
        memory = saved.data(forKey: Self.place).flatMap { try? JSONDecoder().decode(GrantMemory.self, from: $0) } ?? GrantMemory()
    }

    func saw(_ status: PermissionStatus, build: Int) {
        var now = memory
        now.saw("Privacy_ScreenCapture", on: status.screenRecording, build: build)
        now.saw("Privacy_Accessibility", on: status.accessibility, build: build)
        guard now != memory else { return }
        memory = now
        saved.set(try? JSONEncoder().encode(now), forKey: Self.place)
    }

    func looksGranted(_ pane: String, on: Bool, build: Int) -> Bool { memory.looksGranted(pane, on: on, build: build) }
}

extension CloudglideViewModel {
    static let oldGrantWords = "It may look on there. That was the version before. Ask again, then switch it on."

    /// On in System Settings, but not for this version.
    func looksGranted(_ pane: String, on: Bool) -> Bool { oldGrants.looksGranted(pane, on: on, build: updates.build) }

    func askAgain(_ pane: String) {
        Task {
            await PermissionsManager.forgetOldGrant(pane)
            requestAccess(pane)
        }
    }
}
