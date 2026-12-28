import AppKit
import ApplicationServices
import CloudglideCore

/// Skybreak's own cursor. Buttons and links are pressed through Accessibility, which never touches the owner's pointer. What
/// can't be pressed that way still needs the real pointer: it jumps there, clicks and jumps back, about a tenth of a second.
/// Drags and drawing use the real pointer, because macOS has only one.
public enum OwnCursor {
    public static let key = "ownCursor"
    public static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Roles where a press always means the same as a click. Menus are not here: pressing one through Accessibility waits
    /// until the menu is closed.
    static let pressable: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXDisclosureTriangle"]

    private struct Press { let point: CGPoint; let at: Double }
    private static let last = Locked<Press?>(nil)

    /// Whether this spot was just pressed. Some apps say yes to a press and do nothing. If the model comes back to the same
    /// spot, the real pointer does it.
    static func isRepeat(_ point: CGPoint, now: Double = MonotonicClock.nowMs()) -> Bool {
        last.with { press in
            guard let press, now - press.at < 15_000 else { return false }
            return hypot(press.point.x - point.x, press.point.y - point.y) < 8
        }
    }
    static func remember(_ point: CGPoint, now: Double = MonotonicClock.nowMs()) { last.with { $0 = Press(point: point, at: now) } }

    /// True when the control under the point was pressed. False when nothing was done.
    static func press(at point: CGPoint) -> Bool {
        guard !isRepeat(point), AXIsProcessTrusted() else { return false }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found) == .success, var element = found else { return false }
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              !AccessibilityService.isForbiddenBundleID(NSRunningApplication(processIdentifier: owner)?.bundleIdentifier ?? "") else { return false }
        // The label inside a button is often what is under the point.
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(element, 1)
            if let role = value(element, kAXRoleAttribute) as? String, pressable.contains(role) {
                var names: CFArray?
                guard AXUIElementCopyActionNames(element, &names) == .success, (names as? [String])?.contains(kAXPressAction) == true,
                      value(element, kAXEnabledAttribute) as? Bool != false else { return false }
                switch AXUIElementPerformAction(element, kAXPressAction as CFString) {
                // A button that opens a dialog may not answer until the dialog closes. It was pressed, so never press again.
                case .success, .cannotComplete:
                    remember(point)
                    return true
                default: return false
                }
            }
            guard let parent = value(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            element = parent as! AXUIElement
        }
        return false
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }

    private final class Locked<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func with<R>(_ work: (inout T) -> R) -> R { lock.withLock { work(&value) } }
    }
}
