import ServiceManagement

/// Whether macOS opens Skybreak after you log in. Off until it is switched on. macOS keeps the answer, so nothing is saved here.
/// After Freefall's `Companion` (MIT).
public enum LoginItem {
    public static var isOn: Bool { [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) }
    /// The switch in System Settings was turned off there, and only the owner can turn it on again.
    public static var waitsForOwner: Bool { SMAppService.mainApp.status == .requiresApproval }

    public static func set(_ on: Bool) throws {
        if on, !isOn { try SMAppService.mainApp.register() }
        if !on, isOn { try SMAppService.mainApp.unregister() }
    }

    public static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
