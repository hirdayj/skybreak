import Foundation

extension DesktopAction {
    /// What the island says about this step. The model's own words, and plain ones when it gave none. Never what is typed.
    public var words: String {
        let own = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return own }
        return switch kind {
        case .click, .doubleClick, .rightClick: "Clicking"
        case .move: "Pointing"
        case .drag: "Dragging"
        case .drawPath: "Drawing"
        case .scroll: (deltaY ?? 0) > 0 ? "Scrolling up" : "Scrolling down"
        case .typeText: "Typing"
        case .pressKey: "Pressing a key"
        case .openApp, .focusApp: appName.flatMap { $0.isEmpty || $0.contains("://") ? nil : "Opening \($0)" } ?? "Opening it"
        case .wait: "Waiting"
        case .annotate, .clearAnnotations: "Showing you"
        case .zoom: "Looking closer"
        case .systemNotify: "Telling you"
        case .browser: "Working in the browser"
        case .finish: "Finishing"
        }
    }
}
