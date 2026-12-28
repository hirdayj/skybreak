import Foundation

extension PermissionsManager {
    /// Takes the entry of an older copy of Skybreak out of the list, so that macOS asks again. It only ever touches Skybreak's own entry.
    public static func forgetOldGrant(_ pane: String) async {
        let service: String? = switch pane {
        case "Privacy_ScreenCapture": "ScreenCapture"
        case "Privacy_Accessibility": "Accessibility"
        default: nil
        }
        guard let service, let own = Bundle.main.bundleIdentifier else { return }
        await Task.detached(priority: .userInitiated) {
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            tool.arguments = ["reset", service, own]
            tool.standardOutput = FileHandle.nullDevice
            tool.standardError = FileHandle.nullDevice
            guard (try? tool.run()) != nil else { return }
            tool.waitUntilExit()
        }.value
    }
}
