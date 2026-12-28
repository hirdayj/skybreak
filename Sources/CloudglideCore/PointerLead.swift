public extension DesktopAction {
    /// Actions whose anchor (`primaryPoint`, the same point execution resolves) is where the
    /// pointer travels before anything is pressed. Drags need an explicit source; multi-point
    /// drags and file drops position the pointer themselves and are excluded.
    var leadsWithPointerMove: Bool {
        switch kind {
        case .click, .doubleClick, .rightClick, .move:
            return primaryPoint != nil
        case .drag:
            return x != nil && y != nil && !isFileDrop && (points?.count ?? 0) < 3 && (strokes?.isEmpty ?? true)
        default:
            return false
        }
    }
}
